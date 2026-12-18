import AVFoundation
import Foundation
import os
import SwiftUI
import UniformTypeIdentifiers
import ffmpegkit

/// Step log of one import: shown in the error window and copied with it.
final class ImportLog: Sendable {
    private let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
    private let started = Date()

    func add(_ s: String) {
        let line = String(format: "[%5.1f s] ", Date().timeIntervalSince(started)) + s
        lines.withLock { $0.append(line) }
    }

    var text: String { lines.withLock { $0.joined(separator: "\n") } }
}

/// A video that could not be added, with everything needed to understand why.
struct ImportFailure: LocalizedError, Identifiable {
    let id = UUID()
    let reason: String
    let fileName: String
    let size: String
    let type: String
    let tracks: String
    let log: String

    var errorDescription: String? { reason }

    /// Plain report for the clipboard (English labels, so it can be sent to the developer as is).
    var report: String {
        """
        Mariko import report
        App: \(AppInfo.version) (\(AppInfo.build))
        Reason: \(reason)
        File: \(fileName)
        Size: \(size)
        Type: \(type)
        Tracks: \(tracks)

        \(log)
        """
    }
}

enum VideoImporter {
    struct Probe {
        var ok = false
        var reason = ""
        var tracks = "-"
        var duration: Double = 0
    }

    /// File types accepted from "Files": everything AVFoundation knows, plus containers FFmpeg converts.
    static let fileTypes: [UTType] = {
        var t: [UTType] = [.movie, .video, .audiovisualContent, .mpeg4Movie, .quickTimeMovie, .avi, .mpeg, .mpeg2Video]
        for ext in ["mkv", "webm", "flv", "wmv", "asf", "ts", "mts", "m2ts", "ogv", "3gp", "vob", "mxf", "divx"] {
            if let u = UTType(filenameExtension: ext) { t.append(u) }
        }
        return t
    }()

