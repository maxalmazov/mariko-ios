import AVFoundation
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import ffmpegkit

/// Step log of one import: shown in the error window and copied with it.
final class ImportLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private let started = Date()

    func add(_ s: String) {
        lock.lock()
        lines.append(String(format: "[%5.1f s] ", Date().timeIntervalSince(started)) + s)
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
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

    /// Checks the file, converts it with FFmpeg when iOS cannot play it, and returns a clip.
    /// `stage` reports a message and an optional fraction.
    static func prepare(file: String, name: String, stage: @escaping @Sendable (String, Double?) -> Void) async throws -> Clip {
        let log = ImportLog()
        let url = MediaStore.url(for: file)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        let type = UTType(filenameExtension: url.pathExtension)?.localizedDescription ?? url.pathExtension.uppercased()
        log.add("file \(url.pathExtension.lowercased()), \(byteString(size))")

        func fail(_ reason: String, _ p: Probe) -> ImportFailure {
            ImportFailure(reason: reason, fileName: name, size: byteString(size), type: type, tracks: p.tracks, log: log.text)
        }

        if size == 0 {
            log.add("empty file")
            throw fail(localized("The file is empty or could not be copied."), Probe())
        }

        stage(localized("Checking the video"), nil)
        var p = await probe(url, log: log)
        if p.ok {
            do {
                let clip = try await withTimeout(30) { try await MediaStore.makeClip(file: file, name: name) }
                log.add("added as is")
                return clip
            } catch {
                log.add("makeClip failed: \(error.localizedDescription)")
                p.ok = false
                p.reason = localized("iOS could not read the video.")
            }
        }

        // iOS cannot play it: convert to H.264 + AAC MP4.
        log.add("needs conversion: \(p.reason)")
        let out = UUID().uuidString + ".mp4"
        let outURL = MediaStore.url(for: out)
        let attempts: [[String]] = [
            ["-c:v", "h264_videotoolbox", "-b:v", "12M", "-allow_sw", "1", "-c:a", "aac_at", "-b:a", "192k"],
            ["-c:v", "mpeg4", "-q:v", "3", "-c:a", "aac_at", "-b:a", "192k"],
            ["-c:v", "mpeg4", "-q:v", "3", "-c:a", "aac", "-b:a", "192k"],
        ]
        var converted = false
        for (k, codec) in attempts.enumerated() {
            try Task.checkCancellation()
            log.add("ffmpeg attempt \(k + 1): \(codec[1]) / \(codec[codec.count - 3])")
            let args = ["-y", "-hide_banner", "-i", url.path, "-map", "0:v:0", "-map", "0:a:0?",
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
        guard p2.ok else {
            try? FileManager.default.removeItem(at: outURL)
            throw fail(localized("The converted video could not be opened."), p2)
        }
        do {
            let clip = try await withTimeout(30) { try await MediaStore.makeClip(file: out, name: name) }
            try? FileManager.default.removeItem(at: url)
            log.add("added after conversion")
            return clip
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
func withTimeout<T: Sendable>(_ seconds: Double, _ job: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { g in
        g.addTask { try await job() }
        g.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw TimeoutError()
        }
        defer { g.cancelAll() }
        guard let v = try await g.next() else { throw TimeoutError() }
        return v
    }
}

/// FFmpegKit call as async: true on success; cancelling the task cancels the session.
enum FFmpegRunner {
    private final class Box: @unchecked Sendable {
        var session: FFmpegSession?
        var duration: Double
        var lastLog = ""
        init(_ d: Double) { duration = d }
    }

    static func run(_ args: [String], duration: Double, log: ImportLog, progress: @escaping @Sendable (Double?) -> Void) async throws -> Bool {
        let box = Box(duration)
        let ok: Bool = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Bool, Error>) in
                box.session = FFmpegKit.execute(withArgumentsAsync: args, withCompleteCallback: { s in
                    guard let s else {
                        cont.resume(returning: false)
                        return
                    }
                    let rc = s.getReturnCode()
                    if ReturnCode.isCancel(rc) {
                        cont.resume(throwing: CancellationError())
                    } else {
                        let success = ReturnCode.isSuccess(rc)
                        if !success { log.add("ffmpeg rc \(rc?.getValue() ?? -1): " + box.lastLog) }
                        cont.resume(returning: success)
                    }
                }, withLogCallback: { l in
                    guard let m = l?.getMessage() else { return }
                    let line = m.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !line.isEmpty { box.lastLog = String(line.suffix(300)) }
                    // "Duration: 00:01:23.45" when AVFoundation could not tell the length.
                    if box.duration <= 0, let r = line.range(of: "Duration: ") {
                        let t = line[r.upperBound...].prefix(11).split(separator: ":")
                        if t.count == 3, let h = Double(t[0]), let mi = Double(t[1]), let se = Double(t[2]) {
                            box.duration = h * 3600 + mi * 60 + se
                        }
                    }
                }, withStatisticsCallback: { st in
                    guard let st, box.duration > 0 else { return }
                    progress(min(1, max(0, st.getTime() / 1000 / box.duration)))
                })
            }
        } onCancel: {
            box.session?.cancel()
        }
        return ok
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
                    .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface))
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
                        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.surface))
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
