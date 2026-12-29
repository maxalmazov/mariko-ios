import Foundation
import Testing
@testable import Mariko

@Suite("Actions of every object")
struct ObjectActionTests {
    /// Section 6 of docs/design.md: which actions every object has. Where they stand follows the Android version, which fills
    /// whole rows of tiles.
    private static let spec: [(ObjectKind, Set<ObjectAction>)] = [
        (.video, [.split, .speed, .volume, .frame, .filters, .duplicate, .delete, .zoom, .adjust, .mask, .stabilize, .followFace, .backdrop,
                  .pauses, .fillers, .transcript, .soundCheck, .left, .right, .freeze, .transition]),
        (.photo, [.split, .photo, .frame, .filters, .duplicate, .delete, .adjust, .mask, .backdrop, .left, .right, .transition]),
        (.music, [.split, .start, .duplicate, .volume, .delete, .processing, .fades, .points, .duck, .playback, .trackSubtitles]),
        (.voice, [.split, .start, .duplicate, .volume, .delete, .processing, .fades, .points, .playback, .trackSubtitles]),
        (.window, [.split, .start, .duplicate, .look, .delete, .filters, .adjust, .mask, .chroma, .frame, .speed, .trim, .motion, .volume]),
        (.sticker, [.start, .duplicate, .look, .delete, .end, .motion]),
        (.title, [.start, .duplicate, .text, .delete, .look, .appear, .end, .motion]),
        (.subtitle, [.add, .split, .merge, .delete, .list, .allText, .transcript, .shift, .load, .save, .recognize, .clear]),
        // Not in the spec: a picture over the video, without what only a video has.
        (.windowPhoto, [.split, .start, .duplicate, .look, .delete, .filters, .adjust, .mask, .chroma, .frame, .motion]),
    ]

    @Test func everyActionIsReachableOnce() {
        #expect(Set(Self.spec.map(\.0)) == Set(ObjectKind.allCases))
        for (kind, actions) in Self.spec {
            #expect(Set(kind.actions) == actions, "\(kind)")
            #expect(kind.actions.count == actions.count, "\(kind): an action is shown twice")
        }
        #expect(Set(ObjectKind.allCases.flatMap(\.actions)) == Set(ObjectAction.allCases), "An action of no object")
    }

    @Test func theBarIsTheSameAsOnAndroid() {
        #expect(ObjectKind.video.bar == [.split, .speed, .volume, .frame, .filters, .duplicate, .delete])
        #expect(ObjectKind.photo.bar == [.split, .photo, .frame, .filters, .adjust, .duplicate, .delete])
        #expect(ObjectKind.music.bar == [.split, .start, .duplicate, .volume, .processing, .points, .delete] && ObjectKind.voice.bar == ObjectKind.music.bar)
        #expect(ObjectKind.window.bar == [.split, .start, .duplicate, .look, .frame, .motion, .delete] && ObjectKind.windowPhoto.bar == ObjectKind.window.bar)
        #expect(ObjectKind.sticker.bar == [.duplicate, .look, .delete] && ObjectKind.title.bar == [.text, .duplicate, .delete])
        #expect(ObjectKind.subtitle.bar == [.add, .split, .merge, .list, .allText, .transcript, .delete])
    }

    /// Section 7: one word for one thing.
    @Test func namesFollowTheSpec() {
        let names: [(ObjectAction, String)] = [
            (.adjust, "Коррекция"), (.followFace, "Следить за лицом"), (.left, "Левее"), (.right, "Правее"), (.split, "Разрезать"), (.merge, "Склеить"),
            (.transcript, "Монтаж по тексту"), (.fillers, "Слова-паразиты"), (.duck, "Тише под речью"), (.zoom, "Приближение"), (.shift, "Сдвиг подсветки"),
            (.points, "Точки громкости"), (.fades, "Появление и затухание"), (.playback, "Повтор и звук"), (.recognize, "Распознать заново"),
        ]
        for (action, name) in names { #expect(action.name == name) }
        for action in ObjectAction.allCases {
            #expect(action.name.range(of: "[А-Яа-я]", options: .regularExpression) != nil && !action.name.contains("Ещё"), "\(action)")
        }
        for group in ObjectKind.Group.allCases { #expect(group.title.range(of: "[А-Яа-я]", options: .regularExpression) != nil) }
        #expect(localized("Snap to edges") == "Прилипание к краям" && localized("Fine-tune") == "Точная настройка")
        #expect(localized("Sound waves") == "Волна звука" && localized("Beats") == "Доли музыки")
    }

    @Test func theGuideNamesEveryAction() {
        let text = AppInfo.guide.map(\.body).joined(separator: "\n")
        for action in ObjectAction.allCases { #expect(text.contains(action.name), "\(action.name)") }
        for old in ["Авто-кадр", "Расшифровка", "Разбить", "Слить", "Влево", "Вправо", "Тише под речь»", "Ключи громкости", "Допуск"] {
            #expect(!text.contains(old), "\(old)")
        }
    }
}
