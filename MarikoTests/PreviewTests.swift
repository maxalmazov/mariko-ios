import AVFoundation
import Foundation
import Testing
import UIKit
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

    /// An editor with its player layer on the screen, paused.
    @MainActor
    private final class Screen {
        let ed = Editor()
        private let layer = AVPlayerLayer()
        private let window: UIWindow

        init() {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
            window.rootViewController = UIViewController()
            window.isHidden = false
            layer.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
            layer.player = ed.player
            window.rootViewController?.view.layer.addSublayer(layer)
        }

        func close() {
            layer.removeFromSuperlayer()
            window.isHidden = true
        }

        /// What the layer shows now.
        func color(at place: CGPoint) -> PlainMedia.RGB? { layer.displayedPixelBuffer().map { PlainMedia.colors($0, at: [place])[0] } }

        func waitFor(_ what: String, at place: CGPoint = CGPoint(x: 0.5, y: 0.5), _ fits: (PlainMedia.RGB) -> Bool) async throws {
            let start = Date()
            while Date().timeIntervalSince(start) < 8 {
                if let c = color(at: place), fits(c) {
                    print("PREVIEW \(what): after \(Int(Date().timeIntervalSince(start) * 1000)) ms")
                    return
                }
                try await Task.sleep(for: .milliseconds(30))
            }
            let last = color(at: place)
            print("PREVIEW \(what): NOT SHOWN, \(String(describing: last))")
            Issue.record("\(what) is not shown: \(String(describing: last))")
        }
    }

    @Test func aPausedPreviewShowsEveryChange() async throws {
        let red = try await PlainMedia.video(frames: 48, channel: 2), blue = try await PlainMedia.video(frames: 48, channel: 0)
        let screen = Screen(), ed = screen.ed
        defer { screen.close(); for u in [red, blue] { try? FileManager.default.removeItem(at: u) } }
        ed.project = Project(name: "")
        ed.project.clips = [PlainMedia.clip(red, from: 1, seconds: 1, of: 2)]
        // A new editor opens the last project, at its place: at the end of the first part the second one would be seen.
        ed.pos = 0
        ed.rebuild()
        try await screen.waitFor("the first video") { $0.r > 80 && $0.b < 60 }
        ed.project.clips.append(PlainMedia.clip(blue, from: 1, seconds: 1, of: 2))
        ed.clipsChanged()
        try await screen.waitFor("the video with a second part") { $0.r > 80 && $0.b < 60 }
        // Another shape of the frame: a new player item, with bars.
        ed.setAspect(1)
        let bar = CGPoint(x: 0.5, y: 0.05)
        try await screen.waitFor("black bars", at: bar) { $0.r + $0.g + $0.b < 12 }
        // Only new instructions for the same item, without moving the playhead.
        ed.setBackdrop(Backdrop(kind: .color, color: 0xFF00FF00), onlyPart: false)
        try await screen.waitFor("a green background", at: bar) { $0.g > 200 && $0.r < 60 }
        ed.setBackdrop(Backdrop(kind: .blur), onlyPart: false)
        try await screen.waitFor("a blurred background", at: bar) { $0.r > 80 && $0.g < 60 }
        ed.setFilter(4)
        ed.undo()
        ed.undo()
        try await screen.waitFor("the green background after Undo", at: bar) { $0.g > 200 && $0.r < 60 }
        // The part under the playhead goes away: the next one takes its place.
        ed.pos = 0
        ed.deleteClip()
        try await screen.waitFor("the next part") { $0.b > 80 && $0.r < 60 }
        ed.undo()
        try await screen.waitFor("the deleted part again") { $0.r > 80 && $0.b < 60 }
    }

    /// On the screens the app once closed right after pauses were cut.
    @Test func cuttingPausesManyTimes() async throws {
        let video = try await PlainMedia.video(frames: 96, channel: 2, silence: 1...2)
        let screen = Screen(), ed = screen.ed
        defer { screen.close(); try? FileManager.default.removeItem(at: video) }
        ed.project = Project(name: "")
        ed.project.clips = [PlainMedia.clip(video, from: 0, seconds: 4, of: 4, hasAudio: true)]
        ed.rebuild()
        for round in 0..<12 {
            try await Task.sleep(for: .milliseconds(round * 40))
            let id = ed.project.clips[0].id
            let ranges = [SmartCut.Range(a: 0.5, b: 0.9), .init(a: 1.2, b: 1.6), .init(a: 2, b: 2.4), .init(a: 2.9, b: 3.2), .init(a: 3.7, b: 4)]
            ed.applyCuts(PendingCuts(ranges: [id: ranges], count: 5, seconds: 1.8, pauses: true, fillers: nil))
            #expect(ed.project.clips.count == 5)
            if round % 3 == 0 { try await screen.waitFor("the cut video") { $0.r > 20 } }
            ed.undo()
            #expect(ed.project.clips.count == 1)
        }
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
