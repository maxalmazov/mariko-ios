import AVFoundation
import CoreImage
import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import os

/// Photo parts of the timeline: the original image stays in the media folder; it is drawn by the
/// compositor from a reduced copy, with fit or fill and a slow zoom (Ken Burns) made of motion keys.
enum PhotoMotion {
    /// 0 none, 1 zoom in, 2 zoom out, 3 pan from left to right.
    static let names = ["No motion", "Zoom in", "Zoom out", "Pan"]
    static let maxZoom = 1.25

    /// Keys for preset `kind` over the first `duration` seconds of the photo.
    /// A key's `scale` is the zoom (1 = the whole frame), `cx`/`cy` the center of the view in the image.
    static func keys(kind: Int, duration: Double) -> [MotionKey] {
        let d = max(0.2, duration)
        func key(_ t: Double, _ cx: Double, _ z: Double) -> MotionKey { MotionKey(t: t, cx: cx, cy: 0.5, scale: z, rot: 0, alpha: 1) }
        switch kind {
        case 1: return [key(0, 0.5, 1), key(d, 0.5, maxZoom)]
        case 2: return [key(0, 0.5, maxZoom), key(d, 0.5, 1)]
        case 3: return [key(0, 0.4, 1.15), key(d, 0.6, 1.15)]
        default: return []
        }
    }

    /// Zoom and view center at `t` seconds from the photo start.
    static func state(of keys: [MotionKey], at t: Double) -> MotionState {
        Motion.state(of: keys, at: t, fallback: MotionState(cx: 0.5, cy: 0.5, scale: 1, rot: 0, alpha: 1))
    }

    /// The part of an image of `size` shown at zoom `z` around (`cx`, `cy`), kept inside the image.
    /// Rect in image coordinates with the origin at the bottom left (Core Image).
    static func visibleRect(imageSize size: CGSize, zoom z: Double, cx: Double, cy: Double) -> CGRect {
        let zoom = max(1, z)
        let w = size.width / zoom, h = size.height / zoom
        let x = min(max(0, cx * size.width - w / 2), size.width - w)
        let yTop = min(max(0, cy * size.height - h / 2), size.height - h)
        return CGRect(x: x, y: size.height - yTop - h, width: w, height: h)
    }

    /// How a `source` sized image is scaled into `canvas`: fill covers it (cropping), fit shows it all.
    static func scale(source: CGSize, canvas: CGSize, fill: Bool) -> CGFloat {
        let sx = canvas.width / max(1, source.width), sy = canvas.height / max(1, source.height)
        return fill ? max(sx, sy) : min(sx, sy)
    }
}

/// Reduced, upright copies of photos for drawing: decoded with EXIF orientation applied and at most
/// `maxSide` px, so a 48 Mpx photo never sits in memory at full size. A few are kept, newest first.
enum PhotoCache {
    static let capacity = 6

    private struct State {
        var images: [String: CGImage] = [:]
        var order: [String] = []
    }

    /// `uncheckedState`: CGImage is immutable; the dictionary is only touched under the lock.
    private static let state = OSAllocatedUnfairLock(uncheckedState: State())

    /// Pixel size of the photo as it is shown (orientation applied), without decoding it.
    static func orientedSize(of url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        // Orientations 5...8 turn the picture by 90 degrees.
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// An upright copy of the photo with its longer side at most `maxSide` px.
    static func image(_ url: URL, maxSide: Int) -> CGImage? {
        let key = "\(url.lastPathComponent)@\(maxSide)"
        if let hit = state.withLockUnchecked({ s -> CGImage? in
            guard let img = s.images[key] else { return nil }
            s.order.removeAll { $0 == key }
            s.order.append(key)
            return img
        }) { return hit }
        // Decoded outside the lock; two callers may decode the same photo once each, which is harmless.
        guard let img = decode(url, maxSide: maxSide) else { return nil }
        state.withLockUnchecked { s in
            s.images[key] = img
            s.order.removeAll { $0 == key }
            s.order.append(key)
            while s.order.count > capacity { s.images.removeValue(forKey: s.order.removeFirst()) }
        }
        return img
    }

    static func decode(_ url: URL, maxSide: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: max(16, maxSide),
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return autoreleasepool { CGImageSourceCreateThumbnailAtIndex(src, 0, opts) }
    }

    static var count: Int { state.withLockUnchecked { $0.images.count } }

    /// Memory warning: decoded photos are dropped and made again when needed.
    static func purge() {
        state.withLockUnchecked { s in
            s.images.removeAll()
            s.order.removeAll()
        }
    }

    static func isPhoto(_ file: String) -> Bool {
        guard let type = UTType(filenameExtension: (file as NSString).pathExtension) else { return false }
        return type.conforms(to: .image)
    }
}

/// Film strip frames of a photo: the same small picture for every second.
final class PhotoFrameGenerator: FrameGenerating, Sendable {
    let url: URL
    init(url: URL) { self.url = url }

