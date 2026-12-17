import AVFoundation
import Foundation
import Testing
@testable import Mariko

@Suite("Timed text")
struct TimedTextTests {
    @Test func segmentsCoverTheWholeVideoWithoutGaps() {
        let cues = [Cue(start: 1, end: 2, text: "one"), Cue(start: 3, end: 4, text: "two")]
        let s = TimedText.segments(of: cues, total: 5)
        #expect(s.first?.start == 0)
        #expect(s.last?.end == 5)
        #expect(zip(s, s.dropFirst()).allSatisfy { $0.end == $1.start })
        #expect(s.map(\.text) == ["", "one", "", "two", ""])
    }

    @Test func overlappingCuesAreShownTogether() {
        let cues = [Cue(start: 1, end: 3, text: "first"), Cue(start: 2, end: 4, text: "second")]
        let s = TimedText.segments(of: cues, total: 5)
        #expect(s.map(\.text) == ["", "first", "first\nsecond", "second", ""])
        #expect(s[2].start == 2 && s[2].end == 3)
    }

    @Test func cuesPastTheEndAreCut() {
        let s = TimedText.segments(of: [Cue(start: 4, end: 9, text: "late")], total: 5)
        #expect(s.last?.end == 5)
        #expect(s.last?.text == "late")
    }

    @Test func payloadKeepsUnicode() {
        let text = "\u{041F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}, \u{043C}\u{0438}\u{0440}! \u{1F600}"
        let data = TimedText.payload(text)
        #expect(Int(data[0]) << 8 | Int(data[1]) == text.utf8.count)
        #expect(TimedText.text(ofPayload: data) == text)
        #expect(TimedText.text(ofPayload: TimedText.payload("")) == "")
    }

    @Test func sampleBufferHasTheTiming() throws {
        let buffer = try TimedText.sampleBuffer(for: .init(start: 1.5, end: 2.25, text: "hi"))
        #expect(abs(CMSampleBufferGetPresentationTimeStamp(buffer).seconds - 1.5) < 0.01)
        #expect(abs(CMSampleBufferGetDuration(buffer).seconds - 0.75) < 0.01)
        #expect(CMFormatDescriptionGetMediaSubType(try #require(CMSampleBufferGetFormatDescription(buffer))) == FourCharCode(kCMTextFormatType_3GText))
    }

