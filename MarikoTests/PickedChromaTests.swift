import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import Mariko

private func close(_ a: Double, _ b: Double, _ e: Double = 1e-6) -> Bool { abs(a - b) < e }

@Suite("Chroma key with a picked color")
struct PickedChromaTests {
    private func key(_ color: UInt32 = ChromaKey.green, _ change: (inout ChromaKey) -> Void = { _ in }) -> ChromaKey {
        var k = ChromaKey()
        k.on = true
        k.pick(color)
        change(&k)
        return k
    }

    /// The checks of KeyingTest.java.
    @Test func itFollowsAndroid() {
        let k = key()
        #expect(k.tolerance == 0.4 && k.softness == 0.1 && k.spill == 0.8)
        #expect(k.keyed(r: 0, g: 177.0 / 255, b: 64.0 / 255).a == 0)
        #expect(k.keyed(r: 0.1, g: 0.8, b: 0.2).a == 0)
        #expect(k.keyed(r: 0.85, g: 0.65, b: 0.55).a == 1)
        #expect(k.keyed(r: 0.5, g: 0.5, b: 0.5).a > 0.99)
        #expect(key { $0.tolerance = 0 }.keyed(r: 0.1, g: 0.8, b: 0.2).a > 0)
    }

    @Test func anyColorCanBeRemoved() {
        let pink = key(0xD04080)
        #expect(pink.keyed(r: 208.0 / 255, g: 64.0 / 255, b: 128.0 / 255).a == 0)
        #expect(pink.keyed(r: 0.1, g: 0.8, b: 0.2).a == 1)
        // Darker and lighter shades of a screen go too: brightness is not compared.
        #expect(key().keyed(r: 0.05, g: 0.5, b: 0.15).a < 0.1)
    }

    @Test func edgesLoseTheTintOfTheBackground() {
        // Hair with green light on it: kept, less green, as bright as before.
        let r = 0.45, g = 0.62, b = 0.40
        let with = key().keyed(r: r, g: g, b: b), without = key { $0.spill = 0 }.keyed(r: r, g: g, b: b)
        #expect(without.a > 0.5 && with.a == without.a)
        #expect(without.g == g && with.g < g - 0.01)
        #expect((with.g - with.r) < (g - r) * 0.9)
        func luma(_ c: (r: Double, g: Double, b: Double, a: Double)) -> Double { 0.299 * c.r + 0.587 * c.g + 0.114 * c.b }
        #expect(close(luma(with), luma(without)))
        // Colors far from the background are not touched.
        let skin = key().keyed(r: 0.85, g: 0.65, b: 0.55)
        #expect(skin.r == 0.85 && skin.g == 0.65 && skin.b == 0.55)
    }

    @Test func oldProjectsWithAHueLookTheSame() throws {
        let old = try JSONDecoder().decode(ChromaKey.self, from: Data(#"{"on": true, "hue": 110, "tolerance": 0.3, "softness": 0.2}"#.utf8))
        #expect(old.color == nil && old.on)
        // The table of version 1.0.23, computed the way it was then.
        let n = ChromaKey.cubeSize
        let cube = old.cube().withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var i = 0, different = 0
        for bi in 0..<n { for gi in 0..<n { for ri in 0..<n {
            let r = Double(ri) / Double(n - 1), g = Double(gi) / Double(n - 1), b = Double(bi) / Double(n - 1)
            let a = old.alpha(r: r, g: g, b: b)
            if cube[i] != Float(r * a) || cube[i + 1] != Float(g * a) || cube[i + 2] != Float(b * a) || cube[i + 3] != Float(a) { different += 1 }
            i += 4
        } } }
        #expect(different == 0)
    }

    @Test func aPickedColorIsSavedAndKeepsTheSettings() throws {
        var k = key()
        k.tolerance = 0.6
        k.pick(0xFF123456)
        #expect(k.color == 0x123456 && k.tolerance == 0.6)
        #expect(try JSONDecoder().decode(ChromaKey.self, from: JSONEncoder().encode(k)) == k)
        // An old key gets the new settings: its tolerance was measured in another way.
        var old = ChromaKey()
        old.tolerance = 0.05
        old.pick(ChromaKey.blue)
        #expect(old.tolerance == 0.4)
    }

    @Test func theAppliedKeyClearsTheBackground() {
        let green = CIImage(color: CIColor(red: 0, green: 177.0 / 255, blue: 64.0 / 255, alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 40, height: 40))
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext().render(key().apply(to: green), toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 20, y: 20, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        #expect(pixel[3] < 10)
    }

    @Test func theColorUnderTheFingerIsRead() throws {
        let ctx = try #require(CGContext(data: nil, width: 100, height: 50, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func fill(_ r: CGRect, _ red: Double, _ green: Double, _ blue: Double) {
            ctx.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
            ctx.fill(r)
        }
        fill(CGRect(x: 0, y: 0, width: 100, height: 50), 1, 0, 0)
        // The upper right quarter (Core Graphics counts from the bottom).
        fill(CGRect(x: 50, y: 25, width: 50, height: 25), 0, 1, 0)
        let image = try #require(ctx.makeImage())
        let pixels = try #require(PixelColors(image))
        #expect(pixels.color(at: CGPoint(x: 0.8, y: 0.2)) == 0x00FF00)
        #expect(pixels.color(at: CGPoint(x: 0.8, y: 0.8)) == 0xFF0000)
        #expect(pixels.color(at: CGPoint(x: 0, y: 1)) == 0xFF0000)
    }

    @Test func aTouchFindsItsPlaceInATurnedWindow() throws {
        var o = OverlayItem(file: "w.mov", name: "W", duration: 2, srcDuration: 2, dispW: 100, dispH: 100, hasAudio: false)
        o.cx = 0.5
        o.cy = 0.5
        o.scale = 0.5
        o.rot = 90
        let picture = PicturePlacement(of: o, at: 0, canvas: CGSize(width: 200, height: 200))
        // Turned by 90 degrees clockwise: the top of the window looks to the right.
        let p = try #require(picture.place(of: CGPoint(x: 140, y: 100)))
        #expect(close(p.x, 0.5) && close(p.y, 0.1))
        #expect(picture.place(of: CGPoint(x: 160, y: 100)) == nil)
    }

    @MainActor
    @Test func pickingAColorIsOneStep() {
        let ed = Editor()
        ed.project = TestMedia.project(file: "a.mov", duration: 4)
        ed.project.overlays = [OverlayItem(file: "w.mov", name: "W", duration: 2, srcDuration: 2, dispW: 100, dispH: 100, hasAudio: false)]
        ed.updateOverlay(0) { $0.chroma.pick(0x00AA44) }
        ed.updateOverlay(0) { $0.chroma.pick(0x00AA44) }
        ed.undo()
        #expect(ed.project.overlays[0].chroma == ChromaKey() && !ed.canUndo)
    }
}
