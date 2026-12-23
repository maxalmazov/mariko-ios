import CoreImage
import Foundation
import SwiftUI
import Testing
@testable import Mariko

@Suite("Masks by touch")
struct MaskGestureTests {
    private func near(_ a: CGFloat, _ b: CGFloat, _ d: CGFloat = 0.01) -> Bool { abs(a - b) < d }

    private func clip(_ w: Double, _ h: Double) -> Clip {
        Clip(file: "a.mov", name: "A", duration: 4, srcStart: 0, srcDuration: 4, dispW: w, dispH: h, hasAudio: false)
    }

    // MARK: Where the picture is

    @Test func aWideVideoInATallFrameIsLetterboxed() {
        let p = PicturePlacement(of: clip(1920, 1080), canvas: CGSize(width: 180, height: 320))
        #expect(near(p.size.width, 180) && near(p.size.height, 101.25))
        #expect(p.center == CGPoint(x: 90, y: 160))
        // A finger moving 10 points down passes more of the short side than 10 points right of the long one.
        let f = p.fraction(of: CGSize(width: 18, height: 10.125))
        #expect(near(f.width, 0.1) && near(f.height, 0.1))
    }

    @Test func theCropChangesThePicture() {
        var c = clip(1920, 1080)
        c.cropL = 0.25
        c.cropR = 0.75
        c.cropT = 0
        c.cropB = 1
        // 960×1080 fitted into 180×320.
        let p = PicturePlacement(of: c, canvas: CGSize(width: 180, height: 320))
        #expect(near(p.size.width, 180) && near(p.size.height, 202.5))
    }

    @Test func aFilledPhotoIsLargerThanTheFrame() {
        var c = PhotoImporter.makeClip(file: "p.jpg", name: "P", size: CGSize(width: 400, height: 300))
        c.photoFill = true
        let filled = PicturePlacement(of: c, canvas: CGSize(width: 180, height: 320))
        #expect(near(filled.size.height, 320) && near(filled.size.width, 426.667))
        c.photoFill = false
        #expect(near(PicturePlacement(of: c, canvas: CGSize(width: 180, height: 320)).size.width, 180))
    }

    @Test func aFaceFollowingPartFillsTheTallFrame() {
        var c = clip(1920, 1080)
        c.reframe = [ReframeKey(t: 0, cx: 0.5)]
        c.reframeOn = true
        let p = PicturePlacement(of: c, canvas: CGSize(width: 180, height: 320))
        #expect(near(p.size.width, 180, 0.5) && near(p.size.height, 320, 0.5))
    }

    @Test func aTurnedWindowTurnsTheFingerMovement() {
        var o = OverlayItem(file: "w.mov", name: "W", duration: 3, srcDuration: 3, dispW: 200, dispH: 100, hasAudio: false)
        o.cx = 0.3
        o.cy = 0.6
        o.scale = 0.5
        o.rot = 90
        let p = PicturePlacement(of: o, at: 1, canvas: CGSize(width: 200, height: 400))
        #expect(near(p.size.width, 100) && near(p.size.height, 50))
        #expect(near(p.center.x, 60) && near(p.center.y, 240))
        // Down on the screen is along the width of a window turned by 90 degrees clockwise.
        let f = p.fraction(of: CGSize(width: 0, height: 10))
        #expect(near(f.width, 0.1) && near(f.height, 0))
    }

    // MARK: What the fingers change

    @Test func movingStaysInsideThePicture() {
        let m = VideoMask()
        #expect(abs(m.moved(by: CGSize(width: 0.2, height: -0.1)).cx - 0.7) < 1e-9)
        #expect(abs(m.moved(by: CGSize(width: 0.2, height: -0.1)).cy - 0.4) < 1e-9)
        #expect(m.moved(by: CGSize(width: 9, height: -9)).cx == 1)
        #expect(m.moved(by: CGSize(width: 9, height: -9)).cy == 0)
    }