    static func byteString(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    /// Imports the staged file at `staged` (see `ImportStaging`) as one transaction: checks it, converts it
    /// with FFmpeg when iOS cannot play it, and only then moves the final file into the media folder.
    /// On failure or cancellation the staging folder is removed and the media folder is untouched.
    static func prepare(staged: URL, name: String, stage: @escaping @Sendable (String, Double?) -> Void) async throws -> Clip {
        defer { ImportStaging.discard(staged) }
        let log = ImportLog()
        let size = (try? staged.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        let type = UTType(filenameExtension: staged.pathExtension)?.localizedDescription ?? staged.pathExtension.uppercased()
        log.add("file \(staged.pathExtension.lowercased()), \(byteString(size))")

        func fail(_ reason: String, _ p: Probe) -> ImportFailure {
            ImportFailure(reason: reason, fileName: name, size: byteString(size), type: type, tracks: p.tracks, log: log.text)
        }

        /// Moves a checked file into the media folder: the commit of the transaction.
        func commit(_ source: URL, ext: String) async throws -> Clip {
            try Task.checkCancellation()
            let file = UUID().uuidString + "." + ext
            let clip = try await withTimeout(30) { try await MediaStore.makeClip(reading: source, file: file, name: name) }
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: source, to: MediaStore.url(for: file))
            return clip
        }

        if size == 0 {
            log.add("empty file")
            throw fail(localized("The file is empty or could not be copied."), Probe())
        }

        stage(localized("Checking the video"), nil)
        var p = await probe(staged, log: log)
        try Task.checkCancellation()
        if p.ok {
            do {
                let clip = try await commit(staged, ext: staged.pathExtension.isEmpty ? "mov" : staged.pathExtension.lowercased())
                log.add("added as is")
                return clip
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log.add("makeClip failed: \(error.localizedDescription)")
                p.ok = false
                p.reason = localized("iOS could not read the video.")
            }
        }

        // iOS cannot play it: convert to H.264 + AAC MP4, inside the staging folder.
        log.add("needs conversion: \(p.reason)")
        do {
            try DiskSpace.require(size + size / 2)
        } catch {
            log.add("not enough space: \(DiskSpace.available) bytes free")
            throw fail(error.localizedDescription, p)
        }
        let outURL = staged.deletingLastPathComponent().appendingPathComponent("converted.mp4")
        let attempts: [[String]] = [
            ["-c:v", "h264_videotoolbox", "-b:v", "12M", "-allow_sw", "1", "-c:a", "aac_at", "-b:a", "192k"],
            ["-c:v", "mpeg4", "-q:v", "3", "-c:a", "aac_at", "-b:a", "192k"],
            ["-c:v", "mpeg4", "-q:v", "3", "-c:a", "aac", "-b:a", "192k"],
        ]
        var converted = false
        for (k, codec) in attempts.enumerated() {
            try Task.checkCancellation()
            log.add("ffmpeg attempt \(k + 1): \(codec[1]) / \(codec[codec.count - 3])")
            let args = ["-y", "-hide_banner", "-i", staged.path, "-map", "0:v:0", "-map", "0:a:0?",
                        "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p"] + codec + ["-movflags", "+faststart", outURL.path]
            if try await FFmpegRunner.run(args, duration: p.duration, log: log, progress: { f in stage(localized("Converting the video"), f) }) {
                converted = true
                break
            }
            try? FileManager.default.removeItem(at: outURL)
        }
        guard converted else {
            throw fail(p.reason.isEmpty ? localized("The format is not supported and could not be converted.") : p.reason + " " + localized("Conversion did not help."), p)
        }

        stage(localized("Checking the video"), nil)
        let p2 = await probe(outURL, log: log)
        guard p2.ok else { throw fail(localized("The converted video could not be opened."), p2) }
        do {
            let clip = try await commit(outURL, ext: "mp4")
            log.add("added after conversion")
            return clip
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw fail(localized("The converted video could not be opened."), p2)
        }
    }

    /// Asks AVFoundation whether the file can be played and decoded, with a time limit.
    static func probe(_ url: URL, log: ImportLog) async -> Probe {
        do {
            return try await withTimeout(25) {
                var p = Probe()
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
                let (playable, duration) = try await asset.load(.isPlayable, .duration)
                p.duration = duration.seconds.isFinite ? duration.seconds : 0
                let videos = try await asset.loadTracks(withMediaType: .video)
                let audios = try await asset.loadTracks(withMediaType: .audio)
                var desc: [String] = []
                var decodable = true
                for v in videos {
                    let (size, fmts, ok) = try await v.load(.naturalSize, .formatDescriptions, .isDecodable)
                    let codec = fmts.first.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? "?"
                    desc.append("video \(codec) \(Int(size.width))x\(Int(size.height))\(ok ? "" : " (not decodable)")")
                    decodable = decodable && ok
                }
                for a in audios {
                    let fmts = try await a.load(.formatDescriptions)
                    desc.append("audio " + (fmts.first.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? "?"))
                }
                p.tracks = desc.isEmpty ? localized("none") : desc.joined(separator: ", ")
                log.add("probe: playable \(playable), \(String(format: "%.1f", p.duration)) s, \(p.tracks)")
                if videos.isEmpty {
                    p.reason = localized("No video track was found in the file.")
                } else if !decodable || !playable {
                    p.reason = localized("iOS does not support this video codec.")
                } else if p.duration < 0.05 {
                    p.reason = localized("The video is too short or damaged.")
                } else {
                    p.ok = true
                }
                return p
            }
        } catch {
            log.add("probe failed: \(error.localizedDescription)")
            var p = Probe()
            p.reason = error is TimeoutError ? localized("The video took too long to open.") : localized("iOS could not read the video.")
            return p
        }
    }

    static func fourCC(_ c: FourCharCode) -> String {
        let b = [UInt8((c >> 24) & 255), UInt8((c >> 16) & 255), UInt8((c >> 8) & 255), UInt8(c & 255)]
        let s = String(bytes: b, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
        return s.isEmpty ? String(c) : s
    }
}

struct TimeoutError: LocalizedError {
    var errorDescription: String? { localized("The video took too long to open.") }
}

/// Runs `job`, giving up after `seconds`.
///
/// Returns the job's result or rethrows its error if it ends first; throws `TimeoutError` when the deadline
/// passes first, and `CancellationError` when the calling task is cancelled first. In every case control
/// returns to the caller as soon as the first of these happens: the job and the timer are unstructured
/// tasks owned by a `TimeoutRace`, so nothing waits for a job that ignores cancellation.
///
/// Cancellation: when the timeout or the caller wins, the job's task is cancelled. A job that does not
/// check for cancellation (a blocking or non-cooperative API) keeps running until it returns by itself;
/// its result or error is then discarded and it holds no reference to the caller. Jobs passed here must
/// therefore have no side effects that matter after a timeout (in this app they only read a file).
func withTimeout<T: Sendable>(_ seconds: Double, _ job: @escaping @Sendable () async throws -> T) async throws -> T {
    let race = TimeoutRace<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            race.install(continuation)
            let work = Task {
                do {
                    race.finish(.success(try await job()))
                } catch {
                    race.finish(.failure(error))
                }
            }
            let timer = Task {
                do {
                    try await Task.sleep(for: .seconds(max(0, seconds)))
                } catch {
                    return // The race ended first and cancelled the timer.
                }
                race.finish(.failure(TimeoutError()))
            }
            race.attach(work: work, timer: timer)
        }
    } onCancel: {
        race.finish(.failure(CancellationError()))
    }
}

