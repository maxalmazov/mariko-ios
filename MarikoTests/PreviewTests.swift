import AVFoundation
import Foundation
import Testing
@testable import Mariko

@Suite("Preview follows the project", .serialized)
@MainActor
struct PreviewTests {
    /// A new player item while a seek of the old one was running left the preview waiting forever.
    @Test func seeksStillWorkAfterManyRebuilds() async throws {
        let video = try await PlainMedia.video(frames: 48, channel: 2)
        defer { try? FileManager.default.removeItem(at: video) }
        let ed = Editor()
        ed.project = Project(name: "")
        ed.project.clips = [PlainMedia.clip(video, from: 0, seconds: 2, of: 2)]
        for i in 0..<12 {
            ed.project.clips[0].duration = 2 - Double(i % 3) * 0.1
            ed.rebuild()
            ed.seek(to: Double(i) / 10)
            try await Task.sleep(for: .milliseconds(20 + i * 15))
        }
        ed.seek(to: 1.25)
        let end = Date().addingTimeInterval(20)
        while abs(ed.player.currentTime().seconds - 1.25) > 0.05, Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        #expect(abs(ed.player.currentTime().seconds - 1.25) <= 0.05, "the player stands at \(ed.player.currentTime().seconds)")
    }

    @Test func aPartEndsWithItsPicture() async throws {
        // Two frames of sound after the last picture.
        #expect(MediaStore.pictureLength(whole: 3.021, pictureEnd: 3) == 3)
        #expect(MediaStore.pictureLength(whole: 3, pictureEnd: 3) == 3)
        // A picture with a long sound under it, or a file that does not tell: as before.
        #expect(MediaStore.pictureLength(whole: 30, pictureEnd: 1) == 30)
        #expect(MediaStore.pictureLength(whole: 3, pictureEnd: .nan) == 3)
        #expect(MediaStore.pictureLength(whole: 3, pictureEnd: 0) == 3)
    }
}
