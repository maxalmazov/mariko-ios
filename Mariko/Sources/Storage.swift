import AVFoundation
import CoreText
import CoreTransferable
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Imported video files live in Documents/Media so projects keep working after a restart.
enum MediaStore {
    static let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static func url(for file: String) -> URL { dir.appendingPathComponent(file) }

    /// Reads the video properties and makes a clip covering the whole file.
    static func makeClip(file: String, name: String) async throws -> Clip {
        let asset = AVURLAsset(url: url(for: file))
        let duration = try await asset.load(.duration).seconds
        guard let v = try await asset.loadTracks(withMediaType: .video).first else { throw EditorError.noVideoTrack }
        let (size, t) = try await v.load(.naturalSize, .preferredTransform)
        let r = CGRect(origin: .zero, size: size).applying(t)
        let hasAudio = !(try await asset.loadTracks(withMediaType: .audio)).isEmpty
        guard duration.isFinite, duration > 0.05 else { throw EditorError.noVideoTrack }
        return Clip(file: file, name: name, duration: duration, srcStart: 0, srcDuration: duration,
                    dispW: abs(r.width), dispH: abs(r.height), hasAudio: hasAudio)
    }

    /// Deletes media files no saved project refers to.
    static func cleanUnused(keeping used: Set<String>) {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for f in files where !used.contains(f) {
            try? FileManager.default.removeItem(at: url(for: f))
        }
    }
}

/// A video picked in PhotosPicker, copied straight into the media folder.
struct PickedMovie: Transferable {
    let file: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { m in
            SentTransferredFile(MediaStore.url(for: m.file))
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let name = UUID().uuidString + "." + ext
            try FileManager.default.copyItem(at: received.file, to: MediaStore.url(for: name))
            return PickedMovie(file: name)
        }
    }
}

enum EditorError: LocalizedError {
    case noVideoTrack, speechDenied, speechUnavailable, exportFailed, photosDenied, cancelled

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return localized("Could not open the video.")
        case .speechDenied: return localized("Speech recognition access is denied. Allow it in Settings.")
        case .speechUnavailable: return localized("Speech recognition is not available for this language right now.")
        case .exportFailed: return localized("Could not create the video.")
        case .photosDenied: return localized("Photos access is denied. Allow it in Settings.")
        case .cancelled: return localized("Cancelled")
        }
    }
}

/// Saved projects: Documents/Projects/<id>/project.json plus thumb.jpg.
enum ProjectStore {
    struct Info: Identifiable {
        let id: String
        let name: String
        let clips: Int
        let total: Double
        let savedAt: Date
        let thumb: URL
    }

    static let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Projects", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static let curKey = "projects.current"

    static var currentID: String? {
        get { UserDefaults.standard.string(forKey: curKey) }
        set { UserDefaults.standard.set(newValue, forKey: curKey) }
    }

    private static func folder(_ id: String) -> URL { dir.appendingPathComponent(id, isDirectory: true) }
    static func thumbURL(_ id: String) -> URL { folder(id).appendingPathComponent("thumb.jpg") }

    static func save(_ p: Project) {
        guard !p.clips.isEmpty else { return }
        var p = p
        p.savedAt = Date()
        let f = folder(p.id)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(p) {
            try? d.write(to: f.appendingPathComponent("project.json"), options: .atomic)
        }
        if !FileManager.default.fileExists(atPath: thumbURL(p.id).path), let c = p.clips.first {
            let url = thumbURL(p.id)
            Task.detached {
                let gen = AVAssetImageGenerator(asset: AVURLAsset(url: c.url))
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 320, height: 320)
                if let img = try? await gen.image(at: CMTime(seconds: c.srcStart + 0.1, preferredTimescale: 600)).image,
                   let jpg = UIImage(cgImage: img).jpegData(compressionQuality: 0.8) {
                    try? jpg.write(to: url)
                }
            }
        }
    }

    static func load(_ id: String) -> Project? {
        guard let d = try? Data(contentsOf: folder(id).appendingPathComponent("project.json")) else { return nil }
        return try? JSONDecoder().decode(Project.self, from: d)
    }

    static func list() -> [Info] {
        guard let ids = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return ids.compactMap { id in
            guard let p = load(id) else { return nil }
            return Info(id: id, name: p.name, clips: p.clips.count, total: p.total, savedAt: p.savedAt, thumb: thumbURL(id))
        }
        .sorted { $0.savedAt > $1.savedAt }
    }

    static func rename(_ id: String, to name: String) {
        guard var p = load(id) else { return }
        p.name = name
        if let d = try? JSONEncoder().encode(p) {
            try? d.write(to: folder(id).appendingPathComponent("project.json"), options: .atomic)
        }
    }

    static func remove(_ id: String) {
        try? FileManager.default.removeItem(at: folder(id))
        if currentID == id { currentID = nil }
    }

    /// Media files referenced by any saved project or by `extra`.
    static func usedMedia(extra: Project?) -> Set<String> {
        var s = Set<String>()
        for i in list() { load(i.id)?.clips.forEach { s.insert($0.file) } }
        extra?.clips.forEach { s.insert($0.file) }
        return s
    }

    static func defaultName() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM, HH:mm"
        return localized("Project %@", f.string(from: Date()))
    }
}