    @Test func subtitleModeIsStoredInTheProject() throws {
        var p = Project(name: "P")
        for mode in ExportOptions.Subtitles.allCases {
            p.subtitleExport = mode
            #expect(p.subtitleExport == mode)
        }
        let old = try JSONDecoder().decode(Project.self, from: Data(#"{"id": "a", "name": "Old", "burn": true}"#.utf8))
        #expect(old.subtitleExport == .burned)
    }
}

@Suite("Export codecs and subtitle tracks", .serialized)
struct ExportOptionsTests {
    private let cyrillic = "\u{041F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}"

    private func project(seconds: Double = 2) async throws -> (Project, URL) {
        let video = try await TestMedia.makeVideo(seconds: seconds, in: MediaStore.dir)
        var p = TestMedia.project(file: video.lastPathComponent, duration: seconds)
        p.clips[0].cues = [Cue(start: 0.5, end: 1.2, text: cyrillic), Cue(start: 1.0, end: 1.8, text: "Hello")]
        return (p, video)
    }

    /// Texts and start times of the non-empty samples of the first subtitle track.
    private func subtitleSamples(_ url: URL) async throws -> [(String, Double)] {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .subtitle).first)
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(out)
        #expect(reader.startReading())
        var result: [(String, Double)] = []
        while let buf = out.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buf) else { continue }
            var data = Data(count: CMBlockBufferGetDataLength(block))
            data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            if let text = TimedText.text(ofPayload: data), !text.isEmpty {
                result.append((text, CMSampleBufferGetPresentationTimeStamp(buf).seconds))
            }
        }
        return result
    }

    @Test func h264StillWorks() async throws {
        let (p, video) = try await project()
        defer { try? FileManager.default.removeItem(at: video) }
        let url = try await Exporter.export(project: p, style: StyleSettings(), options: ExportOptions(quality: 480, fps: 24)) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        let desc = try #require(try await track.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(desc) == kCMVideoCodecType_H264)
    }

    @Test func hevcExportIsPlayableOrClearlyRefused() async throws {
        let (p, video) = try await project()
        defer { try? FileManager.default.removeItem(at: video) }
        var options = ExportOptions(quality: 480, fps: 24)
        options.codec = .hevc
        if Exporter.isHEVCSupported {
            let url = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
            defer { try? FileManager.default.removeItem(at: url) }
            let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
            let desc = try #require(try await track.load(.formatDescriptions).first)
            #expect(CMFormatDescriptionGetMediaSubType(desc) == kCMVideoCodecType_HEVC)
            #expect(try await AVURLAsset(url: url).load(.isPlayable))
        } else {
            await #expect(throws: Exporter.ExportError.codecUnsupported) {
                _ = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
            }
        }
    }

    @Test(arguments: [ExportOptions.Codec.h264, .hevc])
    func burnedSubtitlesWorkWithEitherCodec(codec: ExportOptions.Codec) async throws {
        guard codec == .h264 || Exporter.isHEVCSupported else { return }
        let (p, video) = try await project()
        defer { try? FileManager.default.removeItem(at: video) }
        var options = ExportOptions(quality: 480, fps: 24)
        options.codec = codec
        options.subtitles = .burned
        let url = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        // Burned subtitles are in the picture: there is no subtitle track.
        #expect(try await AVURLAsset(url: url).loadTracks(withMediaType: .subtitle).isEmpty)
        #expect(!(try await AVURLAsset(url: url).loadTracks(withMediaType: .video)).isEmpty)
    }

    @Test(arguments: [ExportOptions.Codec.h264, .hevc])
    func subtitleTrackKeepsTextAndTiming(codec: ExportOptions.Codec) async throws {
        guard codec == .h264 || Exporter.isHEVCSupported else { return }
        let (p, video) = try await project()
        defer { try? FileManager.default.removeItem(at: video) }
        var options = ExportOptions(quality: 480, fps: 24)
        options.codec = codec
        options.subtitles = .track
        options.subtitleLanguage = "ru-RU"
        let url = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let samples = try await subtitleSamples(url)
        #expect(samples.map(\.0) == [cyrillic, cyrillic + "\nHello", "Hello"])
        #expect(abs(samples[0].1 - 0.5) < 0.02)
        #expect(abs(samples[1].1 - 1.0) < 0.02)
        let asset = AVURLAsset(url: url)
        let sub = try #require(try await asset.loadTracks(withMediaType: .subtitle).first)
        #expect(try await sub.load(.languageCode) == "rus")
        let videoDuration = try await asset.loadTracks(withMediaType: .video).first!.load(.timeRange).duration.seconds
        let subDuration = try await sub.load(.timeRange).duration.seconds
        #expect(abs(videoDuration - subDuration) < 0.1)
    }

    @Test func subtitleTrackCanBeTurnedOnAndOff() async throws {
        let (p, video) = try await project()
        defer { try? FileManager.default.removeItem(at: video) }
        var options = ExportOptions(quality: 480, fps: 24)
        options.subtitles = .both
        let url = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let group = try #require(try await AVURLAsset(url: url).loadMediaSelectionGroup(for: .legible))
        #expect(!group.options.isEmpty)
        // Not forced on: "off" is a valid choice.
        #expect(group.allowsEmptySelection)
    }

    @Test func missingSubtitlesAreReportedNotIgnored() async throws {
        var (p, video) = try await project()
        defer { try? FileManager.default.removeItem(at: video) }
        p.clips[0].cues = []
        var options = ExportOptions(quality: 480, fps: 24)
        options.subtitles = .track
        await #expect(throws: Exporter.ExportError.noSubtitles) {
            _ = try await Exporter.export(project: p, style: StyleSettings(), options: options) { _ in }
        }
    }

    @Test func exportErrorsHaveMessages() {
        for e in [Exporter.ExportError.codecUnsupported, .noSubtitles, .subtitleTrackUnsupported, .stalled, .emptyProject] {
            #expect(e.errorDescription?.isEmpty == false)
        }
    }
}
