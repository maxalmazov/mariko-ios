import AVFoundation
import CoreText
import os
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
        try await makeClip(reading: url(for: file), file: file, name: name)
    }

    /// Reads the properties of the video at `source` and makes a clip that will refer to `file`
    /// (the name it gets in the media folder once the import is committed).
    static func makeClip(reading source: URL, file: String, name: String) async throws -> Clip {
        let asset = AVURLAsset(url: source)
        let whole = try await asset.load(.duration).seconds
        guard let v = try await asset.loadTracks(withMediaType: .video).first else { throw EditorError.noVideoTrack }
        let (size, t, range) = try await v.load(.naturalSize, .preferredTransform, .timeRange)
        let duration = pictureLength(whole: whole, pictureEnd: range.end.seconds)
        let r = CGRect(origin: .zero, size: size).applying(t)
        let hasAudio = !(try await asset.loadTracks(withMediaType: .audio)).isEmpty
        guard duration.isFinite, duration > 0.05 else { throw EditorError.noVideoTrack }
        return Clip(file: file, name: name, duration: duration, srcStart: 0, srcDuration: duration,
                    dispW: abs(r.width), dispH: abs(r.height), hasAudio: hasAudio)
    }

    /// Length of the part made from a file. Its sound is often a few frames longer than its picture (AAC comes in blocks, and
    /// converted files always have it): those frames would be black at the end of the part. A much longer sound is kept.
    static func pictureLength(whole: Double, pictureEnd: Double) -> Double {
        pictureEnd.isFinite && pictureEnd > 0.05 && pictureEnd < whole && whole - pictureEnd < 0.3 ? pictureEnd : whole
    }

    /// Deletes media files that a cancelled import moved in but no project took.
    static func discard(_ files: [String]) {
        for f in files { try? FileManager.default.removeItem(at: url(for: f)) }
    }

    /// Deletes media files no saved project refers to.
    static func cleanUnused(keeping used: Set<String>) {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for f in files where !used.contains(f) {
            try? FileManager.default.removeItem(at: url(for: f))
        }
    }
}

/// A video picked in PhotosPicker, copied into a fresh import staging folder (not the media folder:
/// it only goes there once the import succeeds).
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { m in
            SentTransferredFile(m.url)
        } importing: { received in
            PickedMovie(url: try ImportStaging.stage(copyOf: received.file))
        }
    }
}

/// Temporary folders for imports in progress: tmp/MarikoImport/<uuid>/. A folder is removed when its
/// import ends, whatever the outcome; leftovers of a crash are removed at the next launch.
enum ImportStaging {
    static let root: URL = FileManager.default.temporaryDirectory.appendingPathComponent("MarikoImport", isDirectory: true)

