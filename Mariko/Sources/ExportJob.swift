import CryptoKit
import Foundation
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

/// The frames of an export divided into segments that are rendered one after another. Times are whole
/// frame numbers, so neighbouring segments meet exactly: no frame is lost or repeated between them.
struct SegmentPlan: Codable, Equatable, Sendable {
    let fps: Int
    let frameCount: Int
    let framesPerSegment: Int

    /// Seconds of video in a segment: what is lost at most when an export is interrupted.
    static let seconds = 10

    init(duration: Double, fps: Int, framesPerSegment: Int? = nil) {
        self.fps = max(1, fps)
        // A frame starts at every multiple of 1/fps before the end.
        frameCount = max(1, Int((duration * Double(self.fps) - 0.001).rounded(.up)))
        self.framesPerSegment = max(1, framesPerSegment ?? Self.seconds * self.fps)
    }

    var segmentCount: Int { (frameCount + framesPerSegment - 1) / framesPerSegment }

    func frames(of segment: Int) -> Range<Int> {
        let start = segment * framesPerSegment
        return start..<min(frameCount, start + framesPerSegment)
    }
}

/// An export in progress, kept on disk so that it can go on after an interruption.
struct ExportJob: Codable, Equatable, Sendable {
    var id = UUID()
    var projectID: String
    /// Hash of everything that decides how the result looks and sounds.
    var fingerprint: String
    var options: ExportOptions
    var plan: SegmentPlan
    var created = Date()
    /// Finished segments and the size of their files: a file of another size is rendered again.
    var finished: [Int: Int64] = [:]
    /// Size of the finished sound, once it is made (0: the project has no sound).
    var soundBytes: Int64?

    /// Share of the frames already rendered, 0...1.
    var progress: Double {
        Double(finished.keys.reduce(0) { $0 + plan.frames(of: $1).count }) / Double(max(1, plan.frameCount))
    }

    /// Changes when the project, the subtitle style, the export settings or the app version change. The name of
    /// the project, the playhead and the save time do not matter.
    static func fingerprint(project: Project, style: StyleSettings, options: ExportOptions, appVersion: String = AppInfo.version) -> String {
        struct Content: Encodable {
            let project: Project
            let style: StyleSettings
            let options: ExportOptions
            let appVersion: String
        }
        var p = project
        p.name = ""
        p.position = 0
        p.savedAt = Date(timeIntervalSince1970: 0)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(Content(project: p, style: style, options: options, appVersion: appVersion)) else {
            // Never equal to anything: such an export just cannot be resumed.
            return UUID().uuidString
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The one unfinished export and its files. A new export replaces it; old leftovers are removed.
final class ExportJobStore: Sendable {
    static let shared = ExportJobStore(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("export-job", isDirectory: true))
    /// Unfinished exports older than this are deleted.
    static let lifetime: TimeInterval = 3 * 24 * 3600

    let directory: URL
    private var manifest: URL { directory.appendingPathComponent("job.json") }

    init(directory: URL) {
        self.directory = directory
    }

    func segmentURL(_ n: Int) -> URL { directory.appendingPathComponent(String(format: "segment-%05d.mov", n)) }
    var soundURL: URL { directory.appendingPathComponent("sound.caf") }

    static func size(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    /// The unfinished export with the parts that are really there.
    func load(now: Date = Date()) -> ExportJob? {
        guard let data = try? Data(contentsOf: manifest), var job = try? JSONDecoder().decode(ExportJob.self, from: data) else {
            clear()
            return nil
        }
        if now.timeIntervalSince(job.created) > Self.lifetime {
            clear()
            return nil
        }
        job.finished = job.finished.filter { $0.value > 0 && Self.size(segmentURL($0.key)) == $0.value }
        if let bytes = job.soundBytes, bytes > 0, Self.size(soundURL) != bytes { job.soundBytes = nil }
        return job
    }

    /// Starts a new job in an empty folder.
    func begin(_ job: ExportJob) throws {
        clear()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        try save(job)
    }

    /// Fails when the folder is gone: a cancelled job must not come back.
    func save(_ job: ExportJob) throws {
        try JSONEncoder().encode(job).write(to: manifest, options: .atomic)
    }

    func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Bytes of the finished parts.
    func storedBytes(_ job: ExportJob) -> Int64 { job.finished.values.reduce(0, +) + (job.soundBytes ?? 0) }
}

/// Whether iOS lets this phone use the GPU in the background. Rendering needs it, and developers report that
/// current iPhones do not have it, so nothing relies on it: interrupted exports are resumed instead.
enum BackgroundGPU {
    static var isSupported: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return BGTaskScheduler.supportedResources.contains(.gpu) }
        #endif
        return false
    }
}
