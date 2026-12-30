import AVFoundation
import Combine
import PhotosUI
import SwiftUI
import UIKit
import os

enum Panel: Hashable {
    case video, captions, style, sound, layers, filters
}

/// The playhead time. Only the views that must follow it live (timeline, time label, preview layers)
/// observe it, so playback does not redraw the whole editor 30 times a second.
@MainActor
final class Clock: ObservableObject {
    @Published var t: Double = 0
}

/// An exported video file waiting in the temporary folder until the user is done with it.
struct ExportedVideo: Identifiable {
    var id: URL { url }
    let url: URL
    let savedToPhotos: Bool
}

struct WorkProgress: Equatable {
    /// What happens to the operation when the app goes to the background.
    enum BackgroundPolicy: Equatable {
        /// GPU / video encoder work that iOS stops in the background: cancel it cleanly.
        case cancel
        /// Like `cancel`, but the finished part is kept and offered again on return (a long export).
        case keepProgress
        /// CPU or network work: keep going within the background time iOS allows.
        case finishIfPossible
    }

    var title: String
    var message: String = ""
    var fraction: Double? = nil
    /// Long video work (export, conversion): the screen stays on and the card asks not to leave the app.
    var keepsScreenOn = false
    var background: BackgroundPolicy = .finishIfPossible

    init(title: String, message: String = "", fraction: Double? = nil, keepsScreenOn: Bool = false,
         background: BackgroundPolicy? = nil) {
        self.title = title
        self.message = message
        self.fraction = fraction
        self.keepsScreenOn = keepsScreenOn
        // Work that keeps the screen on is video work.
        self.background = background ?? (keepsScreenOn ? .cancel : .finishIfPossible)
    }
}

private let exportLog = Logger(subsystem: "com.mtarasyuk.mariko", category: "export")

/// Editor state: the project, playback, selection and every editing action.
@MainActor
final class Editor: ObservableObject {
    @Published var project: Project
    /// Saved shortly after the last change: a slider or a gesture changes it many times a second.
    @Published var style: StyleSettings { didSet { if style != oldValue { scheduleStyleSave() } } }
    private var styleSaveTask: Task<Void, Never>?
    @Published var prefs: AppPrefs { didSet { if prefs != oldValue { prefs.save() } } }
    let clock = Clock()
    /// Playhead time. Views that read it outside the clock are refreshed at most a few times a second.
    var pos: Double {
        get { clock.t }
        set {
            guard newValue != clock.t else { return }
            clock.t = newValue
            coalescedRefresh()
        }
    }
    private var refreshPending = false

