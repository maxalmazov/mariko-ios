import Foundation

/// The parts of a project that editing changes: what one Undo or Redo step restores.
/// Media is referenced by file name only; no media data is kept in the history.
struct EditableContent: Equatable {
    var clips: [Clip]
    var audios: [AudioTrack]
    var overlays: [OverlayItem]
    var stickers: [Sticker]
    var titles: [TextTitle]
    var origVolPct: Double
    var videoFx: Int
    var videoEq: EQ
    var videoNoiseReduction: Double
    var preservePitch: Bool
    var aspectIdx: Int
    var backdrop: Backdrop

    init(of project: Project) {
        clips = project.clips
        audios = project.audios
        overlays = project.overlays
        stickers = project.stickers
        titles = project.titles
        origVolPct = project.origVolPct
        videoFx = project.videoFx
        videoEq = project.videoEq
        videoNoiseReduction = project.videoNoiseReduction
        preservePitch = project.preservePitch
        aspectIdx = project.aspectIdx
        backdrop = project.backdrop
    }

    func apply(to project: inout Project) {
        project.clips = clips
        project.audios = audios
        project.overlays = overlays
        project.stickers = stickers
        project.titles = titles
        project.origVolPct = origVolPct
        project.videoFx = videoFx
        project.videoEq = videoEq
        project.videoNoiseReduction = videoNoiseReduction
        project.preservePitch = preservePitch
        project.aspectIdx = aspectIdx
        project.backdrop = backdrop
    }

    /// Media files this state refers to (they must survive media cleanup while the step is in the history).
    var mediaFiles: Set<String> { Set(clips.map(\.file) + audios.map(\.file) + overlays.map(\.file)) }
}

/// What one Undo or Redo step restores: the edited content of the project and the subtitle style. The
/// style is kept with the app settings, not in the project file, so it is a separate part of the state.
struct HistoryState: Equatable {
    var content: EditableContent
    var style: StyleSettings

    /// Media files this state refers to (they must survive media cleanup while the step is in the history).
    var mediaFiles: Set<String> { content.mediaFiles }
}

/// Linear undo/redo history of states.
///
/// `record` is called before every edit with the state as it was. `undo` and `redo` exchange the
/// current state with the neighbouring one, so a redo restores exactly the state that was undone.
/// A new edit after an undo drops the redo branch, as in any editor.
struct EditHistory<State> {
    private(set) var undoStates: [State] = []
    private(set) var redoStates: [State] = []
    let limit: Int

    init(limit: Int = 40) {
        self.limit = max(1, limit)
    }

    var canUndo: Bool { !undoStates.isEmpty }
    var canRedo: Bool { !redoStates.isEmpty }
    /// Every state kept, in both directions.
    var allStates: [State] { undoStates + redoStates }

    /// Remembers `current` before a new edit and forgets what could be redone.
    mutating func record(_ current: State) {
        undoStates.append(current)
        if undoStates.count > limit { undoStates.removeFirst(undoStates.count - limit) }
        redoStates.removeAll()
    }

    /// The state before the last edit; `current` becomes redoable.
    mutating func undo(from current: State) -> State? {
        guard let previous = undoStates.popLast() else { return nil }
        redoStates.append(current)
        return previous
    }

    /// The state that the last undo left; `current` becomes undoable again.
    mutating func redo(from current: State) -> State? {
        guard let next = redoStates.popLast() else { return nil }
        undoStates.append(current)
        if undoStates.count > limit { undoStates.removeFirst(undoStates.count - limit) }
        return next
    }

    mutating func clear() {
        undoStates.removeAll()
        redoStates.removeAll()
    }
}