/// The meeting point of a job, its timer and the caller's cancellation: the first `finish` wins.
///
/// It resumes the caller's continuation exactly once, cancels the job and the timer, and then drops every
/// reference (continuation and tasks), which also breaks the task -> race -> task cycle. A `finish` that
/// arrives before the continuation is installed (the caller was already cancelled) is kept and delivered
/// on `install`; tasks attached after the end are cancelled at once.
/// `@unchecked Sendable`: every field is inside `state` and only touched under its lock.
final class TimeoutRace<T: Sendable>: @unchecked Sendable {
    private struct State {
        var continuation: CheckedContinuation<T, Error>?
        var outcome: Result<T, Error>?
        var work: Task<Void, Never>?
        var timer: Task<Void, Never>?
        var ended = false
        var deliveries = 0
        var lateFinishes = 0
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    /// How many times the caller was resumed (always 0 or 1) and how many results came after the end.
    var deliveries: Int { state.withLockUnchecked { $0.deliveries } }
    var lateFinishes: Int { state.withLockUnchecked { $0.lateFinishes } }
    var hasEnded: Bool { state.withLockUnchecked { $0.ended } }

    func install(_ c: CheckedContinuation<T, Error>) {
        let ready: Result<T, Error>? = state.withLockUnchecked { s in
            guard let outcome = s.outcome, s.deliveries == 0 else {
                s.continuation = c
                return nil
            }
            s.deliveries = 1
            return outcome
        }
        if let ready { c.resume(with: ready) }
    }

    func attach(work: Task<Void, Never>, timer: Task<Void, Never>) {
        let endedAlready = state.withLockUnchecked { s -> Bool in
            if s.ended { return true }
            s.work = work
            s.timer = timer
            return false
        }
        if endedAlready {
            work.cancel()
            timer.cancel()
        }
    }

