import SwiftUI

/// Everything that can be done with a selected object. Name and icon of an action are the same wherever it is shown.
enum ObjectAction: String, CaseIterable, Sendable {
    case split, speed, volume, frame, filters, duplicate, delete, photo
    case adjust, mask, stabilize, followFace, zoom, backdrop
    case pauses, fillers, transcript, soundCheck
    case left, right, freeze, transition
    case start, end, look, text, appear, motion, chroma, trim
    case processing, fades, points, duck, playback, trackSubtitles
    case add, merge, list, allText, shift, load, save, recognize, clear

    var name: String {
        switch self {
        case .split: return localized("Split")
        case .speed: return localized("Speed")
        case .volume: return localized("Volume")
        case .frame: return localized("Frame")
        case .filters: return localized("Filters")
        case .duplicate: return localized("Duplicate")
        case .delete: return localized("Delete")
        case .photo: return localized("Photo")
        case .adjust: return localized("Adjust")
        case .mask: return localized("Mask")
        case .stabilize: return localized("Stabilization")
        case .followFace: return localized("Follow the face")
        case .zoom: return localized("Zoom the picture")
        case .backdrop: return localized("Background")
        case .pauses: return localized("Cut pauses")
        case .fillers: return localized("Filler words")
        case .transcript: return localized("Edit by text")
        case .soundCheck: return localized("Check the sound")
        case .left: return localized("Move left")
        case .right: return localized("Move right")
        case .freeze: return localized("Freeze frame")
        case .transition: return localized("Transition")
        case .start: return localized("Start here")
        case .end: return localized("End here")
        case .look: return localized("Look")
        case .text: return localized("Text")
        case .appear: return localized("Appearance")
        case .motion: return localized("Motion")
        case .chroma: return localized("Chroma key")
        case .trim: return localized("Trim")
        case .processing: return localized("Processing")
        case .fades: return localized("Fade in and out")
        case .points: return localized("Volume points")
        case .duck: return localized("Quieter under speech")
        case .playback: return localized("Repeat and sound")
        case .trackSubtitles: return localized("Track subtitles")
        case .add: return localized("Add")
        case .merge: return localized("Join next")
        case .list: return localized("All subtitles")
        case .allText: return localized("All text")
        case .shift: return localized("Highlight shift")
        case .load: return localized("Load .srt")
        case .save: return localized("Save .srt")
        case .recognize: return localized("Recognize again")
        case .clear: return localized("Delete all")
        }
    }

    var icon: String {
        switch self {
        case .split, .pauses, .trim: return "ic_cut"
        case .speed: return "ic_speed"
        case .volume, .points: return "ic_volume"
        case .frame: return "ic_crop"
        case .filters, .chroma: return "ic_filter"
        case .duplicate, .backdrop: return "ic_overlay"
        case .delete, .clear: return "ic_delete"
        case .photo: return "ic_photo"
        case .adjust, .look: return "ic_style"
        case .mask: return "ic_mask"
        case .stabilize: return "ic_steady"
        case .followFace: return "ic_face"
        case .zoom, .add: return "ic_add"
        case .fillers, .trackSubtitles, .merge, .allText: return "ic_text"
        case .transcript, .list: return "ic_list"
        case .soundCheck: return "ic_check"
        case .left, .start: return "ic_back"
        case .right, .end, .shift: return "ic_forward"
        case .freeze: return "ic_pause"
        case .transition: return "ic_video"
        case .text: return "ic_title"
        case .appear, .fades: return "ic_up"
        case .motion: return "ic_sticker"
        case .processing: return "ic_settings"
        case .duck, .recognize: return "ic_mic"
        case .playback: return "ic_redo"
        case .load: return "ic_download"
        case .save: return "ic_save"
        }
    }

    var isDanger: Bool { self == .delete || self == .clear }

    /// The tile of this action.
    /// - Parameters:
    ///   - value: Shown after the name: the speed, the volume.
    ///   - isOn: The object is already changed by it; the tile is marked.
    func tile(value: String? = nil, isOn: Bool = false, isEnabled: Bool = true, perform: @escaping () -> Void) -> ContextAction {
        ContextAction(id: rawValue, icon: icon, label: value.map { name + " " + $0 } ?? name, danger: isDanger, enabled: isEnabled, isOn: isOn,
                      perform: perform)
    }
}

