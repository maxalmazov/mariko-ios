import CoreMedia
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Mariko

@Suite("Video import")
struct ImporterTests {
    @Test func fourCharacterCodes() {
        #expect(VideoImporter.fourCC(kCMVideoCodecType_H264) == "avc1")
        #expect(VideoImporter.fourCC(kCMVideoCodecType_HEVC) == "hvc1")
    }

    @Test func rareContainersCanBePicked() {
        let types = VideoImporter.fileTypes
        #expect(types.contains(.movie))
        for ext in ["mkv", "webm", "avi"] {
            if let t = UTType(filenameExtension: ext) { #expect(types.contains { t.conforms(to: $0) }, "\(ext)") }
        }
    }

    @Test func timeoutReturnsFastResults() async throws {
        let value = try await withTimeout(2) { 42 }
        #expect(value == 42)
    }

    @Test func timeoutStopsSlowWork() async {
        await #expect(throws: TimeoutError.self) {
            try await withTimeout(0.1) {
                try await Task.sleep(for: .seconds(5))
                return 0
            }
        }
    }

    @Test func importLogKeepsSteps() {
        let log = ImportLog()
        log.add("first")
        log.add("second")
        #expect(log.text.contains("first"))
        #expect(log.text.components(separatedBy: "\n").count == 2)
    }

    @Test func failureReportHasTheDetails() {
        let failure = ImportFailure(reason: "Bad codec", fileName: "clip.wmv", size: "1 MB", type: "WMV", tracks: "video WMV3", log: "step")
        #expect(failure.report.contains("Bad codec"))
        #expect(failure.report.contains("clip.wmv"))
        #expect(failure.errorDescription == "Bad codec")
    }

    @Test func emptyFileIsReportedWithoutCrashing() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("empty-\(UUID().uuidString).mov")
        try Data().write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let staged = try ImportStaging.stage(copyOf: source)
        await #expect(throws: ImportFailure.self) {
            _ = try await VideoImporter.prepare(staged: staged, name: "empty") { _, _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().path))
    }
}