    /// Ends the race with `outcome` if it has not ended yet; returns whether this call won.
    @discardableResult
    func finish(_ outcome: Result<T, Error>) -> Bool {
        let won = state.withLockUnchecked { s -> (CheckedContinuation<T, Error>?, Task<Void, Never>?, Task<Void, Never>?)? in
            if s.ended {
                s.lateFinishes += 1
                return nil
            }
            s.ended = true
            let c = s.continuation
            if c != nil {
                s.deliveries = 1
            } else {
                s.outcome = outcome // Delivered by `install`.
            }
            let tasks = (c, s.work, s.timer)
            s.continuation = nil
            s.work = nil
            s.timer = nil
            return tasks
        }
        guard let (continuation, work, timer) = won else { return false }
        continuation?.resume(with: outcome)
        work?.cancel()
        timer?.cancel()
        return true
    }
}

/// FFmpegKit call as async: true on success; cancelling the task cancels the session.
/// Every run writes its log to Caches/ffmpeg-logs; logs older than a day are deleted (see Housekeeping).
enum FFmpegRunner {
    /// State shared by FFmpegKit's log, statistics and completion callbacks, which run on different
    /// threads: every field is behind one lock. `@unchecked` only because FFmpegSession and
    /// FileHandle are not marked Sendable; they are only touched inside the lock.
    private final class Box: @unchecked Sendable {
        private struct State {
            var session: FFmpegSession?
            var duration: Double
            var lastLog = ""
            var file: FileHandle?
        }
        private let state: OSAllocatedUnfairLock<State>

        init(_ d: Double, file: FileHandle?) {
            state = OSAllocatedUnfairLock(uncheckedState: State(duration: d, file: file))
        }

        var duration: Double { state.withLockUnchecked { $0.duration } }
        var lastLog: String { state.withLockUnchecked { $0.lastLog } }
        func setSession(_ s: FFmpegSession?) { state.withLockUnchecked { $0.session = s } }
        func cancel() { state.withLockUnchecked { $0.session }?.cancel() }
        func write(_ text: String) { state.withLockUnchecked { $0.file?.write(Data(text.utf8)) } }

        func noteLine(_ line: String) {
            state.withLockUnchecked { s in
                if !line.isEmpty { s.lastLog = String(line.suffix(300)) }
                // "Duration: 00:01:23.45" when AVFoundation could not tell the length.
                if s.duration <= 0, let r = line.range(of: "Duration: ") {
                    let t = line[r.upperBound...].prefix(11).split(separator: ":")
                    if t.count == 3, let h = Double(t[0]), let mi = Double(t[1]), let se = Double(t[2]) {
                        s.duration = h * 3600 + mi * 60 + se
                    }
                }
            }
        }

        /// Closes the log and drops the session (breaking the session <-> callback cycle).
        func close(result: String) {
            state.withLockUnchecked { s in
                s.file?.write(Data("\nresult: \(result)\n".utf8))
                try? s.file?.close()
                s.file = nil
                s.session = nil
            }
        }
    }

    static let logDirectory: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ffmpeg-logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static func openLog() -> FileHandle? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let url = logDirectory.appendingPathComponent("ffmpeg-\(f.string(from: Date()))-\(UUID().uuidString.prefix(4)).log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try? FileHandle(forWritingTo: url)
    }

    static func run(_ args: [String], duration: Double, log: ImportLog, progress: @escaping @Sendable (Double?) -> Void) async throws -> Bool {
        // Sessions keep every log line and per-frame statistics in memory: keep none of the old ones.
        FFmpegKitConfig.setSessionHistorySize(1)
        let box = Box(duration, file: openLog())
        box.write("ffmpeg " + args.joined(separator: " ") + "\n")
        let ok: Bool = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Bool, Error>) in
                let session = FFmpegKit.execute(withArgumentsAsync: args, withCompleteCallback: { s in
                    let rc = s?.getReturnCode()
                    let cancelled = rc.map { ReturnCode.isCancel($0) } ?? false
                    let success = rc.map { ReturnCode.isSuccess($0) } ?? false
                    if !success && !cancelled { log.add("ffmpeg rc \(rc?.getValue() ?? -1): " + box.lastLog) }
                    box.close(result: success ? "ok" : cancelled ? "cancelled" : "failed")
                    FFmpegKitConfig.clearSessions()
                    if cancelled {
                        cont.resume(throwing: CancellationError())
                    } else {
                        cont.resume(returning: success)
                    }
                }, withLogCallback: { l in
                    guard let m = l?.getMessage() else { return }
                    box.write(m)
                    box.noteLine(m.trimmingCharacters(in: .whitespacesAndNewlines))
                }, withStatisticsCallback: { st in
                    guard let st, box.duration > 0 else { return }
                    progress(min(1, max(0, st.getTime() / 1000 / box.duration)))
                })
                box.setSession(session)
            }
        } onCancel: {
            box.cancel()
        }
        return ok
    }
}

