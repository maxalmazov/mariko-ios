import AVFoundation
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
        case .noVideoTrack: return L("Could not open the video.")
        case .speechDenied: return L("Speech recognition access is denied. Allow it in Settings.")
        case .speechUnavailable: return L("Speech recognition is not available for this language right now.")
        case .exportFailed: return L("Could not create the video.")
        case .photosDenied: return L("Photos access is denied. Allow it in Settings.")
        case .cancelled: return L("Cancelled")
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
        return L("Project %@", f.string(from: Date()))
    }
}

/// Frames for the timeline film strip, generated on demand and cached.
@MainActor
final class FilmStrip: ObservableObject {
    static let shared = FilmStrip()
    @Published private(set) var version = 0
    private var cache: [String: CGImage] = [:]
    private var pending = Set<String>()
    private var generators: [String: AVAssetImageGenerator] = [:]

    private static func key(_ file: String, _ sec: Int) -> String { "\(file)@\(sec)" }

    /// The frame nearest to `seconds` (whole seconds); queues generation when missing.
    func frame(file: String, url: URL, seconds: Double) -> CGImage? {
        let sec = max(0, Int(seconds.rounded()))
        let k = FilmStrip.key(file, sec)
        if let img = cache[k] { return img }
        if !pending.contains(k) {
            pending.insert(k)
            let gen = generator(file: file, url: url)
            Task { [weak self] in
                let img = try? await gen.image(at: CMTime(seconds: Double(sec), preferredTimescale: 600)).image
                await MainActor.run {
                    guard let self else { return }
                    self.pending.remove(k)
                    if let img {
                        self.cache[k] = img
                        self.version += 1
                    }
                }
            }
        }
        // Fall back to any nearby cached frame.
        for d in 1...3 {
            if let img = cache[FilmStrip.key(file, max(0, sec - d))] ?? cache[FilmStrip.key(file, sec + d)] { return img }
        }
        return nil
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