/// What can be selected: every kind has its own actions.
enum ObjectKind: CaseIterable, Sendable {
    case video, photo, music, voice, window, windowPhoto, sticker, title, subtitle

    /// Titles of the groups behind the three dots.
    enum Group: CaseIterable, Sendable {
        case picture, speech, order, sound, videoAndSpeech, time, look, text, file

        var title: String {
            switch self {
            case .picture: return localized("Picture")
            case .speech: return localized("Speech")
            case .order: return localized("Order")
            case .sound: return localized("Sound")
            case .videoAndSpeech: return localized("Video and speech")
            case .time: return localized("Timing")
            case .look: return localized("Look")
            case .text: return localized("Text")
            case .file: return localized("File")
            }
        }
    }

    /// The tiles of the panel. With the three dots after them they make one full row of four or two; the same on Android.
    var bar: [ObjectAction] {
        switch self {
        case .video: return [.split, .speed, .volume, .frame, .filters, .duplicate, .delete]
        case .photo: return [.split, .photo, .frame, .filters, .adjust, .duplicate, .delete]
        case .music, .voice: return [.split, .start, .duplicate, .volume, .processing, .points, .delete]
        case .window, .windowPhoto: return [.split, .start, .duplicate, .look, .chroma, .motion, .delete]
        case .sticker: return [.duplicate, .look, .delete]
        case .title: return [.text, .duplicate, .delete]
        case .subtitle: return [.add, .split, .merge, .list, .allText, .transcript, .delete]
        }
    }

    /// What is behind the three dots.
    var more: [(group: Group, actions: [ObjectAction])] {
        switch self {
        case .video: return [(.picture, [.zoom, .adjust, .mask, .stabilize, .followFace, .backdrop]),
                             (.speech, [.pauses, .fillers, .transcript, .soundCheck]),
                             (.order, [.left, .right, .freeze, .transition])]
        case .photo: return [(.picture, [.mask, .backdrop]), (.order, [.left, .right, .transition])]
        case .music: return [(.sound, [.fades, .duck]), (.videoAndSpeech, [.playback, .trackSubtitles])]
        case .voice: return [(.sound, [.fades]), (.videoAndSpeech, [.playback, .trackSubtitles])]
        case .window: return [(.picture, [.filters, .adjust, .mask, .frame]), (.time, [.speed, .trim]), (.sound, [.volume])]
        // A picture has no speed, no ends in a file and no sound.
        case .windowPhoto: return [(.picture, [.filters, .adjust, .mask, .frame])]
        case .sticker: return [(.time, [.start, .end, .motion])]
        // Titles do not move by keys on iOS.
        case .title: return [(.look, [.look, .appear]), (.time, [.start, .end])]
        case .subtitle: return [(.text, [.shift]), (.file, [.load, .save]), (.speech, [.recognize, .clear])]
        }
    }

    /// Every action of the object, wherever it is shown.
    var actions: [ObjectAction] { bar + more.flatMap(\.actions) }
}

/// The tiles of the selected object with the three dots, and the window behind them.
struct ObjectActions: View {
    let kind: ObjectKind
    let tile: (ObjectAction) -> ContextAction
    @State private var isMoreOpen = false

    var body: some View {
        ActionGrid(actions: kind.bar.map(tile) + [
            ContextAction(id: "more", icon: "ic_more", label: localized("Other actions"), showsLabel: false) { isMoreOpen = true },
        ])
        .sheet(isPresented: $isMoreOpen) {
            MoreActionsSheet(groups: kind.more.map { g in (title: g.group.title, actions: g.actions.map(tile)) })
        }
    }
}

/// The less used actions, in titled groups. An action runs after the sheet is gone, because many of them
/// open a sheet of their own.
struct MoreActionsSheet: View {
    let groups: [(title: String, actions: [ContextAction])]
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                WindowTitle(title: localized("Other actions"), onClose: { dismiss() })
                ForEach(groups.indices, id: \.self) { g in
                    ToolGroup(title: groups[g].title, actions: groups[g].actions.map(closing))
                }
            }
            .padding(Metrics.padding)
        }
        .background(Theme.surface.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.surface)
        .presentationDragIndicator(.visible)
        .runsWhenClosed(chosen)
    }

    private func closing(_ a: ContextAction) -> ContextAction {
        ContextAction(id: a.id, icon: a.icon, label: a.label, danger: a.danger, enabled: a.enabled, isOn: a.isOn) {
            chosen = a.perform
            dismiss()
        }
    }
}