/// Free space checks before copying, converting and exporting big videos.
enum DiskSpace {
    struct NotEnoughSpace: LocalizedError {
        let needed: Int64
        let available: Int64

        var errorDescription: String? {
            localized("Not enough free space: about %@ is needed, %@ is free. Free some space on the phone and try again.",
                      VideoImporter.byteString(needed), VideoImporter.byteString(available))
        }
    }

    /// Bytes the app can use now (what iOS would free for an important task included).
    static var available: Int64 {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let v = values?.volumeAvailableCapacityForImportantUsage, v > 0 { return v }
        return Int64(values?.volumeAvailableCapacity ?? Int.max)
    }

    /// Throws when fewer than `bytes` plus a 200 MB reserve are free.
    static func require(_ bytes: Int64, available free: Int64 = DiskSpace.available) throws {
        let needed = max(0, bytes) + 200_000_000
        if free < needed { throw NotEnoughSpace(needed: needed, available: free) }
    }
}

/// Cleaning at launch: FFmpeg logs older than a day and exports left behind by a crash.
enum Housekeeping {
    static let maximumLogAge: TimeInterval = 24 * 3600

    static func run() {
        Task.detached(priority: .background) {
            removeFiles(in: FFmpegRunner.logDirectory, olderThan: maximumLogAge)
            removeFiles(in: FileManager.default.temporaryDirectory, olderThan: maximumLogAge) { $0.lastPathComponent.hasPrefix("Mariko-") }
            // Imports interrupted by a crash or a kill.
            removeFiles(in: ImportStaging.root, olderThan: 3600)
            removeFiles(in: FileManager.default.temporaryDirectory, olderThan: maximumLogAge) { $0.pathExtension == "download" }
        }
    }

    /// Deletes files in `dir` modified more than `age` seconds ago (and matching `filter`). Returns how many.
    @discardableResult
    static func removeFiles(in dir: URL, olderThan age: TimeInterval, now: Date = Date(), where filter: (URL) -> Bool = { _ in true }) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var removed = 0
        for url in files where filter(url) {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            if now.timeIntervalSince(date) > age, (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }
}

/// Window with the reason a video could not be added, the file details, the step log and a copy button.
struct ImportErrorView: View {
    let failure: ImportFailure
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                IconButton(icon: "ic_close") { dismiss() }
                MText(localized("Could not add the video"), size: 20, bold: true)
                Spacer()
            }
            .padding(.leading, 4)
            .frame(height: 56)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    MText(failure.reason, size: 16, bold: true)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 6) {
                        line(localized("File"), failure.fileName)
                        line(localized("Size"), failure.size)
                        line(localized("Type"), failure.type)
                        line(localized("Tracks"), failure.tracks)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Theme.surface))
                    MText(localized("What you can do: try \"From files\" instead of the gallery, or convert the video to MP4 on a computer."),
                          size: 13, color: Theme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                    SectionLabel(text: localized("Step log"))
                    Text(verbatim: failure.log.isEmpty ? "-" : failure.log)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.text2)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall + 2).fill(Theme.surface))
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            PrimaryButton(label: copied ? localized("Copied") : localized("Copy the details")) {
                UIPasteboard.general.string = failure.report
                copied = true
            }
            .padding(16)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private func line(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            MText(k, size: 13, color: Theme.text2).frame(width: 84, alignment: .leading)
            MText(v, size: 13).fixedSize(horizontal: false, vertical: true)
        }
    }
}