    @Test func pinchingKeepsTheProportionsWithinTheLimits() {
        var m = VideoMask()
        m.w = 0.6
        m.h = 0.3
        let bigger = m.scaled(by: 2)
        #expect(abs(bigger.w - 1.2) < 1e-9 && abs(bigger.h - 0.6) < 1e-9)
        let huge = m.scaled(by: 100)
        #expect(abs(huge.w - 1.5) < 1e-9 && abs(huge.h - 0.75) < 1e-9)
        let tiny = m.scaled(by: 0.001)
        #expect(abs(tiny.h - 0.05) < 1e-9 && abs(tiny.w - 0.1) < 1e-9)
        m.kind = 3
        #expect(m.scaled(by: 2).w == m.w)
        #expect(m.scaled(by: 2).feather > m.feather)
    }

    @Test func turningSnapsToStraightAngles() {
        let m = VideoMask()
        #expect(m.turned(by: 2).rot == 0)
        #expect(m.turned(by: 88).rot == 90)
        #expect(m.turned(by: 45.4).rot == 45)
        #expect(m.turned(by: 270).rot == -90)
    }

    @Test func pullingASideFollowsTheTurnedMask() {
        var m = VideoMask()
        m.w = 0.4
        m.h = 0.4
        m.rot = 90
        let p = PicturePlacement(of: clip(100, 100), canvas: CGSize(width: 200, height: 200))
        // The width of a mask turned by 90 degrees runs down the screen: 20 of 200 points on each side.
        let wider = m.stretched(vertical: false, by: CGSize(width: 0, height: 20), on: p)
        #expect(abs(wider.w - 0.6) < 1e-9 && wider.h == 0.4)
    }

    // MARK: The outline is where the mask is drawn

    @Test(arguments: [1, 2], [0.0, 30.0, -75.0])
    func theOutlineMatchesTheRenderedMask(kind: Int, rot: Double) throws {
        var m = VideoMask()
        m.kind = kind
        m.cx = 0.4
        m.cy = 0.55
        m.w = 0.4
        m.h = 0.3
        m.rot = rot
        m.feather = 0
        let extent = CGRect(x: 0, y: 0, width: 320, height: 180)
        let picture = PicturePlacement(of: clip(320, 180), canvas: extent.size)
        #expect(near(picture.size.width, extent.width) && near(picture.size.height, extent.height))
        let image = m.image(for: extent)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        func brightness(_ p: CGPoint) -> Int {
            var px = [UInt8](repeating: 0, count: 4)
            // Core Image counts rows from the bottom.
            let r = CGRect(x: p.x.rounded(.down), y: (extent.height - p.y).rounded(.down), width: 1, height: 1)
            context.render(image, toBitmap: &px, rowBytes: 4, bounds: r, format: .RGBA8, colorSpace: nil)
            return Int(px[0])
        }
        let t = m.transform(on: picture)
        let hw = CGFloat(m.w) * extent.width / 2, hh = CGFloat(m.h) * extent.height / 2
        for (x, y) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] {
            let inside = CGPoint(x: hw * x * 0.85, y: hh * y * 0.85).applying(t)
            let outside = CGPoint(x: hw * x * 1.15, y: hh * y * 1.15).applying(t)
            #expect(brightness(inside) > 200)
            #expect(brightness(outside) < 60)
        }
    }

    // MARK: Undo

    @MainActor
    @Test func oneGestureIsOneStepAndNoChangeIsNone() {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mov", duration: 4)
        var m = VideoMask()
        m.kind = 2
        ed.setMask(m, of: .clip)
        ed.undo()
        #expect(!ed.canUndo)
        ed.redo()
        ed.setMask(m.moved(by: CGSize(width: 0.1, height: 0)).scaled(by: 1.2).turned(by: 30), of: .clip)
        ed.undo()
        #expect(ed.project.clips[0].mask == m)
        ed.setMask(m, of: .clip)
        #expect(ed.canRedo)
    }
}