    func image(atSeconds seconds: Double) async throws -> CGImage {
        guard let img = PhotoCache.decode(url, maxSide: 180) else { throw CocoaError(.fileReadCorruptFile) }
        return img
    }

    func cancelAll() {}
}

/// Turns a picked image into a photo part, as a transaction like the video import.
enum PhotoImporter {
    static let defaultDuration = 4.0
    /// Photo parts can be trimmed both ways: the "source" is a long stretch of time around the start.
    static let sourceLength = 24 * 3600.0
    static let sourceStart = 12 * 3600.0

    enum ImportError: LocalizedError {
        case notAnImage

        var errorDescription: String? { localized("This file is not a photo that can be opened.") }
    }

    /// Checks the staged image and moves it into the media folder; the staging folder is always removed.
    static func prepare(staged: URL, name: String) throws -> Clip {
        defer { ImportStaging.discard(staged) }
        guard let size = PhotoCache.orientedSize(of: staged), PhotoCache.decode(staged, maxSide: 64) != nil else {
            throw ImportError.notAnImage
        }
        let ext = staged.pathExtension.isEmpty ? "jpg" : staged.pathExtension.lowercased()
        let file = UUID().uuidString + "." + ext
        try FileManager.default.moveItem(at: staged, to: MediaStore.url(for: file))
        return makeClip(file: file, name: name, size: size)
    }

    static func makeClip(file: String, name: String, size: CGSize) -> Clip {
        var c = Clip(file: file, name: name, duration: defaultDuration, srcStart: sourceStart, srcDuration: sourceLength,
                     dispW: Double(size.width), dispH: Double(size.height), hasAudio: false)
        c.isPhoto = true
        c.photoMotion = 1
        c.keys = PhotoMotion.keys(kind: 1, duration: defaultDuration)
        return c
    }
}

extension OverlayItem {
    /// A photo over the video, whole and in the middle; it can be made as long as wanted in both directions.
    init(photo c: Clip, at pos: Double, total: Double, canvasAspect: Double) {
        let start = min(pos, max(0, total - 0.3))
        self.init(file: c.file, name: c.name, duration: min(PhotoImporter.defaultDuration, max(0.3, total - start)),
                  srcDuration: PhotoImporter.sourceLength, dispW: c.dispW, dispH: c.dispH, hasAudio: false)
        isPhoto = true
        self.start = start
        srcStart = PhotoImporter.sourceStart
        // Transparent pictures keep their own outline.
        shape = 0
        cx = 0.5
        cy = 0.4
        // At most 60 % of the width and of the height of the frame.
        scale = min(0.6, 0.6 * c.dispW / max(1, c.dispH) / max(0.1, canvasAspect))
    }
}

extension Clip {
    /// The photo shows a piece of a motion that began before it or ends after it (a split photo).
    var continuesPhotoMotion: Bool {
        guard isPhoto, let first = keys.first, let last = keys.last else { return false }
        return first.t < -0.001 || last.t > duration + 0.001
    }
}

extension Editor {
    /// Adds photos after the part under the playhead (or at the end).
    func addPhotos(_ items: [PhotosPickerItem]) { loadPhotos(items) { $0.insertParts($1) } }

    /// Photos picked in Files, added like gallery photos.
    func addPhotoFiles(_ urls: [URL]) { insertParts(copyPhotos(from: urls)) }

    /// Puts photos over the video, each in a window of its own at the playhead.
    func addPhotoOverlays(_ items: [PhotosPickerItem]) {
        guard hasVideoForLayer() else { return }
        loadPhotos(items) { $0.insertPhotoOverlays($1) }
    }

    func addPhotoOverlayFiles(_ urls: [URL]) {
        guard hasVideoForLayer() else { return }
        insertPhotoOverlays(copyPhotos(from: urls))
    }

    /// A layer needs a video under it.
    func hasVideoForLayer() -> Bool {
        if project.clips.isEmpty { showToast(localized("Add a video first")) }
        return !project.clips.isEmpty
    }