/// Frames for the timeline film strip, generated on demand and cached.
@MainActor
final class FilmStrip: ObservableObject {
    static let shared = FilmStrip()
    /// Bumped (at most ~6 times a second) when new frames arrive.
    @Published private(set) var version = 0

    private struct Request: Hashable {
        let file: String
        let second: Int
    }

    private var cache: [Request: CGImage] = [:]
    /// Least recently used first.
    private var recent: [Request] = []
    private var queue: [Request] = []
    private var urls: [String: URL] = [:]
    private var failed = Set<Request>()
    private var working = false
    private var publishPending = false
    private let limit = 500
    private var generators: [String: AVAssetImageGenerator] = [:]

    /// The frame nearest to `seconds` (whole seconds); queues generation when it is missing.
    func frame(file: String, url: URL, seconds: Double) -> CGImage? {
        let request = Request(file: file, second: max(0, Int(seconds.rounded())))
        if let image = cache[request] {
            touch(request)
            return image
        }
        enqueue(request, url: url)
        // Meanwhile show any cached frame nearby.
        for d in 1...4 {
            if let image = cache[Request(file: file, second: max(0, request.second - d))] ?? cache[Request(file: file, second: request.second + d)] {
                return image
            }
        }
        return nil
    }

    private func touch(_ r: Request) {
        if let i = recent.lastIndex(of: r), i != recent.count - 1 {
            recent.remove(at: i)
            recent.append(r)
        }
    }

    private func enqueue(_ r: Request, url: URL) {
        guard !failed.contains(r), !queue.contains(r) else { return }
        urls[r.file] = url
        // Newest requests first: what is on screen now matters most.
        queue.append(r)
        if queue.count > 60 { queue.removeFirst(queue.count - 60) }
        if !working { work() }
    }

    /// One frame at a time, so scrolling the timeline never floods the decoder.
    private func work() {
        guard let r = queue.popLast(), let url = urls[r.file] else {
            working = false
            return
        }
        working = true
        let gen = generator(file: r.file, url: url)
        Task {
            let image = try? await gen.image(at: CMTime(seconds: Double(r.second), preferredTimescale: 600)).image
            if let image {
                cache[r] = image
                recent.append(r)
                if recent.count > limit { cache[recent.removeFirst()] = nil }
                publish()
            } else {
                // Not retried: a frame past the end or an unreadable file would loop forever.
                failed.insert(r)
            }
            work()
        }
    }

    private func publish() {
        if publishPending { return }
        publishPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self else { return }
            self.publishPending = false
            self.version += 1
        }
    }

    private func generator(file: String, url: URL) -> AVAssetImageGenerator {
        if let g = generators[file] { return g }
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 180, height: 180)
        g.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        g.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        generators[file] = g
        return g
    }
}

/// Fonts the user added (TTF/OTF): kept in Documents/Fonts and registered for the app at every launch.
enum FontStore {
    struct Installed: Identifiable, Equatable {
        /// Style family value: "asset:<PostScript name>".
        var id: String { family }
        let name: String
        let family: String
    }

    enum InstallError: LocalizedError {
        case notAFont

        var errorDescription: String? { localized("This is not a TTF or OTF font") }
    }

    static let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Fonts", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["ttf", "otf"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func describe(_ url: URL) -> Installed? {
        guard let list = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor], let d = list.first,
              let ps = CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute) as? String else { return nil }
        let name = CTFontDescriptorCopyAttribute(d, kCTFontDisplayNameAttribute) as? String ?? ps
        return Installed(name: name, family: "asset:" + ps)
    }

    static func registerAll() {
        for url in files() { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
    }

    static func installed() -> [Installed] { files().compactMap(describe) }

    /// Copies a picked font file into the app and registers it.
    @discardableResult
    static func install(from source: URL) throws -> Installed {
        guard ["ttf", "otf"].contains(source.pathExtension.lowercased()), describe(source) != nil else { throw InstallError.notAFont }
        let dest = dir.appendingPathComponent(source.lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path) {
            CTFontManagerUnregisterFontsForURL(dest as CFURL, .process, nil)
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: source, to: dest)
        CTFontManagerRegisterFontsForURL(dest as CFURL, .process, nil)
        guard let font = describe(dest) else { throw InstallError.notAFont }
        return font
    }

    static func remove(_ font: Installed) {
        for url in files() where describe(url)?.family == font.family {
            CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
            try? FileManager.default.removeItem(at: url)
        }
    }
}