    static func newDirectory() throws -> URL {
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Copies `source` into a new staging folder and returns the copy.
    static func stage(copyOf source: URL) throws -> URL {
        let dir = try newDirectory()
        let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension.lowercased()
        let dest = dir.appendingPathComponent("source." + ext)
        do {
            try FileManager.default.copyItem(at: source, to: dest)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return dest
    }

    /// Removes the staging folder that holds `file`.
    static func discard(_ file: URL) {
        let dir = file.deletingLastPathComponent()
        guard dir.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    /// Import folders that are still on disk (tests and diagnostics).
    static var pendingCount: Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).count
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
let storageLog = Logger(subsystem: "com.mtarasyuk.mariko", category: "storage")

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

    static func removeThumbnail(of id: String) {
        try? FileManager.default.removeItem(at: thumbURL(id))
    }

    /// The project's cover picture, made once in the background.
    static func makeThumbnailIfNeeded(_ p: Project) {
        if !FileManager.default.fileExists(atPath: thumbURL(p.id).path), let c = p.clips.first {
            let url = thumbURL(p.id)
            Task.detached {
                if c.isPhoto {
                    if let img = PhotoCache.decode(c.url, maxSide: 320), let jpg = UIImage(cgImage: img).jpegData(compressionQuality: 0.8) {
                        try? jpg.write(to: url)
                    }
                    return
                }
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
        let url = folder(id).appendingPathComponent("project.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode(Project.self, from: Data(contentsOf: url))
        } catch {
            storageLog.error("Project \(id, privacy: .public) could not be read: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func list() -> [Info] {
        guard let ids = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return ids.compactMap { id in
            guard let p = load(id) else { return nil }
            return Info(id: id, name: p.name, clips: p.clips.count, total: p.total, savedAt: p.savedAt, thumb: thumbURL(id))
        }
        .sorted { $0.savedAt > $1.savedAt }
    }

    static func rename(_ id: String, to name: String) throws {
        guard var p = load(id) else { throw CocoaError(.fileReadNoSuchFile) }
        p.name = name
        try JSONEncoder().encode(p).write(to: folder(id).appendingPathComponent("project.json"), options: .atomic)
    }

    static func remove(_ id: String) {
        try? FileManager.default.removeItem(at: folder(id))
        if currentID == id { currentID = nil }
    }

    /// Media files referenced by any saved project or by `extra`: videos, audio tracks and windows.
    static func usedMedia(extra: Project?) -> Set<String> {
        var s = Set<String>()
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for p in ids.compactMap(load) + [extra].compactMap({ $0 }) { s.formUnion(p.mediaFiles) }
        return s
    }

    static func defaultName() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM, HH:mm"
        return localized("Project %@", f.string(from: Date()))
    }
}

/// Makes small frames of one video file (AVAssetImageGenerator in the app, a fake in tests).
protocol FrameGenerating: AnyObject, Sendable {
    func image(atSeconds seconds: Double) async throws -> CGImage
    func cancelAll()
}

/// `@unchecked Sendable`: AVAssetImageGenerator is documented as safe to use from any thread.
final class AssetFrameGenerator: FrameGenerating, @unchecked Sendable {
    private let generator: AVAssetImageGenerator

    init(url: URL) {
        generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 180, height: 180)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
    }

    func image(atSeconds seconds: Double) async throws -> CGImage {
        try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    func cancelAll() { generator.cancelAllCGImageGeneration() }
}

/// Writes projects off the main thread, in order: a save of an older revision that arrives after a newer
/// one is skipped, so a stale autosave never overwrites newer work. Files are replaced atomically,
/// so a crash during a save leaves the previous version intact.
actor ProjectSaver {
    static let shared = ProjectSaver(directory: ProjectStore.dir)

    enum Outcome: Equatable {
        case written
        /// A newer revision is already on disk.
        case stale
        /// A project without video that is not on disk yet (a new project with nothing added) is not saved.
        case empty
    }

    private let directory: URL
    private var written: [String: Int] = [:]

    init(directory: URL) {
        self.directory = directory
    }

    @discardableResult
    func save(_ project: Project, revision: Int) throws -> Outcome {
        let folder = directory.appendingPathComponent(project.id, isDirectory: true)
        let file = folder.appendingPathComponent("project.json")
        // An emptied project that is already saved is written too: otherwise its old content would open
        // on the next launch.
        guard !project.clips.isEmpty || FileManager.default.fileExists(atPath: file.path) else {
            return .empty
        }
        if let last = written[project.id], revision <= last { return .stale }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(project)
        try data.write(to: file, options: .atomic)
        written[project.id] = revision
        return .written
    }

    func lastWrittenRevision(of id: String) -> Int? { written[id] }
}

/// Frames for the timeline film strip, generated on demand, one at a time, and cached.
///
/// Every collection is bounded: frames and generators are evicted least recently used first,
/// the request queue keeps only the newest requests, and failed frames are remembered for a
/// limited number of entries. A session counter drops results that arrive after the project
/// changed.
@MainActor
final class FilmStrip: ObservableObject {
    static let shared = FilmStrip()
    /// Bumped (at most ~6 times a second) when new frames arrive.
    @Published private(set) var version = 0

    struct Request: Hashable {
        let file: String
        let second: Int
    }

    struct Limits {
        var frames = 500
        var generators = 6
        var queue = 60
        var failed = 2000
        /// Frames kept when the system is short of memory (the ones used most recently: on screen now).
        var framesUnderPressure = 80
    }

    private let limits: Limits
    private let makeGenerator: (URL) -> FrameGenerating
    private var cache: [Request: CGImage] = [:]
    /// Least recently used first.
    private var recent: [Request] = []
    private var queue: [(request: Request, url: URL)] = []
    private var failed: [Request] = []
    private var failedSet = Set<Request>()
    private var generators: [String: FrameGenerating] = [:]
    /// Least recently used file first.
    private var generatorOrder: [String] = []
    private var inFlight: (request: Request, task: Task<Void, Never>)?
    private var session = 0
    private var publishPending = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    init(limits: Limits = Limits(), makeGenerator: @escaping (URL) -> FrameGenerating = { url in
        PhotoCache.isPhoto(url.lastPathComponent) ? PhotoFrameGenerator(url: url) : AssetFrameGenerator(url: url)
    }) {
        self.limits = limits
        self.makeGenerator = makeGenerator
    }

    // MARK: Inspection (tests and diagnostics)

    var cachedFrameCount: Int { cache.count }
    var generatorCount: Int { generators.count }
    var queuedCount: Int { queue.count }
    var isIdle: Bool { inFlight == nil && queue.isEmpty }

    /// Returns when no frame is being made or waiting.
    func waitUntilIdle() async {
        if isIdle { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    // MARK: Frames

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

    /// A new project is open: requests and frames of other files are dropped, results still on their way are ignored.
    func beginSession(keeping files: Set<String>) {
        session += 1
        inFlight?.task.cancel()
        inFlight = nil
        queue.removeAll()
        failed.removeAll()
        failedSet.removeAll()
        for file in generators.keys where !files.contains(file) { removeGenerator(file) }
        for r in cache.keys where !files.contains(r.file) { cache[r] = nil }
        recent.removeAll { !files.contains($0.file) }
        resumeIdleWaiters()
    }

    /// Memory warning: keep only the frames used most recently and the generator being used now.
    func trim() {
        queue.removeAll()
        let keep = Set(recent.suffix(limits.framesUnderPressure))
        for r in cache.keys where !keep.contains(r) { cache[r] = nil }
        recent = recent.filter { keep.contains($0) }
        for file in generators.keys where file != inFlight?.request.file { removeGenerator(file) }
        failed.removeAll()
        failedSet.removeAll()
    }

    private func touch(_ r: Request) {
        if let i = recent.lastIndex(of: r), i != recent.count - 1 {
            recent.remove(at: i)
            recent.append(r)
        }
    }

    private func enqueue(_ r: Request, url: URL) {
        // The same frame is never made twice at once.
        guard !failedSet.contains(r), inFlight?.request != r, !queue.contains(where: { $0.request == r }) else { return }
        queue.append((r, url))
        if queue.count > limits.queue { queue.removeFirst(queue.count - limits.queue) }
        if inFlight == nil { work() }
    }

    /// One frame at a time, newest request first, so scrolling never floods the decoder.
    private func work() {
        guard let next = queue.popLast() else {
            resumeIdleWaiters()
            return
        }
        let gen = generator(file: next.request.file, url: next.url)
        let mySession = session
        let r = next.request
        let task = Task { [weak self] in
            let image = try? await gen.image(atSeconds: Double(r.second))
            guard let self, self.session == mySession else { return }
            self.inFlight = nil
            if Task.isCancelled { return }
            if let image {
                self.store(image, for: r)
            } else {
                // Not retried: a frame past the end or an unreadable file would loop forever.
                self.markFailed(r)
            }
            self.work()
        }
        inFlight = (r, task)
    }

    private func store(_ image: CGImage, for r: Request) {
        cache[r] = image
        recent.append(r)
        while recent.count > limits.frames { cache[recent.removeFirst()] = nil }
        publish()
    }

    private func markFailed(_ r: Request) {
        failed.append(r)
        failedSet.insert(r)
        if failed.count > limits.failed {
            let old = failed.removeFirst()
            failedSet.remove(old)
        }
    }

    private func publish() {
        if publishPending { return }
        publishPending = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self else { return }
            self.publishPending = false
            self.version += 1
        }
    }

    private func resumeIdleWaiters() {
        guard isIdle else { return }
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for w in waiters { w.resume() }
    }

    private func generator(file: String, url: URL) -> FrameGenerating {
        generatorOrder.removeAll { $0 == file }
        generatorOrder.append(file)
        if let g = generators[file] { return g }
        let g = makeGenerator(url)
        generators[file] = g
        // Least recently used generators go first; the one in use stays.
        while generators.count > limits.generators, let old = generatorOrder.first(where: { $0 != file && $0 != inFlight?.request.file }) {
            removeGenerator(old)
        }
        return g
    }

    private func removeGenerator(_ file: String) {
        generators.removeValue(forKey: file)?.cancelAll()
        generatorOrder.removeAll { $0 == file }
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
