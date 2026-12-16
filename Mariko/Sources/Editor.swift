import AVFoundation
import Combine
import PhotosUI
import SwiftUI

enum Panel: Equatable {
    case video, captions, style
}

struct WorkProgress: Equatable {
    var title: String
    var message: String = ""
    var fraction: Double? = nil
}

/// Editor state: the project, playback, selection and every editing action.
@MainActor
final class Editor: ObservableObject {
    @Published var project: Project
    @Published var style: StyleSettings { didSet { if style != oldValue { style.save() } } }
    @Published var prefs: AppPrefs { didSet { if prefs != oldValue { prefs.save() } } }
    @Published var pos: Double = 0
    @Published var playing = false
    @Published var panel: Panel?
    @Published var styleTab = 0
    @Published var work: WorkProgress?
    @Published var toast: String?
    @Published var sheet: ActionSheetContent?
    @Published var canUndo = false
    /// Changes when the composition is rebuilt (forces the stage to refresh).
    @Published var compositionVersion = 0
    @Published var checkURL: URL?

    let player = AVPlayer()
    private var undoStack: [[Clip]] = []
    private var timeObserver: Any?
    private var endObserver: AnyCancellable?
    private var rebuildTask: Task<Void, Never>?
    private var workTask: Task<Void, Never>?
    private var autosaveTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var seekTarget: CMTime?
    private var seeking = false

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
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.playing, !self.seeking else { return }
                self.pos = min(self.total, max(0, t.seconds))
            }
        }
        endObserver = NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.playing = false
                }
            }
        rebuild()
    }

    // MARK: - Timeline geometry

    var total: Double { project.total }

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

    /// Clip index and cue index of the subtitle under the playhead.
    var activeCue: (clip: Int, cue: Int)? {
        guard let ci = clipIndex(at: pos) else { return nil }
        let local = pos - offset(of: ci)
        guard let qi = project.clips[ci].cues.firstIndex(where: { local >= $0.start && local < $0.end }) else { return nil }
        return (ci, qi)
    }

    var cueCount: Int { project.clips.reduce(0) { $0 + $1.cues.count } }

    var canvasAspect: Double {
        guard let f = project.clips.first else { return 9.0 / 16.0 }
        return OutputSpec.aspect(dispW: f.dispW, dispH: f.dispH, index: project.aspectIdx)
    }

    // MARK: - Playback

    func togglePlay() {
        if project.clips.isEmpty { return }
        if playing {
            pause()
        } else {
            if pos >= total - 0.05 { seek(to: 0) }
            player.play()
            playing = true
        }
    }

    func pause() {
        player.pause()
        playing = false
    }

    /// Moves the playhead and the player (smooth seeking while scrubbing).
    func seek(to t: Double) {
        pos = max(0, min(total, t))
        let target = CMTime(seconds: pos, preferredTimescale: 600)
        seekTarget = target
        if !seeking { performSeek() }
    }

    private func performSeek() {
        guard let target = seekTarget else { return }
        seekTarget = nil
        seeking = true
        let tol = CMTime(value: 1, timescale: 60)
        player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seeking = false
                if self.seekTarget != nil { self.performSeek() }
            }
        }
    }

    /// Rebuilds the preview composition after the clips changed.
    func rebuild() {
        rebuildTask?.cancel()
        let clips = project.clips
        let aspect = canvasAspect
        let fps = project.fps
        let wasPlaying = playing
        pause()
        if clips.isEmpty {
            player.replaceCurrentItem(with: nil)
            compositionVersion += 1
            return
        }
        // Preview resolution: the output frame scaled to at most 1280 on the long side.
        let long: Double = 1280
        let size = aspect >= 1 ? CGSize(width: long, height: (long / aspect / 2).rounded() * 2)
                               : CGSize(width: (long * aspect / 2).rounded() * 2, height: long)
        rebuildTask = Task {
            do {
                let built = try await CompositionBuilder.build(clips: clips, renderSize: size, fps: fps, subtitles: nil)
                if Task.isCancelled { return }
                let item = AVPlayerItem(asset: built.asset)
                item.videoComposition = built.video
                item.audioTimePitchAlgorithm = .spectral
                player.replaceCurrentItem(with: item)
                compositionVersion += 1
                seek(to: pos)
                if wasPlaying { togglePlay() }
            } catch {
                if !Task.isCancelled { showToast(error.localizedDescription) }
            }
        }
    }

    // MARK: - Undo and saving

    func pushUndo() {
        undoStack.append(project.clips)
        if undoStack.count > 40 { undoStack.removeFirst() }
        canUndo = true
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        project.clips = prev
        canUndo = !undoStack.isEmpty
        pos = min(pos, total)
        clipsChanged()
    }

    /// Call after any change to the clips.
    func clipsChanged(rebuildPlayer: Bool = true) {
        if rebuildPlayer { rebuild() }
        scheduleAutosave()
    }

    func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if Task.isCancelled { return }
            saveNow()
        }
    }

    func saveNow() {
        guard !project.clips.isEmpty else { return }
        project.position = pos
        ProjectStore.save(project)
        ProjectStore.currentID = project.id
    }

    func showToast(_ s: String) {
        toast = s
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.6))
            if !Task.isCancelled { toast = nil }
        }
    }

    // MARK: - Projects

    func newProject() {
        pause()
        saveNow()
        project = Project(name: ProjectStore.defaultName(), aspectIdx: prefs.aspectIdx, quality: prefs.quality, fps: prefs.fps)
        ProjectStore.currentID = nil
        undoStack.removeAll()
        canUndo = false
        pos = 0
        panel = nil
        rebuild()
        showToast(L("New project. The previous one is saved in the list"))
    }

    func openProject(_ id: String) {
        pause()
        saveNow()
        guard let p = ProjectStore.load(id) else { return }
        project = p
        ProjectStore.currentID = id
        undoStack.removeAll()
        canUndo = false
        pos = min(p.position, p.total)
        panel = nil
        rebuild()
    }

    func deleteProject(_ id: String) {
        let wasCurrent = id == project.id
        ProjectStore.remove(id)
        if wasCurrent {
            project = Project(name: ProjectStore.defaultName(), aspectIdx: prefs.aspectIdx, quality: prefs.quality, fps: prefs.fps)
            undoStack.removeAll()
            canUndo = false
            pos = 0
            panel = nil
            rebuild()
        }
        MediaStore.cleanUnused(keeping: ProjectStore.usedMedia(extra: project))
    }

    func renameProject(_ id: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        if id == project.id {
            project.name = n
            saveNow()
        } else {
            ProjectStore.rename(id, to: n)
        }
    }

    // MARK: - Adding video

    func addVideos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pause()
        let wasEmpty = project.clips.isEmpty
        runWork(WorkProgress(title: L("Adding video"))) { [weak self] in
            var added: [Clip] = []
            for (i, item) in items.enumerated() {
                await MainActor.run { self?.work?.message = L("Video %d of %d", i + 1, items.count) }
                guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { continue }
                let clip = try await MediaStore.makeClip(file: movie.file, name: L("Video %d", i + 1))
                added.append(clip)
            }
            let newClips = added
            await MainActor.run {
                guard let self, !newClips.isEmpty else { return }
                self.pushUndo()
                // New parts go after the part under the playhead (or at the end).
                let insertAt = self.project.clips.isEmpty ? 0 : ((self.clipIndex(at: self.pos) ?? self.project.clips.count - 1) + 1)
                self.project.clips.insert(contentsOf: newClips, at: min(insertAt, self.project.clips.count))
                if wasEmpty { self.pos = 0 } else { self.pos = self.offset(of: insertAt) + 0.001 }
                self.clipsChanged()
                if wasEmpty && self.prefs.autoRecognize {
                    self.recognize(replaceAll: true)
                }
            }
        }
    }

    // MARK: - Long work with progress

    func runWork(_ p: WorkProgress, _ job: @escaping @Sendable () async throws -> Void) {
        workTask?.cancel()
        work = p
        workTask = Task {
            do {
                try await job()
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { showToast(error.localizedDescription) }
            }
            work = nil
        }
    }

    func cancelWork() {
        workTask?.cancel()
        work = nil
    }

    // MARK: - Video actions

    var selectedClipIndex: Int? { clipIndex(at: pos) }

    func splitClip() {
        guard let i = clipIndex(at: pos) else { return }
        let local = pos - offset(of: i)
        guard local > 0.2, local < project.clips[i].duration - 0.2 else {
            showToast(L("Put the playhead inside the part, away from its edges"))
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
        showToast(L("Part moved"))
    }

    func setSpeed(_ v: Double) {
        guard let i = clipIndex(at: pos) else { return }
        pushUndo()
        let off = offset(of: i)
        let local = pos - off
        let k = project.clips[i].speed / v
        project.clips[i].changeSpeed(v)
        pos = off + local * k
        clipsChanged()
    }

    func setAspect(_ idx: Int) {
        project.aspectIdx = idx
        clipsChanged()
    }

    /// Live trim from the timeline; `original` is the clip before the drag started.
    func trimClip(_ index: Int, original: Clip, srcStart: Double, duration: Double) {
        guard project.clips.indices.contains(index) else { return }
        var c = original
        c.trim(srcStart: srcStart, duration: duration)
        project.clips[index] = c
    }

    // MARK: - Subtitle actions

    func updateCueText(_ text: String) {
        guard let a = activeCue else { return }
        project.clips[a.clip].cues[a.cue].text = text
        scheduleAutosave()
    }

    func addCue() {
        guard let ci = clipIndex(at: pos) else {
            showToast(L("Add a video first"))
            return
        }
        let off = offset(of: ci)
        let len = project.clips[ci].duration
        let local = pos - off
        let end = min(local + 2, len)
        let start = max(0, min(local, end - 0.5))
        pushUndo()
        project.clips[ci].cues.removeAll { $0.start < end && $0.end > start && $0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        project.clips[ci].cues.append(Cue(start: start, end: end, text: L("New subtitle")))
        project.clips[ci].cues.sort { $0.start < $1.start }
        seek(to: off + start + 0.001)
        scheduleAutosave()
    }

    func splitCue() {
        guard let a = activeCue else {
            showToast(L("Put the playhead inside a subtitle"))
            return
        }
        let off = offset(of: a.clip)
        let local = pos - off
        var q = project.clips[a.clip].cues[a.cue]
        let w = Cue.words(q.text)
        guard local > q.start + 0.2, local < q.end - 0.2, w.count >= 2 else {
            showToast(L("The playhead must be inside the subtitle, and it needs at least two words"))
            return
        }
        let ws = q.resolvedWordStarts()
        var k = 1
        for (i, s) in ws.enumerated() where s < local { k = i + 1 }
        k = max(1, min(w.count - 1, k))
        pushUndo()
        let tail = q.splitAfterWord(k, at: local)
        project.clips[a.clip].cues[a.cue] = q
        project.clips[a.clip].cues.insert(tail, at: a.cue + 1)
        scheduleAutosave()
    }

    func deleteCue() {
        guard let a = activeCue else { return }
        pushUndo()
        project.clips[a.clip].cues.remove(at: a.cue)
        scheduleAutosave()
    }

    func clearAllCues() {
        pushUndo()
        for i in project.clips.indices { project.clips[i].cues.removeAll() }
        scheduleAutosave()
    }

    /// Moves a cue edge by `delta` seconds.
    func nudge(start: Bool, delta: Double) {
        guard let a = activeCue else { return }
        let len = project.clips[a.clip].duration
        var q = project.clips[a.clip].cues[a.cue]
        if start {
            q.start = max(0, min(q.start + delta, q.end - 0.2))
        } else {
            q.end = min(len, max(q.end + delta, q.start + 0.2))
        }
        q.clampWords()
        project.clips[a.clip].cues[a.cue] = q
        let off = offset(of: a.clip)
        seek(to: max(off + q.start + 0.001, min(pos, off + q.end - 0.001)))
        scheduleAutosave()
    }

    /// Sets cue bounds directly (timeline drag). Keeps the playhead inside the cue.
    func setCueBounds(clip ci: Int, cueID: UUID, start: Double, end: Double) {
        guard project.clips.indices.contains(ci),
              let qi = project.clips[ci].cues.firstIndex(where: { $0.id == cueID }) else { return }
        var q = project.clips[ci].cues[qi]
        q.start = start
        q.end = end
        q.clampWords()
        project.clips[ci].cues[qi] = q
        let off = offset(of: ci)
        pos = max(off + q.start + 0.001, min(pos, off + q.end - 0.001))
        seek(to: pos)
    }

    /// Shifts word highlight timing of all cues: plus is later, minus is earlier.
    func shiftWords(ms: Int) {
        guard ms != 0 else { return }
        pushUndo()
        let d = Double(ms) / 1000
        for ci in project.clips.indices {
            for qi in project.clips[ci].cues.indices {
                var q = project.clips[ci].cues[qi]
                guard let ws = q.wordStarts else { continue }
                var prev = q.start
                q.wordStarts = ws.map { v in
                    let n = max(prev, min(q.end - 0.000001, v + d))
                    prev = n
                    return n
                }
                project.clips[ci].cues[qi] = q
            }
        }
        scheduleAutosave()
        showToast(L("Highlight shifted by %d ms", ms))
    }

    /// Replaces all texts line by line (lines cannot be added or removed).
    func replaceAllTexts(_ lines: [String]) {
        pushUndo()
        var k = 0
        for ci in project.clips.indices {
            for qi in project.clips[ci].cues.indices where k < lines.count {
                project.clips[ci].cues[qi].text = lines[k]
                k += 1
            }
        }
        scheduleAutosave()
    }

    func srtText() -> String { Srt.make(CompositionBuilder.globalCues(project.clips)) }

    /// Puts cues from an .srt file onto the timeline (global times split by clips).
    func importSrt(_ text: String) {
        let cues = Srt.parse(text)
        guard !cues.isEmpty else {
            showToast(L("No subtitles found in the file"))
            return
        }
        pushUndo()
        for i in project.clips.indices { project.clips[i].cues.removeAll() }
        for q in cues {
            guard let ci = clipIndex(at: q.start) else { continue }
            let off = offset(of: ci)
            var l = q.shifted(-off)
            l.end = min(l.end, project.clips[ci].duration)
            if l.end > l.start { project.clips[ci].cues.append(l) }
        }
        scheduleAutosave()
        showToast(L("Loaded lines: %d", cues.count))
    }

    // MARK: - Recognition

    func recognize(replaceAll: Bool) {
        let todo = project.clips.indices.filter { replaceAll || project.clips[$0].cues.isEmpty }
        guard !todo.isEmpty else { return }
        pause()
        if cueCount > 0 { pushUndo() }
        let clips = project.clips
        let localeID = prefs.speechLocale
        let maxChars = prefs.maxChars
        runWork(WorkProgress(title: L("Speech recognition"), fraction: 0)) { [weak self] in
            var results: [UUID: [Cue]] = [:]
            for (n, i) in todo.enumerated() {
                let clip = clips[i]
                let tag = todo.count > 1 ? L("Part %d/%d: ", n + 1, todo.count) : ""
                await MainActor.run { self?.work?.message = tag + L("listening…") }
                let cues = try await Recognizer.transcribe(clip: clip, localeID: localeID, maxChars: maxChars) { f in
                    Task { @MainActor in
                        self?.work?.fraction = (Double(n) + f) / Double(todo.count)
                    }
                }
                results[clip.id] = cues
            }
            let found = results
            await MainActor.run {
                guard let self else { return }
                for i in self.project.clips.indices {
                    if let c = found[self.project.clips[i].id] { self.project.clips[i].cues = c }
                }
                let n = self.cueCount
                if let first = CompositionBuilder.globalCues(self.project.clips).first {
                    self.seek(to: first.start + 0.001)
                }
                self.scheduleAutosave()
                self.showToast(n == 0 ? L("No speech found") : L("Done: %d lines. Check and fix them.", n))
            }
        }
    }

    // MARK: - Export

    func export(quality: Int, fps: Int, aspect: Int) {
        pause()
        project.quality = quality
        project.fps = fps
        if project.aspectIdx != aspect {
            project.aspectIdx = aspect
            rebuild()
        }
        saveNow()
        let p = project
        let st = style
        runWork(WorkProgress(title: L("Creating video"), fraction: 0)) { [weak self] in
            let url = try await Exporter.export(project: p, style: st, quality: quality, fps: fps) { f in
                Task { @MainActor in self?.work?.fraction = f }
            }
            await MainActor.run { self?.work?.message = L("Saving to Photos…") }
            try await Exporter.saveToPhotos(url)
            try? FileManager.default.removeItem(at: url)
            await MainActor.run { self?.showToast(L("Video saved to Photos")) }
        }
    }

    /// Quick 480p draft render with the export code, then playback.
    func checkResult() {
        guard !project.clips.isEmpty else {
            showToast(L("Add a video first"))
            return
        }
        pause()
        let p = project
        let st = style
        runWork(WorkProgress(title: L("Check: draft preview"), fraction: 0)) { [weak self] in
            let url = try await Exporter.export(project: p, style: st, quality: 480, fps: 24) { f in
                Task { @MainActor in self?.work?.fraction = f }
            }
            await MainActor.run { self?.checkURL = url }
        }
    }
}