    private func loadPhotos(_ items: [PhotosPickerItem], then use: @escaping @MainActor (Editor, [Clip]) -> Void) {
        guard !items.isEmpty else { return }
        pause()
        runWork(WorkProgress(title: localized("Adding photos"))) { [weak self] report in
            var clips: [Clip] = []
            var firstError: Error?
            for (n, item) in items.enumerated() {
                try Task.checkCancellation()
                report.message(localized("Photo %d of %d", n + 1, items.count))
                report.fraction(Double(n) / Double(items.count))
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw PhotoImporter.ImportError.notAnImage }
                    let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                    let staged = try ImportStaging.newDirectory().appendingPathComponent("photo." + ext)
                    try data.write(to: staged)
                    clips.append(try PhotoImporter.prepare(staged: staged, name: localized("Photo %d", n + 1)))
                } catch is CancellationError {
                    MediaStore.discard(clips.map(\.file))
                    throw CancellationError()
                } catch {
                    firstError = firstError ?? error
                }
            }
            let added = clips
            let failure = firstError
            await MainActor.run {
                guard let self else { return }
                if let failure { self.showToast(failure.localizedDescription) }
                use(self, added)
            }
        }
    }

    /// Photos picked in Files, copied into the app.
    private func copyPhotos(from urls: [URL]) -> [Clip] {
        var clips: [Clip] = []
        for url in urls {
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            do {
                let staged = try ImportStaging.stage(copyOf: url)
                clips.append(try PhotoImporter.prepare(staged: staged, name: url.deletingPathExtension().lastPathComponent))
            } catch {
                showToast(error.localizedDescription)
            }
        }
        return clips
    }

    /// Windows with photos at the playhead, as one undo step; the last one is selected.
    func insertPhotoOverlays(_ photos: [Clip]) {
        guard !photos.isEmpty, !project.clips.isEmpty else { return }
        pushUndo()
        for c in photos { project.overlays.append(OverlayItem(photo: c, at: pos, total: total, canvasAspect: canvasAspect)) }
        selectedOverlay = project.overlays.count - 1
        clipsChanged()
        showToast(localized("Drag the photo on the video; pinch to resize."))
    }

    /// Inserts parts after the part under the playhead (or at the end), as one undo step.
    func insertParts(_ parts: [Clip]) {
        guard !parts.isEmpty else { return }
        pushUndo()
        let at = project.clips.isEmpty ? 0 : ((clipIndex(at: pos) ?? project.clips.count - 1) + 1)
        project.clips.insert(contentsOf: parts, at: min(at, project.clips.count))
        pos = offset(of: min(at, project.clips.count - 1)) + 0.001
        clipsChanged()
    }

    /// Changes the photo part under the playhead.
    func updatePhoto(_ change: (inout Clip) -> Void) {
        guard let i = selectedClipIndex, project.clips[i].isPhoto else { return }
        updateClip(change)
    }

    func setPhotoDuration(_ seconds: Double) {
        updatePhoto { c in
            c.duration = max(0.5, min(120, seconds))
            c.keys = PhotoMotion.keys(kind: c.photoMotion, duration: min(c.photoMotionDuration ?? c.duration, c.duration))
        }
    }

    func setPhotoMotion(_ kind: Int, duration: Double?) {
        updatePhoto { c in
            c.photoMotion = kind
            c.photoMotionDuration = duration
            c.keys = PhotoMotion.keys(kind: kind, duration: min(duration ?? c.duration, c.duration))
        }
    }
}

/// A tiny black video that holds the place of photo parts in the composition. AVFoundation does not
/// count empty time at the end of a composition, so each photo slot is this file stretched to its length;
/// its frames are never shown (the compositor draws the photo and does not ask for them).
actor BlankVideo {
    static let shared = BlankVideo()
    static let fileName = "mariko-blank-v1.mp4"

    private var ready: URL?

    var url: URL {
        get async throws {
            if let ready, FileManager.default.fileExists(atPath: ready.path) { return ready }
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            let url = dir.appendingPathComponent(Self.fileName)
            if !FileManager.default.fileExists(atPath: url.path) {
                try await Self.write(to: url)
            }
            ready = url
            return url
        }
    }

    private static func write(to url: URL) async throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent("blank-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let side = 64
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: side, AVVideoHeightKey: side,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: side, kCVPixelBufferHeightKey as String: side,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<2 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, 0, CVPixelBufferGetBytesPerRow(buffer) * side)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 2))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        // Moved into place only when complete, so a half-written file is never used.
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: tmp, to: url)
    }
}