    private func coalescedRefresh() {
        if refreshPending { return }
        refreshPending = true
        let delay: Double = playing ? 0.35 : 0.12
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            self.objectWillChange.send()
        }
    }
    @Published var playing = false
    @Published var panel: Panel? {
        didSet {
            if panel != .sound && recorder != nil { stopRecording() }
            guard panel != oldValue else { return }
            isPanelFolded = false
            // Another object was chosen on the video or the timeline: the open tool belonged to the previous one.
            if adjust != nil { closeAdjust(.keep) }
        }
    }
    /// Only the header of the panel is shown, so the video is large.
    @Published var isPanelFolded = false
    /// The text being written in its window.
    @Published var titleDraft: TitleDraft?
    /// The panel covers the timeline and the video, to look through what it has.
    @Published var isPanelExpanded = false
    /// The tool in the panel, and the tool that has taken the whole screen (it can lie over the first one).
    @Published var adjust: AdjustTool?
    @Published var focus: FocusTool?
    var adjustStart: EditStep?
    var focusStart: EditStep?
    /// The preview shows the picture without the effect of the open tool, while a finger is on the video.
    @Published var isComparing = false { didSet { if isComparing != oldValue { redrawPreview() } } }
    /// The slider or the object a finger holds.
    @Published var held: HeldControl?
    @Published var viewZoom = ViewZoom()
    @Published var pages = FocusPages()
    /// Fingers of "Arrange", for the views of the objects.
    let layerTouches = PassthroughSubject<LayerTouch, Never>()
    /// The object two fingers hold on the main screen. Its own gesture for one finger waits meanwhile.
    var pinched: LayerRef?
    var isPinchBegun = false
    var lastPinch = Date.distantPast
    /// The object chosen in "Arrange".
    @Published var arranged: LayerRef?
    /// Points per second of the timeline: kept while the timeline is not on the screen.
    @Published var timelineScale: Double = 60
    @Published var styleTab = 0
    @Published var work: WorkProgress?
    @Published var toast: String?
    @Published var sheet: ActionSheetContent? { didSet { if sheet != nil, isPanelExpanded { isPanelExpanded = false } } }
    /// A video that could not be added: shown in a window with the details.
    @Published var importFailure: ImportFailure?
    @Published var canUndo = false
    @Published var canRedo = false
    /// Changes when the composition is rebuilt (forces the stage to refresh).
    @Published var compositionVersion = 0
    @Published var checkURL: URL?
    /// The step of the introduction on screen, if any.
    @Published var tourStep: Int?
    /// The user asked for the introduction in the settings.
    @Published var tourRequested = false
    /// A long export that was interrupted and can go on from where it stopped.
    @Published var interruptedExport: ExportJob?
    /// A finished export, offered for sharing or saving to Files.
    @Published var exported: ExportedVideo? { didSet { if let exported { exportedFile = exported.url } } }
    /// Kept apart from `exported`: the sheet clears that binding before its dismiss handler runs.
    private var exportedFile: URL?
    /// Selected audio track (index in project.audios).
    @Published var selectedAudio: Int?
    /// The selected layer: a window, a title or a sticker. Nil: the page of layers shows the list of them.
    @Published var selectedLayer: LayerRef?
    /// The layer under the finger that is selected when it is lifted.
    var movedLayer: LayerRef?
    /// The page of layers shows the library of stickers, and its pack.
    @Published var isStickerLibraryOpen = false
    @Published var stickerPack = 1
    /// Filters panel: color or style tab, and "apply to all parts".
    @Published var filterTab = 0
    @Published var filterAll = false
    /// Cuts found by "cut pauses" / "remove filler words", waiting for confirmation.
    @Published var pendingCuts: PendingCuts?
    /// Result of the sound check, shown as a sheet.
    @Published var soundIssues: [SoundIssue]?
    /// Playback that previews a cut.
    var previewTask: Task<Void, Never>?
    /// Asks whether to download GigaAM before recognizing; holds the action to run afterwards.
    @Published var modelOffer: (() -> Void)?
    @Published private(set) var recorder: AVAudioRecorder?
    @Published private(set) var recordingPaused = false
    @Published private(set) var modelInstalled = ModelStore.installed

    let player = AVPlayer()
    private var history = EditHistory<HistoryState>(limit: 40)
    /// The state before a continuous style change (a slider move) started; it becomes one Undo step when
    /// the change ends.
    private var styleAdjustmentStart: HistoryState?
    private var saveRevision = 0
    /// Timeline speech marks and the key of the content they were made from.
    var speechMarksCache: (key: Int, marks: SpeechMarks)?
    private var pendingSave: Task<Void, Never>?
    private var lastSaveFailure = Date.distantPast
    /// Removes the periodic observer when the editor goes away.
    private var timeObservation: TimeObservation?
    private var systemObservers: [AnyCancellable] = []
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// Why the last long operation stopped while the app was in the background (shown on return).
    private var backgroundInterruption: String?
    private var endObserver: AnyCancellable?
    private var rebuildTask: Task<Void, Never>?
    private var autosaveTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var seekTarget: CMTime?
    private var seeking = false
    /// Changes with every seek and every new player item: only the end of the last seek counts.
    private var seekGeneration = 0
    /// The next seek must draw the frame again, even at the same time.
    private var redraws = false
    private var redrawPlace: Int64 = 0
    private var redrawTask: Task<Void, Never>?
    private var recordStart: Double = 0
    private var recordURL: URL?

    init() {
        style = StyleSettings.load()
        prefs = AppPrefs.load()
        if let id = ProjectStore.currentID, let p = ProjectStore.load(id) {
            project = p
        } else {
            let p = AppPrefs.load()
            project = Project(name: ProjectStore.defaultName(), aspectIdx: p.aspectIdx, quality: p.quality, fps: p.fps)
        }
        pos = project.position
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // Playback still works with the default session; only the silent switch behaves differently.
            print("Mariko: audio session setup failed: \(error)")
        }
        player.actionAtItemEnd = .pause
        let token = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.playing, !self.seeking else { return }
                self.pos = min(self.timelineEnd, max(0, t.seconds))
            }
        }
        timeObservation = TimeObservation(player: player, token: token)
        // Only the editor's own item: the "Check" player ending must not stop the editor.
        endObserver = NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
                    self.playing = false
                    item.forwardPlaybackEndTime = .invalid
                    if self.recorder != nil { self.stopRecording() }
                }
            }
        observeSystemEvents()
        rebuild()
    }

    // MARK: - Timeline geometry

    var total: Double { project.total }
    /// See `Project.timelineEnd`: the playhead can go there.
    var timelineEnd: Double { project.timelineEnd }

    func offset(of index: Int) -> Double {
        project.clips.prefix(index).reduce(0) { $0 + $1.duration }
    }

    /// Clip index at global time t (the last clip for the very end).
    func clipIndex(at t: Double) -> Int? {
        if project.clips.isEmpty { return nil }
        var off = 0.0
        for (i, c) in project.clips.enumerated() {
            if t < off + c.duration { return i }
            off += c.duration
        }
        return project.clips.count - 1
    }

    // MARK: - Subtitle lines of clips and audio tracks

    func ownerOffset(_ o: CueOwner) -> Double {
        switch o {
        case .clip(let i): return offset(of: i)
        case .audio(let i): return project.audios[i].start
        }
    }

    func ownerLength(_ o: CueOwner) -> Double {
        switch o {
        case .clip(let i): return project.clips[i].duration
        case .audio(let i): return project.audios[i].duration
        }
    }

    func cues(_ o: CueOwner) -> [Cue] {
        switch o {
        case .clip(let i): return project.clips[i].cues
        case .audio(let i): return project.audios[i].cues
        }
    }

    func setCues(_ o: CueOwner, _ c: [Cue]) {
        switch o {
        case .clip(let i): project.clips[i].cues = c
        case .audio(let i): project.audios[i].cues = c
        }
    }

    func cue(_ r: CueRef) -> Cue { cues(r.owner)[r.index] }

    func setCue(_ r: CueRef, _ q: Cue) {
        var c = cues(r.owner)
        c[r.index] = q
        setCues(r.owner, c)
    }

    /// Whose subtitles are shown at time t: an audio track with its own subtitles, or the clip.
    func cueOwner(at t: Double) -> CueOwner? {
        if let ai = project.subtitleOverride(at: t) { return .audio(ai) }
        return clipIndex(at: t).map { .clip($0) }
    }

    /// The subtitle line under the playhead.
    var activeCue: CueRef? {
        guard let o = cueOwner(at: pos) else { return nil }
        let local = pos - ownerOffset(o)
        guard let qi = cues(o).firstIndex(where: { local >= $0.start && local < $0.end }) else { return nil }
        return CueRef(owner: o, index: qi)
    }

    var cueCount: Int {
        project.clips.reduce(0) { $0 + $1.cues.count } + project.audios.reduce(0) { $0 + ($1.subs ? $1.cues.count : 0) }
    }

    var canvasAspect: Double {
        guard let f = project.clips.first else { return 9.0 / 16.0 }
        return OutputSpec.aspect(dispW: f.effW, dispH: f.effH, index: project.aspectIdx)
    }

    /// A frame of the video's shape, for checking how large a text can be (only the shape matters).
    var fitCanvas: CGSize { CGSize(width: 1920 * canvasAspect, height: 1920) }

    // MARK: - Playback

    func togglePlay() {
        if project.clips.isEmpty { return }
        if playing {
            pause()
        } else {
            // At the end of the video, or of a sound that is longer: from the beginning.
            if abs(pos - total) < 0.05 || pos >= timelineEnd - 0.05 { seek(to: 0) }
            stopAtTheEndOfTheVideo()
            player.play()
            playing = true
        }
    }

    func pause() {
        player.pause()
        player.currentItem?.forwardPlaybackEndTime = .invalid
        playing = false
    }

    /// The result ends with the video. Playing on into a longer sound would hide that; started after the video, it plays to its end.
    private func stopAtTheEndOfTheVideo() {
        let hasRest = timelineEnd > total + 0.1 && pos < total
        player.currentItem?.forwardPlaybackEndTime = hasRest ? CMTime(seconds: total, preferredTimescale: 600) : .invalid
    }

    /// Moves the playhead and the player (smooth seeking while scrubbing).
    /// - Parameter force: Seeks even to the current time, to redraw the frame after the look changed.
    func seek(to t: Double, force: Bool = false) {
        let clamped = max(0, min(timelineEnd, t))
        if !force && clamped == pos && seekTarget == nil && !seeking { return }
        pos = clamped
        redraws = redraws || force
        if force { redrawAgainLater() }
        // Rounded up: just before a cut the player would show the last frame of the part that ends there.
        seekTarget = CMTime(value: Int64((pos * 600 - 0.001).rounded(.up)), timescale: 600)
        if !seeking { performSeek() }
    }

    /// A paused player can drop the last of several redraws that follow each other quickly, and then the old picture would stay
    /// until the playhead moves. So the picture is drawn again when nothing has changed for a moment.
    private func redrawAgainLater() {
        redrawTask?.cancel()
        redrawTask = Task { [weak self] in
            for pause in [300, 900] {
                try? await Task.sleep(for: .milliseconds(pause))
                guard let self, !Task.isCancelled, !self.playing, self.player.currentItem != nil else { return }
                self.redraws = true
                if self.seekTarget == nil { self.seekTarget = CMTime(value: Int64((self.pos * 600 - 0.001).rounded(.up)), timescale: 600) }
                if !self.seeking { self.performSeek() }
            }
        }
    }

    private func performSeek() {
        guard var target = seekTarget else { return }
        seekTarget = nil
        seeking = true
        // Never earlier than asked: before a cut there is another part.
        let later = redraws ? CMTime.zero : CMTime(value: 1, timescale: 60)
        if redraws {
            // The picture changed but the time did not: a seek to the same time draws nothing, and it can even drop a frame
            // that is being drawn. A place a hair further inside the same frame makes the player draw again.
            // The places take turns, so a frame drawn before is never taken for the new one.
            redrawPlace = redrawPlace % 4 + 1
            target = target + CMTime(value: target.seconds < timelineEnd - 0.01 ? redrawPlace : -redrawPlace, timescale: 600)
        }
        redraws = false
        seekGeneration += 1
        let generation = seekGeneration
        // The player may never report the end of a seek. Then the next one must not wait for it forever.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, self.seeking, generation == self.seekGeneration else { return }
            self.seeking = false
            if self.seekTarget != nil { self.performSeek() }
        }
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: later) { [weak self] _ in
            Task { @MainActor in
                guard let self, generation == self.seekGeneration else { return }
                self.seeking = false
                if self.seekTarget != nil { self.performSeek() }
            }
        }
    }

    /// The project as the preview shows it now: in some modes objects are hidden or an effect is off. The project itself stays.
    private var shownProject: Project {
        var p = project
        if isComparing, let plain = adjust?.withoutEffect(p, at: selectedClipIndex) { p = plain }
        if let focus { p = focus.seen(p) }
        return p
    }

    /// Draws the picture again after a mode changed. The player item stays, so nothing flashes.
    func redrawPreview() {
        guard !project.clips.isEmpty else { return }
        rebuild()
    }

    /// Rebuilds the preview composition after the clips or sound changed.
    func rebuild() {
        rebuildTask?.cancel()
        let p = shownProject
        let aspect = canvasAspect
        if p.clips.isEmpty {
            pause()
            show(nil)
            preview = nil
            compositionVersion += 1
            return
        }
        // Preview resolution: the output frame scaled to at most 960 on the long side.
        let long: Double = 960
        let size = aspect >= 1 ? CGSize(width: long, height: (long / aspect / 2).rounded() * 2)
                               : CGSize(width: (long * aspect / 2).rounded() * 2, height: long)
        let signature = p.compositionSignature()
        // Only looks changed (filter, crop, transition, window position): new instructions, same composition.
        if let preview, preview.signature == signature, preview.size == size, let item = player.currentItem {
            item.videoComposition = CompositionBuilder.videoComposition(project: p, layout: preview.layout, renderSize: size,
                                                                        fps: p.fps, subtitles: nil, stickers: nil)
            if !playing { seek(to: pos, force: true) }
            return
        }
        let wasPlaying = playing
        pause()
        rebuildTask = Task {
            do {
                let built = try await CompositionBuilder.build(project: p, renderSize: size, fps: p.fps, subtitles: nil, includesWholeSound: true)
                if Task.isCancelled { return }
                let item = AVPlayerItem(asset: built.asset)
                item.videoComposition = built.video
                item.audioMix = built.audioMix
                item.audioTimePitchAlgorithm = p.pitchAlgorithm
                watch(item)
                show(item)
                preview = PreviewState(signature: signature, size: size, layout: built.layout)
                compositionVersion += 1
                seek(to: pos, force: true)
                if wasPlaying { togglePlay() }
            } catch {
                if !Task.isCancelled { showToast(error.localizedDescription) }
            }
        }
    }

    private struct PreviewState {
        let signature: Data
        let size: CGSize
        let layout: CompositionBuilder.TrackLayout
    }

    private var preview: PreviewState?
    private var itemStatus: AnyCancellable?

    /// Gives the player another item. Seeks of the previous one no longer count.
    private func show(_ item: AVPlayerItem?) {
        player.replaceCurrentItem(with: item)
        seekGeneration += 1
        seeking = false
        seekTarget = nil
    }

    /// Reports a player item that failed instead of silently showing nothing, and shows the right frame of a ready one.
    private func watch(_ item: AVPlayerItem) {
        itemStatus = item.publisher(for: \.status)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak item] status in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // A seek asked for before the item was ready may have been dropped, without reporting its end.
                    if status == .readyToPlay, !self.playing {
                        self.seeking = false
                        self.seek(to: self.pos, force: true)
                    }
                    guard status == .failed else { return }
                    let reason = item?.error?.localizedDescription ?? localized("Unknown error")
                    self.preview = nil
                    self.showToast(localized("The preview could not start: %@", reason))
                }
            }
    }

    // MARK: - Undo and saving

    private var historyState: HistoryState { HistoryState(content: EditableContent(of: project), style: style) }

    /// Call before every edit: the current state becomes one Undo step and the Redo branch is dropped.
    func pushUndo() {
        endStyleAdjustment()
        history.record(historyState)
        updateHistoryState()
    }

    func undo() {
        endStyleAdjustment()
        guard let previous = history.undo(from: historyState) else { return }
        restore(previous)
    }

    func redo() {
        endStyleAdjustment()
        guard let next = history.redo(from: historyState) else { return }
        restore(next)
    }

    /// Changes the subtitle style as one Undo step; nothing is recorded when the style stays the same.
    func changeStyle(_ change: (inout StyleSettings) -> Void) {
        endStyleAdjustment()
        var s = style
        change(&s)
        guard s != style else { return }
        pushUndo()
        style = s
    }

    /// One step of a continuous style change (a slider move): the whole move becomes one Undo step when
    /// `endStyleAdjustment()` is called.
    func adjustStyle(_ change: (inout StyleSettings) -> Void) {
        if styleAdjustmentStart == nil { styleAdjustmentStart = historyState }
        var s = style
        change(&s)
        if s != style { style = s }
    }

    /// Ends a continuous style change: records it as one Undo step if the style ended up different.
    func endStyleAdjustment() {
        guard let start = styleAdjustmentStart else { return }
        styleAdjustmentStart = nil
        guard start.style != style else { return }
        history.record(start)
        updateHistoryState()
    }

    /// The state before a tool was opened, with the history as it was.
    struct EditStep {
        fileprivate let state: HistoryState
        fileprivate let history: EditHistory<HistoryState>
        fileprivate let pos: Double
    }

    func beginStep() -> EditStep {
        endStyleAdjustment()
        return EditStep(state: historyState, history: history, pos: pos)
    }

    /// All changes since `start` become one Undo step, or none when nothing is different; or they are taken back.
    func endStep(_ start: EditStep, _ end: ModeEnd) {
        endStyleAdjustment()
        let isChanged = historyState != start.state
        history = start.history
        switch end {
        case .keep:
            if isChanged { history.record(start.state) }
        case .discard:
            if isChanged { restore(start.state) }
            seek(to: start.pos)
        }
        updateHistoryState()
    }

    /// The standard subtitle style, as one Undo step.
    func resetStyle() {
        changeStyle { $0 = StyleSettings() }
    }

    /// Media files kept alive by the project and by every Undo/Redo step.
    var mediaInUse: Set<String> {
        history.allStates.reduce(project.mediaFiles) { $0.union($1.mediaFiles) }
    }

    /// Puts back a state of the history. The style is saved to the settings by its `didSet`, as after any edit.
    private func restore(_ state: HistoryState) {
        state.content.apply(to: &project)
        if style != state.style { style = state.style }
        updateHistoryState()
        if let s = selectedAudio, s >= project.audios.count { selectedAudio = nil }
        if openLayer == nil { selectedLayer = nil }
        pos = min(pos, timelineEnd)
        clipsChanged()
    }

    private func updateHistoryState() {
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    /// Call after any change to the clips or the sound.
    func clipsChanged(rebuildPlayer: Bool = true) {
        if rebuildPlayer { rebuild() }
        scheduleAutosave()
    }

    private func scheduleStyleSave() {
        styleSaveTask?.cancel()
        styleSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.style.save()
        }
    }

    /// Writes pending settings at once (the app goes to the background).
    func saveStyleNow() {
        styleSaveTask?.cancel()
        style.save()
    }

    func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if Task.isCancelled { return }
            saveNow()
        }
    }

    /// Saves the project in the background (see `ProjectSaver`); returns at once.
    /// A project without video is saved only if it is already on disk (it was emptied with "Start over");
    /// a new project with nothing added stays out of the list.
    func saveNow() {
        saveRevision += 1
        var snapshot = project
        snapshot.position = pos
        snapshot.savedAt = Date()
        let revision = saveRevision
        if !project.clips.isEmpty { ProjectStore.currentID = project.id }
        let previous = pendingSave
        pendingSave = Task { [weak self] in
            await previous?.value
            do {
                if try await ProjectSaver.shared.save(snapshot, revision: revision) == .written {
                    if snapshot.clips.isEmpty {
                        ProjectStore.removeThumbnail(of: snapshot.id)
                    } else {
                        ProjectStore.makeThumbnailIfNeeded(snapshot)
                    }
                }
            } catch {
                self?.reportSaveFailure(error)
            }
        }
    }

    /// Waits until every requested save is on disk.
    func waitForSaves() async {
        await pendingSave?.value
    }

    private func reportSaveFailure(_ error: Error) {
        // One message a minute at most: autosave retries on the next edit anyway.
        guard Date().timeIntervalSince(lastSaveFailure) > 60 else { return }
        lastSaveFailure = Date()
        showToast(localized("The project could not be saved: %@", error.localizedDescription))
    }

    func showToast(_ s: String) {
        toast = s
        UIAccessibility.post(notification: .announcement, argument: s)
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { toast = nil }
        }
    }

    // MARK: - Projects

    private func resetState() {
        // Frames of the previous project are dropped; late results of its requests are ignored.
        FilmStrip.shared.beginSession(keeping: Set(project.clips.map(\.file) + project.overlays.map(\.file)))
        history.clear()
        styleAdjustmentStart = nil
        updateHistoryState()
        // Nothing of the previous project is kept or taken back.
        adjustStart = nil
        focusStart = nil
        adjust = nil
        focus = nil
        arranged = nil
        held = nil
        isComparing = false
        viewZoom = ViewZoom()
        panel = nil
        selectedAudio = nil
        selectedLayer = nil
    }

    func newProject() {
        pause()
        saveNow()
        project = Project(name: ProjectStore.defaultName(), aspectIdx: prefs.aspectIdx, quality: prefs.quality, fps: prefs.fps)
        ProjectStore.currentID = nil
        resetState()
        pos = 0
        rebuild()
        showToast(localized("New project. The previous one is saved in the list"))
    }

    func openProject(_ id: String) {
        pause()
        saveNow()
        guard let p = ProjectStore.load(id) else { return }
        project = p
        ProjectStore.currentID = id
        resetState()
        pos = min(p.position, p.total)
        rebuild()
        checkInterruptedExport()
    }

    func deleteProject(_ id: String) {
        let wasCurrent = id == project.id
        ProjectStore.remove(id)
        if ExportJobStore.shared.load()?.projectID == id { discardInterruptedExport() }
        if wasCurrent {
            project = Project(name: ProjectStore.defaultName(), aspectIdx: prefs.aspectIdx, quality: prefs.quality, fps: prefs.fps)
            resetState()
            pos = 0
            rebuild()
        }
        let used = ProjectStore.usedMedia(extra: project).union(mediaInUse)
        MediaStore.cleanUnused(keeping: used)
        WaveformStore.shared.removeDiskCopies(except: used)
        BeatStore.shared.removeDiskCopies(except: used)
    }

    func renameProject(_ id: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        if id == project.id {
            project.name = n
            saveNow()
        } else {
            do {
                try ProjectStore.rename(id, to: n)
            } catch {
                showToast(localized("The project could not be saved: %@", error.localizedDescription))
            }
        }
    }

    // MARK: - Adding video

    /// Source of a picked video: a Photos item, or a file from "Files" already copied into an import staging folder.
    enum VideoSource: Sendable {
        case photos(PhotosPickerItem)
        case staged(URL, name: String)

        /// The staging copy to remove if the import never gets to this source.
        var stagedURL: URL? {
            if case .staged(let url, _) = self { return url }
            return nil
        }
    }

    func addVideos(_ items: [PhotosPickerItem]) { addVideos(sources: items.map { .photos($0) }) }

    /// Files picked in "Files": copied into the media folder, then added like gallery videos.
    func addVideoFiles(_ urls: [URL], overlay: Bool = false) {
        var sources: [VideoSource] = []
        for url in urls {
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension.lowercased()
            do {
                let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                try DiskSpace.require(size)
                sources.append(.staged(try ImportStaging.stage(copyOf: url), name: url.deletingPathExtension().lastPathComponent))
            } catch {
                let reason = error is DiskSpace.NotEnoughSpace ? error.localizedDescription : localized("The file could not be copied.")
                importFailure = ImportFailure(reason: reason, fileName: url.lastPathComponent, size: "-",
                                              type: ext.uppercased(), tracks: "-", log: error.localizedDescription)
            }
        }
        if overlay { addOverlays(sources: sources) } else { addVideos(sources: sources) }
    }

    /// Loads, checks and if needed converts each video; a failure opens the window with details.
    nonisolated static func loadClip(_ src: VideoSource, name: String, stage: @escaping @Sendable (String, Double?) -> Void) async throws -> Clip {
        let staged: URL
        var title = name
        switch src {
        case .photos(let item):
            stage(localized("Copying from the gallery"), nil)
            do {
                // The size is unknown until the copy is made: ask for room for a typical long video.
                try DiskSpace.require(800_000_000)
            } catch {
                throw ImportFailure(reason: error.localizedDescription, fileName: name, size: "-", type: "-", tracks: "-", log: "")
            }
            let movie: PickedMovie?
            do {
                movie = try await item.loadTransferable(type: PickedMovie.self)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ImportFailure(reason: localized("The video could not be taken from the gallery."), fileName: name, size: "-", type: "-", tracks: "-",
                                    log: error.localizedDescription)
            }
            guard let movie else {
                throw ImportFailure(reason: localized("The video could not be taken from the gallery."), fileName: name, size: "-", type: "-", tracks: "-", log: "")
            }
            staged = movie.url
        case .staged(let url, let n):
            staged = url
            title = n
        }
        return try await VideoImporter.prepare(staged: staged, name: title, stage: stage)
    }

    func addVideos(sources items: [VideoSource]) {
        guard !items.isEmpty else { return }
        pause()
        let wasEmpty = project.clips.isEmpty
        runWork(WorkProgress(title: localized("Adding video"), keepsScreenOn: true)) { [weak self] report in
            var added: [Clip] = []
            var failure: ImportFailure?
            do {
                for (i, item) in items.enumerated() {
                    let head = items.count > 1 ? localized("Video %d of %d", i + 1, items.count) + " · " : ""
                    do {
                        let clip = try await Editor.loadClip(item, name: localized("Video %d", i + 1)) { msg, f in
                            report.message(head + msg)
                            report.fraction(f)
                        }
                        added.append(clip)
                    } catch let e as ImportFailure {
                        failure = e
                    }
                }
                try Task.checkCancellation()
            } catch {
                // Cancelled: nothing of this import stays on disk.
                MediaStore.discard(added.map(\.file))
                for item in items { if let url = item.stagedURL { ImportStaging.discard(url) } }
                throw error
            }
            let newClips = added
            let fail = failure
            await MainActor.run {
                guard let self else { return }
                if let fail { self.importFailure = fail }
                guard !newClips.isEmpty else { return }
                self.pushUndo()
                // New parts go after the part under the playhead (or at the end).
                let insertAt = self.project.clips.isEmpty ? 0 : ((self.clipIndex(at: self.pos) ?? self.project.clips.count - 1) + 1)
                self.project.clips.insert(contentsOf: newClips, at: min(insertAt, self.project.clips.count))
                if wasEmpty { self.pos = 0 } else { self.pos = self.offset(of: insertAt) + 0.001 }
                self.clipsChanged()
                if wasEmpty && self.prefs.autoRecognize && fail == nil {
                    // Recognition takes over the progress card; this import is already applied.
                    self.recognize(replaceAll: true)
                }
            }
        }
    }

    // MARK: - Long work with progress

    /// Starts a long operation with a progress card; see `WorkCoordinator` for ownership rules.
    func runWork(_ p: WorkProgress, _ job: @escaping @Sendable (WorkReporter) async throws -> Void) {
        coordinator.start(p, job)
    }

    func cancelWork() {
        coordinator.cancel()
    }

    private lazy var coordinator = WorkCoordinator(
        idleTimer: UIApplication.shared,
        onChange: { [weak self] in self?.work = $0 },
        onError: { [weak self] in self?.showToast($0.localizedDescription) }
    )

    // MARK: - Video actions

    var selectedClipIndex: Int? { clipIndex(at: pos) }

    func splitClip() {
        guard let i = clipIndex(at: pos) else { return }
        let local = pos - offset(of: i)
        guard local > 0.2, local < project.clips[i].duration - 0.2 else {
            showToast(localized("Put the playhead inside the part, away from its edges"))
            return
        }
        pushUndo()
        let tail = project.clips[i].split(at: local)
        project.clips.insert(tail, at: i + 1)
        clipsChanged()
    }

    func deleteClip() {
        guard let i = clipIndex(at: pos) else { return }
        pushUndo()
        let off = offset(of: i)
        project.clips.remove(at: i)
        pos = min(off, total)
        if project.clips.isEmpty { panel = nil }
        clipsChanged()
    }

    func moveClip(_ d: Int) {
        guard let i = clipIndex(at: pos) else { return }
        let j = i + d
        guard j >= 0, j < project.clips.count else { return }
        pushUndo()
        let c = project.clips.remove(at: i)
        project.clips.insert(c, at: j)
        pos = offset(of: j) + 0.001
        clipsChanged()
        showToast(localized("Part moved"))
    }

    /// Puts part `from` at position `to` (long-press drag on the timeline). Undo is pushed by the caller.
    func moveClip(from: Int, to: Int) {
        guard project.clips.indices.contains(from), project.clips.indices.contains(to), from != to else { return }
        let c = project.clips.remove(at: from)
        project.clips.insert(c, at: to)
        pos = offset(of: to) + 0.001
        clipsChanged()
        showToast(localized("Part moved"))
    }

    /// Moves a whole subtitle line (long-press drag), keeping it between its neighbors.
    func moveCue(owner: CueOwner, original: Cue, by delta: Double, within bounds: ClosedRange<Double>) {
        guard let qi = cues(owner).firstIndex(where: { $0.id == original.id }) else { return }
        let moved = original.moved(by: delta, within: bounds)
        setCue(CueRef(owner: owner, index: qi), moved)
        pos = ownerOffset(owner) + moved.start + 0.001
    }

    func setSpeed(_ v: Double) {
        guard let i = clipIndex(at: pos) else { return }
        pushUndo()
        let off = offset(of: i)
        let local = pos - off
        let old = project.clips[i].timeMap
        project.clips[i].setSpeed(v)
        pos = off + project.clips[i].timeMap.local(sourceOffset: old.sourceOffset(local: local))
        clipsChanged()
    }

    /// A speed curve for the part under the playhead (empty: back to its base speed, constant).
    func setSpeedCurve(_ curve: [Double]) {
        guard let i = clipIndex(at: pos), !project.clips[i].isPhoto else { return }
        pushUndo()
        let off = offset(of: i)
        let local = pos - off
        let old = project.clips[i].timeMap
        let base = project.clips[i].baseSpeed
        project.clips[i].setSpeedCurve(curve, base: base)
        pos = off + project.clips[i].timeMap.local(sourceOffset: old.sourceOffset(local: local))
        clipsChanged()
    }

    func setAspect(_ idx: Int) {
        guard idx != project.aspectIdx else { return }
        pushUndo()
        project.aspectIdx = idx
        clipsChanged()
    }

    /// Live trim from the timeline; `original` is the clip before the drag started.
    func trimClip(_ index: Int, original: Clip, srcStart: Double, duration: Double) {
        guard project.clips.indices.contains(index) else { return }
        var c = original
        c.trim(srcStart: srcStart, duration: duration)
        if original.continuesPhotoMotion {
            // A piece of a longer motion stays where it was in time.
            let shift = srcStart - original.srcStart
            c.keys = original.keys.map { var k = $0; k.t -= shift; return k }
        } else if c.isPhoto {
            // The motion keeps its preset over the new length.
            c.keys = PhotoMotion.keys(kind: c.photoMotion, duration: min(c.photoMotionDuration ?? c.duration, c.duration))
        }
        project.clips[index] = c
    }

    // MARK: - Subtitle actions

    func updateCueText(_ text: String) {
        guard let r = activeCue else { return }
        var q = cue(r)
        q.setText(text)
        setCue(r, q)
        scheduleAutosave()
    }

    func addCue() {
        guard let o = cueOwner(at: pos) else {
            showToast(localized("Add a video first"))
            return
        }
        let off = ownerOffset(o)
        let len = ownerLength(o)
        let local = pos - off
        let end = min(local + 2, len)
        let start = max(0, min(local, end - 0.5))
        pushUndo()
        var list = cues(o)
        list.removeAll { $0.start < end && $0.end > start && $0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        list.append(Cue(start: start, end: end, text: localized("New subtitle")))
        list.sort { $0.start < $1.start }
        setCues(o, list)
        seek(to: off + start + 0.001)
        scheduleAutosave()
    }

    func splitCue() {
        guard let r = activeCue else {
            showToast(localized("Put the playhead inside a subtitle"))
            return
        }
        let local = pos - ownerOffset(r.owner)
        var q = cue(r)
        let w = Cue.words(in: q.text)
        guard local > q.start + 0.2, local < q.end - 0.2, w.count >= 2 else {
            showToast(localized("The playhead must be inside the subtitle, and it needs at least two words"))
            return
        }
        let ws = q.resolvedWordStarts()
        var k = 1
        for (i, s) in ws.enumerated() where s < local { k = i + 1 }
        k = max(1, min(w.count - 1, k))
        pushUndo()
        let tail = q.split(afterWord: k, at: local)
        var list = cues(r.owner)
        list[r.index] = q
        list.insert(tail, at: r.index + 1)
        setCues(r.owner, list)
        scheduleAutosave()
    }

    /// Joins the subtitle at the playhead with the next one.
    func mergeCueWithNext() {
        guard let r = activeCue else {
            showToast(localized("Put the playhead inside a subtitle"))
            return
        }
        var list = cues(r.owner)
        guard r.index + 1 < list.count else {
            showToast(localized("There is no next subtitle to join"))
            return
        }
        pushUndo()
        list[r.index] = list[r.index].merged(with: list[r.index + 1])
        list.remove(at: r.index + 1)
        setCues(r.owner, list)
        scheduleAutosave()
    }

    func deleteCue() {
        guard let r = activeCue else { return }
        pushUndo()
        var list = cues(r.owner)
        list.remove(at: r.index)
        setCues(r.owner, list)
        scheduleAutosave()
    }

    func clearAllCues() {
        pushUndo()
        for i in project.clips.indices { project.clips[i].cues.removeAll() }
        for i in project.audios.indices { project.audios[i].cues.removeAll() }
        scheduleAutosave()
    }

    /// Moves a cue edge by `delta` seconds.
    func nudge(start: Bool, delta: Double) {
        guard let r = activeCue else { return }
        let len = ownerLength(r.owner)
        var q = cue(r)
        if start {
            q.start = max(0, min(q.start + delta, q.end - 0.2))
        } else {
            q.end = min(len, max(q.end + delta, q.start + 0.2))
        }
        q.clampWordStarts()
        setCue(r, q)
        let off = ownerOffset(r.owner)
        seek(to: max(off + q.start + 0.001, min(pos, off + q.end - 0.001)))
        scheduleAutosave()
    }

    /// Sets cue bounds directly (timeline drag). Keeps the playhead inside the cue.
    func setCueBounds(owner: CueOwner, cueID: UUID, start: Double, end: Double) {
        guard let qi = cues(owner).firstIndex(where: { $0.id == cueID }) else { return }
        let r = CueRef(owner: owner, index: qi)
        var q = cue(r)
        q.start = start
        q.end = end
        q.clampWordStarts()
        setCue(r, q)
        let off = ownerOffset(owner)
        seek(to: max(off + q.start + 0.001, min(pos, off + q.end - 0.001)))
    }

    /// Shifts word highlight timing of all cues: plus is later, minus is earlier.
    func shiftWords(ms: Int) {
        guard ms != 0 else { return }
        pushUndo()
        let d = Double(ms) / 1000
        func shifted(_ list: [Cue]) -> [Cue] {
            list.map { q in
                var q = q
                guard let ws = q.wordStarts else { return q }
                var prev = q.start
                let end = q.end
                q.wordStarts = ws.map { v in
                    let n = max(prev, min(end - 0.000001, v + d))
                    prev = n
                    return n
                }
                return q
            }
        }
        for ci in project.clips.indices { project.clips[ci].cues = shifted(project.clips[ci].cues) }
        for ai in project.audios.indices { project.audios[ai].cues = shifted(project.audios[ai].cues) }
        scheduleAutosave()
        showToast(localized("Highlight shifted by %d ms", ms))
    }

    /// All subtitle texts in editing order: clips first, then audio tracks.
    var allTexts: [String] {
        project.clips.flatMap { $0.cues.map(\.text) } + project.audios.flatMap { $0.cues.map(\.text) }
    }

    /// Replaces all texts line by line (lines cannot be added or removed).
    func replaceAllTexts(_ lines: [String]) {
        pushUndo()
        var k = 0
        for ci in project.clips.indices {
            for qi in project.clips[ci].cues.indices where k < lines.count {
                project.clips[ci].cues[qi].setText(lines[k])
                k += 1
            }
        }
        for ai in project.audios.indices {
            for qi in project.audios[ai].cues.indices where k < lines.count {
                project.audios[ai].cues[qi].setText(lines[k])
                k += 1
            }
        }
        scheduleAutosave()
    }

    func srtText() -> String { Srt.make(project.globalCues()) }

    /// Puts cues from an .srt file onto the timeline (global times split by clips).
    func importSrt(_ text: String) {
        let cues = Srt.parse(text)
        guard !cues.isEmpty else {
            showToast(localized("No subtitles found in the file"))
            return
        }
        pushUndo()
        for i in project.clips.indices { project.clips[i].cues.removeAll() }
        for q in cues {
            guard let ci = clipIndex(at: q.start) else { continue }
            let off = offset(of: ci)
            var l = q.shifted(by: -off)
            l.end = min(l.end, project.clips[ci].duration)
            if l.end > l.start { project.clips[ci].cues.append(l) }
        }
        scheduleAutosave()
        showToast(localized("Loaded lines: %d", cues.count))
    }

    // MARK: - Recognition

    /// If GigaAM is chosen but not downloaded, offers the download first. Returns true when it asked.
    private func offerModel(_ proceed: @escaping () -> Void) -> Bool {
        guard prefs.engine == .giga, prefs.speechLocale.hasPrefix("ru"), !ModelStore.installed, !prefs.skipModelOffer else {
            return false
        }
        modelOffer = proceed
        return true
    }

    func recognize(replaceAll: Bool) {
        if offerModel({ [weak self] in self?.doRecognize(replaceAll: replaceAll) }) { return }
        doRecognize(replaceAll: replaceAll)
    }

    private func doRecognize(replaceAll: Bool) {
        // Photos have no sound to recognize.
        let todo = project.clips.indices.filter { !project.clips[$0].isPhoto && (replaceAll || project.clips[$0].cues.isEmpty) }
        guard !todo.isEmpty else { return }
        pause()
        if cueCount > 0 { pushUndo() }
        let clips = project.clips
        let prefs = self.prefs
        runWork(WorkProgress(title: localized("Speech recognition"), fraction: 0)) { [weak self] report in
            // The model takes about 250 MB: free it as soon as this recognition is over.
            defer { GigaEngine.releaseModel() }
            var results: [UUID: [Cue]] = [:]
            for (n, i) in todo.enumerated() {
                let clip = clips[i]
                let tag = todo.count > 1 ? localized("Part %d/%d: ", n + 1, todo.count) : ""
                let cues = try await Recognizer.transcribe(SpeechSource(clip: clip), engine: prefs.engine, localeID: prefs.speechLocale,
                                                           maxChars: prefs.maxChars) { msg, f in
                    report.message(tag + msg)
                    report.fraction((Double(n) + f) / Double(todo.count))
                }
                results[clip.id] = cues.keepingMarks(of: clip.cues)
            }
            let found = results
            await MainActor.run {
                guard let self else { return }
                for i in self.project.clips.indices {
                    if let c = found[self.project.clips[i].id] { self.project.clips[i].cues = c }
                }
                let n = found.values.reduce(0) { $0 + $1.count }
                if let first = self.project.globalCues().first {
                    self.seek(to: first.start + 0.001)
                }
                self.scheduleAutosave()
                self.showToast(n == 0 ? localized("No speech found") : localized("Done: %d lines. Check and fix them.", n))
            }
        }
    }

    func downloadModel(then proceed: (() -> Void)? = nil) {
        let next = proceed
        runWork(WorkProgress(title: localized("Downloading the GigaAM model"), fraction: 0)) { [weak self] report in
            try await ModelStore.download { msg, f in
                report.message(msg)
                report.fraction(f)
            }
            await MainActor.run {
                guard let self else { return }
                self.modelInstalled = ModelStore.installed
                self.showToast(localized("The model is downloaded. Internet is no longer needed for recognition."))
                if let next {
                    // Run after the progress card closes.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        next()
                    }
                }
            }
        }
    }

    func deleteModel() {
        ModelStore.delete()
        modelInstalled = ModelStore.installed
    }

    // MARK: - Sound

    func setOrigVolume(_ v: Double) {
        guard v != project.origVolPct else { return }
        pushUndo()
        project.origVolPct = v
        scheduleAutosave()
    }

    func setVideoFx(_ k: Int) {
        guard k != project.videoFx else { return }
        pushUndo()
        project.videoFx = k
        clipsChanged()
    }

    func addMusic(from url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
        let file = UUID().uuidString + "." + ext
        do {
            try FileManager.default.copyItem(at: url, to: MediaStore.url(for: file))
        } catch {
            showToast(localized("Could not read the sound"))
            return
        }
        addTrack(file: file, name: url.deletingPathExtension().lastPathComponent, voice: false, start: nil)
    }

    private func addTrack(file: String, name: String, voice: Bool, start: Double?) {
        Task {
            let asset = AVURLAsset(url: MediaStore.url(for: file))
            let dur = (try? await asset.load(.duration).seconds) ?? 0
            let hasAudio = !((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty
            guard dur.isFinite, dur > 0.2, hasAudio else {
                showToast(localized("Could not read the sound"))
                try? FileManager.default.removeItem(at: MediaStore.url(for: file))
                return
            }
            var a = AudioTrack(file: file, name: name, duration: dur)
            a.voice = voice
            a.start = start ?? (project.clips.isEmpty ? 0 : min(pos, max(0, total - 0.2)))
            a.volPct = voice ? 100 : 60
            pushUndo()
            project.audios.append(a)
            selectedAudio = project.audios.count - 1
            clipsChanged()
            if voice { showToast(localized("You can create subtitles for the recording: \"Track subtitles\" → \"Create from speech\".")) }
        }
    }

    func updateTrack(_ i: Int, rebuildPlayer: Bool = true, undo: Bool = true, _ change: (inout AudioTrack) -> Void) {
        guard project.audios.indices.contains(i) else { return }
        // A slider put back where it was changes nothing and makes no Undo step.
        var changed = project.audios[i]
        change(&changed)
        guard changed != project.audios[i] else { return }
        if undo { pushUndo() }
        project.audios[i] = changed
        clipsChanged(rebuildPlayer: rebuildPlayer)
    }

    func deleteTrack(_ i: Int) {
        guard project.audios.indices.contains(i) else { return }
        pushUndo()
        // First the selection: a panel must not ask for a track that is gone.
        selectedAudio = nil
        project.audios.remove(at: i)
        pos = min(pos, timelineEnd)
        clipsChanged()
    }

    func recognizeTrack(_ i: Int) {
        if offerModel({ [weak self] in self?.doRecognizeTrack(i) }) { return }
        doRecognizeTrack(i)
    }

    private func doRecognizeTrack(_ i: Int) {
        guard project.audios.indices.contains(i) else { return }
        pause()
        let track = project.audios[i]
        let prefs = self.prefs
        runWork(WorkProgress(title: localized("Subtitles for the track"), fraction: 0)) { [weak self] report in
            // The model takes about 250 MB: free it as soon as this recognition is over.
            defer { GigaEngine.releaseModel() }
            let cues = try await Recognizer.transcribe(SpeechSource(track: track), engine: prefs.engine, localeID: prefs.speechLocale,
                                                       maxChars: prefs.maxChars) { msg, f in
                report.message(msg)
                report.fraction(f)
            }.keepingMarks(of: track.cues)
            await MainActor.run {
                guard let self, let idx = self.project.audios.firstIndex(where: { $0.id == track.id }) else { return }
                self.pushUndo()
                self.project.audios[idx].cues = cues
                self.project.audios[idx].subs = !cues.isEmpty
                if let f = cues.first { self.seek(to: self.project.audios[idx].start + f.start + 0.001) }
                self.scheduleAutosave()
                self.showToast(cues.isEmpty ? localized("No speech found")
                               : localized("Done: %d lines. They are shown instead of the video subtitles where the track plays.", cues.count))
            }
        }
    }

    /// Moves a track on the timeline (drag), without rebuilding until the drag ends.
    func moveTrack(_ i: Int, to start: Double) {
        guard project.audios.indices.contains(i) else { return }
        // Into the video or nearer to it; a piece that lies after the video does not leap there at the first touch.
        project.audios[i].start = max(0, min(start, max(0, total - 0.2, project.audios[i].start)))
    }

    // MARK: - Voice recording

    var isRecording: Bool { recorder != nil }

    func startRecording() {
        guard !project.clips.isEmpty else {
            showToast(localized("Add a video first"))
            return
        }
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in
                if granted { self.beginRecording() } else { self.showToast(localized("Without microphone access the voice cannot be recorded")) }
            }
        }
    }

    private func beginRecording() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
            let url = MediaStore.url(for: "voice-\(UUID().uuidString).m4a")
            let r = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 128_000,
            ])
            guard r.record() else { throw EditorError.exportFailed }
            recorder = r
            recordURL = url
            recordingPaused = false
            recordStart = pos
            // The video plays without sound so the microphone does not pick it up.
            player.isMuted = true
            stopAtTheEndOfTheVideo()
            player.play()
            playing = true
        } catch {
            recorder = nil
            restorePlaybackSession()
            showToast(localized("Could not start recording"))
        }
    }

    func pauseRecording() {
        guard let r = recorder, !recordingPaused else { return }
        r.pause()
        recordingPaused = true
        pause()
    }

    func resumeRecording() {
        guard let r = recorder, recordingPaused else { return }
        r.record()
        recordingPaused = false
        stopAtTheEndOfTheVideo()
        player.play()
        playing = true
    }

    var recordingTime: Double { recorder?.currentTime ?? 0 }

    func stopRecording() {
        guard let r = recorder else { return }
        let elapsed = r.currentTime
        r.stop()
        recorder = nil
        recordingPaused = false
        pause()
        player.isMuted = false
        restorePlaybackSession()
        guard let url = recordURL else { return }
        if elapsed > 0.3 {
            let n = project.audios.filter(\.voice).count + 1
            addTrack(file: url.lastPathComponent, name: localized("Voice %d", n), voice: true, start: recordStart)
        } else {
            try? FileManager.default.removeItem(at: url)
            showToast(localized("The recording is too short"))
        }
    }

    func abortRecording() {
        guard let r = recorder else { return }
        r.stop()
        r.deleteRecording()
        recorder = nil
        recordingPaused = false
        pause()
        player.isMuted = false
        restorePlaybackSession()
    }

    private func restorePlaybackSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    // MARK: - Export

    func export(options: ExportOptions, aspect: Int) {
        let quality = options.quality, fps = options.fps, compression = options.compression
        pause()
        // The format is the only choice of this window that changes the edit itself.
        if project.aspectIdx != aspect { pushUndo() }
        project.quality = quality
        project.fps = fps
        project.subtitleExport = options.subtitles
        prefs.codec = options.codec
        if project.aspectIdx != aspect {
            project.aspectIdx = aspect
            rebuild()
        }
        saveNow()
        prefs.compression = compression
        startExport(options)
    }

    /// Renders the project as it is now. A long video is made in segments that survive an interruption.
    private func startExport(_ options: ExportOptions) {
        let p = project
        let st = style
        let long = SegmentedExporter.isUseful(for: p)
        interruptedExport = nil
        // What an interrupted export of this project left is of no use once it is exported in one go.
        if !long, ExportJobStore.shared.load()?.projectID == p.id { ExportJobStore.shared.clear() }
        runWork(WorkProgress(title: localized("Creating video"), fraction: 0, keepsScreenOn: true,
                             background: long ? .keepProgress : .cancel)) { [weak self] report in
            var made: URL?
            if long {
                do {
                    made = try await SegmentedExporter.export(project: p, style: st, options: options) { report.fraction($0) }
                } catch Exporter.ExportError.joinFailed(let reason) {
                    // The user still gets the video, only without the safety of segments.
                    exportLog.error("Segments could not be joined: \(reason, privacy: .public)")
                }
            }
            let url: URL
            if let made {
                url = made
            } else {
                url = try await Exporter.export(project: p, style: st, options: options) { report.fraction($0) }
            }
            report.message(localized("Saving to Photos…"))
            var saved = true
            do {
                try await Exporter.saveToPhotos(url)
            } catch {
                saved = false
            }
            let inPhotos = saved
            await MainActor.run { self?.exported = ExportedVideo(url: url, savedToPhotos: inPhotos) }
        }
    }

    /// Offers to go on with an export that was interrupted, if it still fits the open project. An export of a
    /// project that changed since then is deleted: its finished part shows the old content.
    func checkInterruptedExport() {
        guard work == nil, exported == nil, let job = ExportJobStore.shared.load(), job.projectID == project.id else { return }
        guard job.fingerprint == ExportJob.fingerprint(project: project, style: style, options: job.options) else {
            ExportJobStore.shared.clear()
            interruptedExport = nil
            showToast(localized("The project changed after the export was interrupted. Start the export again."))
            return
        }
        guard !job.finished.isEmpty else {
            ExportJobStore.shared.clear()
            return
        }
        interruptedExport = job
    }

    func resumeExport(_ job: ExportJob) {
        pause()
        startExport(job.options)
    }

    func discardInterruptedExport() {
        interruptedExport = nil
        ExportJobStore.shared.clear()
    }

    /// The user pressed "Cancel": unlike an interruption, nothing is kept.
    func cancelWorkByUser() {
        let keeps = work?.background == .keepProgress
        cancelWork()
        if keeps { discardInterruptedExport() }
    }

    /// Deletes the exported file once the result window is closed (it is in Photos or was shared).
    func discardExport() {
        if let url = exportedFile { try? FileManager.default.removeItem(at: url) }
        exportedFile = nil
        exported = nil
    }

    /// Quick 480p draft render with the export code and the choices of the export window, then playback.
    /// The project itself is not changed.
    func checkResult(aspect: Int, burnsSubtitles: Bool) {
        guard !project.clips.isEmpty else {
            showToast(localized("Add a video first"))
            return
        }
        pause()
        var draft = project
        draft.aspectIdx = aspect
        draft.burn = burnsSubtitles
        let p = draft
        let st = style
        runWork(WorkProgress(title: localized("Check: draft preview"), fraction: 0, background: .cancel)) { [weak self] report in
            let url = try await Exporter.export(project: p, style: st, quality: 480, fps: 24) { f in
                report.fraction(f)
            }
            await MainActor.run { self?.checkURL = url }
        }
    }
}

