import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Mariko

@Suite("A song longer than the video", .serialized)
@MainActor
struct LongSongTests {
    private func editor(video: Double = 4, song: Double = 10) -> Editor {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mp4", duration: video)
        ed.project.audios = [AudioTrack(file: "m.m4a", name: "M", duration: song)]
        ed.panel = .sound
        ed.selectedAudio = 0
        return ed
    }

    @Test func theTimelineReachesTheEndOfTheSong() {
        let ed = editor()
        #expect(ed.total == 4 && ed.timelineEnd == 10)
        ed.seek(to: 8)
        #expect(ed.pos == 8)
        ed.seek(to: 50)
        #expect(ed.pos == 10)
        ed.project.audios[0].loop = true
        #expect(ed.timelineEnd == 10, "Repeating goes to the end of the video, not further")
        ed.project.audios[0].duration = 1
        #expect(ed.timelineEnd == 4)
    }

    @Test func piecesAreCutShortenedAndMoved() {
        let ed = editor()
        ed.seek(to: 6)
        ed.splitTrack(0)
        #expect(ed.project.audios.map(\.start) == [0, 6] && ed.project.audios.map(\.duration) == [6, 4])
        #expect(ed.project.audios.allSatisfy { !$0.loop } && ed.selectedAudio == 1)
        ed.project.audios[0].trimEnd(by: -3)
        #expect(ed.project.audios[0].end(total: ed.total) == 3, "Its end is where it was put, not at the end of the video")
        // The right piece goes from behind the video into it, without a leap.
        ed.moveTrack(1, to: 5.9)
        #expect(ed.project.audios[1].start == 5.9)
        ed.moveTrack(1, to: 1)
        #expect(ed.project.audios[1].start == 1)
        ed.moveTrack(1, to: 7)
        #expect(ed.project.audios[1].start == 3.8, "Not out of the video again")
    }

    /// The panel asked for the deleted track while it was being drawn for the last time.
    @Test func deletingTheLastPieceDoesNotCrash() async throws {
        let ed = editor()
        ed.prefs.tourSeen = true
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIHostingController(rootView: EditorView(editor: ed))
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(500))
        ed.seek(to: 6)
        for _ in 0..<3 {
            ed.splitTrack(0)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            #expect(ed.selectedAudio == 1)
            ed.deleteTrack(1)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            #expect(ed.project.audios.count == 1 && ed.selectedAudio == nil && ed.pos <= ed.timelineEnd)
            ed.undo()
            ed.undo()
            ed.selectedAudio = 0
            ed.seek(to: 6)
        }
    }

    @Test func anAddedSongIsWholeAndPlaysOnce() async throws {
        let audio = try TestMedia.makeAudio(seconds: 6, in: FileManager.default.temporaryDirectory)
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mp4", duration: 2)
        ed.addMusic(from: audio)
        for _ in 0..<100 where ed.project.audios.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        let a = try #require(ed.project.audios.first)
        defer { MediaStore.discard([a.file]); try? FileManager.default.removeItem(at: audio) }
        #expect(abs(a.duration - 6) < 0.1 && !a.loop)
    }

    /// The preview goes on with the sound over a black picture; the export ends with the video.
    @Test func thePreviewHasTheRestAndTheExportDoesNot() async throws {
        let video = try await TestMedia.makeVideo(seconds: 2, in: MediaStore.dir), audio = try TestMedia.makeAudio(seconds: 5, in: MediaStore.dir)
        defer { MediaStore.discard([video.lastPathComponent, audio.lastPathComponent]) }
        var p = TestMedia.project(file: video.lastPathComponent, duration: 2)
        var a = AudioTrack(file: audio.lastPathComponent, name: "M", duration: 5)
        a.fadeOut = 0.5
        p.audios = [a]
        let size = CGSize(width: 160, height: 120)
        let preview = try await CompositionBuilder.build(project: p, renderSize: size, fps: 24, subtitles: nil, includesWholeSound: true)
        #expect(abs(preview.asset.duration.seconds - 5) < 0.1)
        let parts = preview.video.instructions.compactMap { $0 as? FrameInstruction }
        #expect(parts.last?.main == nil && parts.dropLast().allSatisfy { $0.main != nil } && parts.count >= 2)
        #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.timeRange.end == $1.timeRange.start })
        #expect(try #require(parts.last).timeRange.end >= preview.asset.duration)
        let sound = try #require(preview.audioMix?.inputParameters.last)
        #expect((sound.volume(at: 1.99) ?? 1) < 0.1 && (sound.volume(at: 4) ?? 0) > 0.9, "The fade is at the end of the video")
        // The black picture is really drawn.
        let images = AVAssetImageGenerator(asset: preview.asset)
        images.videoComposition = preview.video
        _ = try await images.image(at: CMTime(seconds: 3.5, preferredTimescale: 600)).image

        let export = try await CompositionBuilder.build(project: p, renderSize: size, fps: 24, subtitles: nil)
        #expect(abs(export.asset.duration.seconds - 2) < 0.1)
        #expect(export.video.instructions.compactMap { $0 as? FrameInstruction }.allSatisfy { $0.main != nil })
    }
}
