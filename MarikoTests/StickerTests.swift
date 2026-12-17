import Foundation
import Testing
@testable import Mariko

@Suite("Stickers")
struct StickerTests {
    private func makeSticker() -> Sticker {
        Sticker(key: "v:heart", start: 2, end: 6)
    }

    @Test func withoutKeysTheFieldsAreShown() {
        var sticker = makeSticker()
        sticker.cx = 0.3
        let state = sticker.eval(1)
        #expect(state.cx == 0.3)
        #expect(state.scale == sticker.scale)
    }

    @Test func keysInterpolateSmoothly() {
        var sticker = makeSticker()
        sticker.keys = [.init(t: 0, cx: 0, cy: 0, scale: 0.2, rot: 0, alpha: 1),
                        .init(t: 2, cx: 1, cy: 1, scale: 0.4, rot: 90, alpha: 0)]
        #expect(sticker.eval(-1).cx == 0)
        #expect(sticker.eval(5).cx == 1)
        let middle = sticker.eval(1)
        #expect(abs(middle.cx - 0.5) < 1e-9)
        #expect(abs(middle.rot - 45) < 1e-9)
        // Smoothstep: slow at the ends.
        #expect(sticker.eval(0.2).cx < 0.1)
    }

    @Test func setKeyAddsSortsAndUpdatesNearbyKeys() {
        var sticker = makeSticker()
        sticker.cx = 0.1
        sticker.setKey(2)
        sticker.cx = 0.9
        sticker.setKey(1)
        #expect(sticker.keys.map(\.t) == [1, 2])
        sticker.cx = 0.5
        sticker.setKey(1.05)
        #expect(sticker.keys.count == 2)
        #expect(sticker.keys[0].cx == 0.5)
        #expect(sticker.keys[0].t == 1)
    }

    @Test func setKeyIsClampedToTheStickerLength() {
        var sticker = makeSticker()
        sticker.setKey(100)
        #expect(sticker.keys.first?.t == 4)
    }

    @Test func removingKeys() {
        var sticker = makeSticker()
        sticker.setKey(1)
        #expect(sticker.hasKey(near: 1.05))
        sticker.removeKey(near: 0.95)
        #expect(sticker.keys.isEmpty)
    }

    @Test func applyEvalCopiesTheShownState() {
        var sticker = makeSticker()
        sticker.keys = [.init(t: 0, cx: 0, cy: 0, scale: 0.2, rot: 0, alpha: 1),
                        .init(t: 2, cx: 1, cy: 0, scale: 0.2, rot: 0, alpha: 1)]
        sticker.applyEval(2)
        #expect(sticker.cx == 1)
    }

    @Test func stickerRoundTripsThroughJSON() throws {
        var sticker = makeSticker()
        sticker.setKey(1)
        let data = try JSONEncoder().encode(sticker)
        #expect(try JSONDecoder().decode(Sticker.self, from: data) == sticker)
    }

    @Test func animationsAreNeutralWhenOff() {
        let a = StickerStore.anim(0, 1.3)
        #expect(a.dx == 0 && a.dy == 0 && a.scale == 1 && a.rot == 0)
        #expect(StickerStore.anim(4, 1.5).rot == 180)
    }

    @Test func defaultAnimationIsStable() {
        #expect(StickerStore.defaultAnim("a:fire") == 0)
        #expect(StickerStore.defaultAnim("t:WOW|1") == 3)
        let key = "e:🎉"
        #expect(StickerStore.defaultAnim(key) == StickerStore.defaultAnim(key))
        #expect([1, 2, 3, 5].contains(StickerStore.defaultAnim(key)))
    }

    @Test func sizesGoInSteps() {
        #expect(StickerStore.bucket(10) == 64)
        #expect(StickerStore.bucket(100) == 128)
        #expect(StickerStore.bucket(5000) == 512)
    }

    @Test func packsAreLoadedFromTheBundle() {
        #expect(!StickerStore.packNames.isEmpty)
        #expect(StickerStore.packNames.count == StickerStore.data.packs.count)
        #expect(StickerStore.pack(0) == StickerArt.animated.map { "a:" + $0 })
        #expect(StickerStore.animNames.count == 8)
        #expect(StickerStore.data.animatedTitles.count == StickerArt.animated.count)
    }

    @Test(arguments: ["v:heart", "v:star", "e:😀", "t:WOW|2", "a:fire", "a:confetti"])
    func stickerImagesAreDrawn(key: String) {
        let image = StickerStore.image(key, px: 128, t: 0.4)
        #expect(image != nil)
        #expect((image?.width ?? 0) > 0)
    }

    @Test func everyDrawingAndAnimationRenders() {
        for name in StickerArt.drawings { #expect(StickerArt.vector(name, px: 96) != nil, "\(name)") }
        for name in StickerArt.animated { #expect(StickerArt.animatedFrame(name, px: 96, t: 0.7) != nil, "\(name)") }
    }
}