/// Owns a periodic time observer and removes it exactly once, when the editor is released.
/// `AVPlayer.removeTimeObserver` may be called from any thread, so this works from `deinit`.
final class TimeObservation {
    private let player: AVPlayer
    private let token: Any

    init(player: AVPlayer, token: Any) {
        self.player = player
        self.token = token
    }

    deinit { player.removeTimeObserver(token) }
}

// MARK: - Memory, audio interruptions and the app lifecycle

extension Editor {
    fileprivate func observeSystemEvents() {
        let center = NotificationCenter.default
        systemObservers = [
            center.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.releaseMemory() } },
            // A call, an alarm or Siri: playback stops; the user starts it again.
            center.publisher(for: AVAudioSession.interruptionNotification)
                .receive(on: RunLoop.main)
                .sink { [weak self] note in
                    MainActor.assumeIsolated {
                        let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                        if raw.flatMap { AVAudioSession.InterruptionType(rawValue: $0) } == .began { self?.pause() }
                    }
                },
            // Headphones unplugged: stop instead of playing from the speaker.
            center.publisher(for: AVAudioSession.routeChangeNotification)
                .receive(on: RunLoop.main)
                .sink { [weak self] note in
                    MainActor.assumeIsolated {
                        let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                        if raw.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) } == .oldDeviceUnavailable { self?.pause() }
                    }
                },
        ]
    }

    /// Memory warning: drop what can be made again. Frames on screen, the frame being made,
    /// GIFs held by a running export and the player item are kept.
    func releaseMemory() {
        FilmStrip.shared.trim()
        GifStore.purge()
        WaveformStore.shared.purge()
        BeatStore.shared.purge()
        PhotoCache.purge()
        TitleImages.purge()
        StickerStore.purgeCache()
        SubtitleImageCache.shared.clear()
        Task { await FilterPreviews.shared.clear() }
        // The recognition model is loaded only while recognizing and freed right after.
    }

    /// The app went to the background. Playback pauses and the project is saved. Video work
    /// (export, conversion, draft) needs the GPU and video encoder, which iOS stops in the background,
    /// so it is cancelled cleanly; recognition, pause search and downloads may finish within
    /// the background time iOS gives, and are cancelled if that runs out.
    func enterBackground() {
        pause()
        saveNow()
        saveStyleNow()
        // Give the save the time it needs to reach the disk before the app is suspended.
        let saving = UIApplication.shared.beginBackgroundTask(withName: "Save project", expirationHandler: nil)
        Task {
            await waitForSaves()
            UIApplication.shared.endBackgroundTask(saving)
        }
        guard let w = work else { return }
        switch w.background {
        case .cancel:
            backgroundInterruption = localized("\"%@\" stopped because the app was minimized. Start it again.", w.title)
            cancelWork()
        case .keepProgress:
            exportLog.info("Export interrupted; background GPU supported: \(BackgroundGPU.isSupported, privacy: .public)")
            backgroundInterruption = localized("\"%@\" stopped because the app was minimized. Start it again.", w.title)
            cancelWork()
        case .finishIfPossible:
            guard backgroundTask == .invalid else { return }
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: w.title) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.work != nil {
                        self.backgroundInterruption = localized("\"%@\" stopped because the app was minimized. Start it again.", w.title)
                        self.cancelWork()
                    }
                    self.endBackgroundTask()
                }
            }
        }
    }

    func enterForeground() {
        endBackgroundTask()
        checkInterruptedExport()
        if let message = backgroundInterruption {
            backgroundInterruption = nil
            // The offer to go on says it already.
            if interruptedExport == nil { showToast(message) }
        }
    }

    fileprivate func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
