import AVFoundation
import PhotosUI
import SwiftUI

/// A list of cuts waiting for the user's confirmation.
struct PendingCuts: Identifiable {
    let id = UUID()
    /// Ranges inside each clip (clip-local time), by clip id.
    let ranges: [UUID: [SmartCut.Range]]
    let count: Int
    let seconds: Double
    let pauses: Bool
    /// Filler words to remove from the text before cutting.
    let fillers: Set<String>?
    /// Words spoken inside the cut ranges leave the subtitle text (fillers and transcript cuts).
    var dropWords = false

    /// Every range as one reviewable item, in timeline order.
    struct Item: Identifiable, Equatable {
        let id: Int
        let clipID: UUID
        let range: SmartCut.Range
        /// Where it starts on the timeline.
        let start: Double

        static func == (a: Item, b: Item) -> Bool { a.id == b.id && a.clipID == b.clipID && a.start == b.start }
    }

    func items(offsets: [UUID: Double]) -> [Item] {
        var out: [Item] = []
        for (cid, rs) in ranges {
            for r in rs { out.append(Item(id: 0, clipID: cid, range: r, start: (offsets[cid] ?? 0) + r.a)) }
        }
        return out.sorted { $0.start < $1.start }.enumerated().map { Item(id: $0.offset, clipID: $0.element.clipID, range: $0.element.range, start: $0.element.start) }
    }

    /// The same cuts limited to the chosen items.
    func keeping(_ chosen: [Item]) -> PendingCuts {
        var r: [UUID: [SmartCut.Range]] = [:]
        for it in chosen { r[it.clipID, default: []].append(it.range) }
        for k in r.keys { r[k]?.sort { $0.a < $1.a } }
        var p = PendingCuts(ranges: r, count: chosen.count, seconds: chosen.reduce(0) { $0 + $1.range.b - $1.range.a },
                            pauses: pauses, fillers: fillers)
        p.dropWords = dropWords
        return p
    }
}

/// Filler words found in the subtitles, for the choice dialog.
struct FillerChoice: Identifiable {
    let id = UUID()
    let words: [String]
    let counts: [String: Int]
}

extension Editor {
    // MARK: - Filters

    func setFilter(_ id: Int) {
        guard let i = clipIndex(at: pos) else { return }
        pushUndo()
        let pct = project.clips[i].filter == 0 ? 100 : project.clips[i].filterPct
        for k in project.clips.indices where k == i || filterAll {
            project.clips[k].filter = id
            project.clips[k].filterPct = pct
        }
        clipsChanged()
    }

    func setFilterPct(_ v: Double) {
        guard let i = clipIndex(at: pos) else { return }
        let f = project.clips[i].filter
        for k in project.clips.indices where k == i || (filterAll && project.clips[k].filter == f) {
            project.clips[k].filterPct = v
        }
        clipsChanged()
    }

    // MARK: - Transitions and frame

    func setTransition(_ mode: Int, length: Double? = nil) {
        guard let i = clipIndex(at: pos) else { return }
        let c = project.clips[i]
        guard c.trans != mode || (length ?? c.transDur) != c.transDur else { return }
        pushUndo()
        project.clips[i].trans = mode
        if let length { project.clips[i].transDur = length }
        clipsChanged()
    }

    /// Applies a crop to the clip under the playhead (and to other parts of the same file when `all`).
    func setCrop(_ r: [Double], all: Bool) {
        guard let i = clipIndex(at: pos) else { return }
        pushUndo()
        let file = project.clips[i].file
        for k in project.clips.indices where k == i || (all && project.clips[k].file == file) {
            project.clips[k].cropL = r[0]
            project.clips[k].cropT = r[1]
            project.clips[k].cropR = r[2]
            project.clips[k].cropB = r[3]
            project.clips[k].stillCrop = nil
        }
        clipsChanged()
    }

    // MARK: - Smart cuts

    func findPauses(minPause: Double) {
        guard !project.clips.isEmpty else { return }
        pause()
        let clips = project.clips
        runWork(WorkProgress(title: localized("Looking for pauses"), fraction: 0)) { [weak self] report in
            var found: [UUID: [SmartCut.Range]] = [:]
            for (i, c) in clips.enumerated() {
                try Task.checkCancellation()
                report.message(localized("Listening: part %d of %d", i + 1, clips.count))
                report.fraction(Double(i) / Double(clips.count))
                guard c.hasAudio, !c.isPhoto else { continue }
                let e = try await Task.detached { try Recognizer.energy20ms(SpeechSource(clip: c)) }.value
                // Pauses in source time → timeline time of the clip.
                found[c.id] = SmartCut.findPauses(db: e.db, samples: e.samples, minPause: minPause * c.speed, keep: 0.15 * c.speed)
                    .map { SmartCut.Range(a: c.timeMap.local(sourceOffset: $0.a), b: c.timeMap.local(sourceOffset: $0.b)) }
            }
            let result = found
            await MainActor.run { self?.confirmCuts(result, pauses: true, fillers: nil) }
        }
    }

    /// Filler words in the subtitles with their counts (clear fillers first, then the "by meaning" ones).
    func fillerChoice() -> FillerChoice? {
        guard cueCount > 0 else {
            showToast(localized("Create subtitles first: filler words are found in them"))
            return nil
        }
        var counts: [String: Int] = [:]
        for c in project.clips {
            for h in SmartCut.findFillers(c.cues, enabled: SmartCut.all) { counts[h.word, default: 0] += 1 }
        }
        if counts.isEmpty {
            showToast(localized("No filler words found in the subtitles"))
            return nil
        }
        let words = counts.keys.sorted { x, y in
            let wx = SmartCut.isWeak(x), wy = SmartCut.isWeak(y)
            if wx != wy { return !wx }
            return counts[x]! > counts[y]!
        }
        return FillerChoice(words: words, counts: counts)
    }

    func prepareFillerCuts(_ enabled: Set<String>) {
        var found: [UUID: [SmartCut.Range]] = [:]
        for c in project.clips {
            found[c.id] = SmartCut.findFillers(c.cues, enabled: enabled).compactMap { h in
                let a = h.s + 0.03, b = h.e - 0.03
                return b - a >= 0.12 ? SmartCut.Range(a: a, b: b) : nil
            }
        }
        confirmCuts(found, pauses: false, fillers: enabled, dropWords: true)
    }

    func confirmCuts(_ found: [UUID: [SmartCut.Range]], pauses: Bool, fillers: Set<String>?, dropWords: Bool = false) {
        var norm: [UUID: [SmartCut.Range]] = [:]
        var n = 0
        var secs = 0.0
        for (id, rs) in found {
            let r = SmartCut.merged(rs, minimumLength: 0.15)
            norm[id] = r
            n += r.count
            secs += r.reduce(0) { $0 + $1.b - $1.a }
        }
        if n == 0 {
            showToast(localized("Nothing suitable found"))
            return
        }
        var p = PendingCuts(ranges: norm, count: n, seconds: secs, pauses: pauses, fillers: fillers)
        p.dropWords = dropWords
        pendingCuts = p
    }

    /// Cuts the ranges out of the clips and pulls tracks, windows and the rest of the timeline together.
    func applyCuts(_ p: PendingCuts) {
        pause()
        pushUndo()
        if p.dropWords || p.fillers != nil {
            // Only the words inside the chosen ranges leave the text.
            for ci in project.clips.indices {
                guard let rs = p.ranges[project.clips[ci].id], !rs.isEmpty else { continue }
                SmartCut.dropWords(in: &project.clips[ci].cues, ranges: rs)
            }
        }
        var removed = 0.0
        var pieces = 0
        for ci in stride(from: project.clips.count - 1, through: 0, by: -1) {
            let cid = project.clips[ci].id
            guard let rs = p.ranges[cid], !rs.isEmpty else { continue }
            let clipOff = offset(of: ci)
            SmartCut.prepareCues(&project.clips[ci].cues, ranges: rs)
            // Cut from the end so earlier ranges keep their times.
            var idx = ci
            for r in rs.reversed() {
                let len0 = project.clips[idx].duration
                let a = max(0, r.a)
                var b = min(len0, r.b)
                if b - a < 0.1 { continue }
                if b < len0 - 0.04 {
                    let tail = project.clips[idx].split(at: b)
                    project.clips.insert(tail, at: idx + 1)
                } else {
                    b = len0
                }
                let len = b - a
                if a > 0.04 {
                    _ = project.clips[idx].split(at: a)
                } else {
                    project.clips.remove(at: idx)
                    ripple(after: clipOff + a, length: len)
                    removed += len
                    pieces += 1
                    idx = -1
                    break
                }
                ripple(after: clipOff + a, length: len)
                removed += len
                pieces += 1
            }
            _ = idx
        }
        pos = min(pos, max(0, total - 0.001))
        pendingCuts = nil
        clipsChanged()
        showToast(localized("Pieces cut: %d, shorter by %@ s", pieces, String(format: "%.1f", removed).replacingOccurrences(of: ".", with: ",")))
    }

    /// After cutting [g, g+len) everything later moves to the left.
    private func ripple(after g: Double, length len: Double) {
        func shift(_ t: Double) -> Double { t >= g + len ? t - len : (t > g ? g : t) }
        for i in project.stickers.indices.reversed() {
            project.stickers[i].start = shift(project.stickers[i].start)
            project.stickers[i].end = shift(project.stickers[i].end)
            if project.stickers[i].end - project.stickers[i].start < 0.1 { project.stickers.remove(at: i) }
        }
        for i in project.titles.indices.reversed() {
            project.titles[i].start = shift(project.titles[i].start)
            project.titles[i].end = shift(project.titles[i].end)
            if project.titles[i].end - project.titles[i].start < 0.1 { project.titles.remove(at: i) }
        }
        for i in project.audios.indices { project.audios[i].start = shift(project.audios[i].start) }
        for i in project.overlays.indices.reversed() {
            let s = shift(project.overlays[i].start)
            let e = shift(project.overlays[i].end)
            if e - s < 0.1 {
                project.overlays.remove(at: i)
            } else {
                project.overlays[i].start = s
                project.overlays[i].duration = e - s
            }
        }
    }

    // MARK: - Windows over the video

    func addOverlays(_ items: [PhotosPickerItem]) { addOverlays(sources: items.map { .photos($0) }) }

    func addOverlays(sources items: [VideoSource]) {
        guard !items.isEmpty, !project.clips.isEmpty else {
            if project.clips.isEmpty { showToast(localized("Add a video first")) }
            return
        }
        pause()
        runWork(WorkProgress(title: localized("Adding video"), keepsScreenOn: true)) { [weak self] report in
            var added: [Clip] = []
            do {
                for item in items {
                    do {
                        added.append(try await Editor.loadClip(item, name: localized("Window")) { msg, f in
                            report.message(msg)
                            report.fraction(f)
                        })
                    } catch let e as ImportFailure {
                        await MainActor.run { self?.importFailure = e }
                    }
                }
                try Task.checkCancellation()
            } catch {
                MediaStore.discard(added.map(\.file))
                for item in items { if let url = item.stagedURL { ImportStaging.discard(url) } }
                throw error
            }
            let found = added
            await MainActor.run {
                guard let self, !found.isEmpty else { return }
                self.pushUndo()
                for c in found {
                    let start = min(self.pos, max(0, self.total - 0.3))
                    var o = OverlayItem(file: c.file, name: c.name, duration: min(c.srcDuration, max(0.3, self.total - start)),
                                        srcDuration: c.srcDuration, dispW: c.dispW, dispH: c.dispH, hasAudio: c.hasAudio)
                    o.start = start
                    self.project.overlays.append(o)
                }
                self.selectedOverlay = self.project.overlays.count - 1
                self.clipsChanged()
                self.showToast(localized("Drag the window on the video; pinch to resize."))
            }
        }
    }

    func updateOverlay(_ i: Int, rebuildPlayer: Bool = true, undo: Bool = true, _ change: (inout OverlayItem) -> Void) {
        guard project.overlays.indices.contains(i) else { return }
        var changed = project.overlays[i]
        change(&changed)
        guard changed != project.overlays[i] else { return }
        if undo { pushUndo() }
        project.overlays[i] = changed
        clipsChanged(rebuildPlayer: rebuildPlayer)
    }

    func deleteOverlay(_ i: Int) {
        guard project.overlays.indices.contains(i) else { return }
        pushUndo()
        project.overlays.remove(at: i)
        selectedOverlay = project.overlays.isEmpty ? nil : max(0, i - 1)
        clipsChanged()
    }

    /// Splits a window at the playhead: each part keeps its own settings.
    func splitOverlay(_ i: Int) {
        guard project.overlays.indices.contains(i) else { return }
        let o = project.overlays[i]
        let off = pos - o.start
        guard off > 0.3, off < o.duration - 0.3 else {
            showToast(localized("Put the playhead inside the window, away from its edges"))
            return
        }
        pushUndo()
        var b = o
        b.id = UUID()
        b.trimStart(by: off)
        project.overlays[i].trimEnd(by: off - o.duration, timelineLength: total)
        project.overlays.insert(b, at: i + 1)
        selectedOverlay = i + 1
        clipsChanged()
    }

    /// Trims the window's source: new start and/or end inside the file.
    func trimOverlay(_ i: Int, srcStart: Double?, srcEnd: Double?) {
        guard project.overlays.indices.contains(i) else { return }
        var o = project.overlays[i]
        let end = srcEnd ?? (o.srcStart + o.duration)
        let start = srcStart ?? o.srcStart
        guard end - start >= 0.3 else { return }
        o.srcStart = max(0, start)
        o.duration = (min(end, o.srcDuration) - o.srcStart) / o.speed
        project.overlays[i] = o
        clipsChanged()
    }

    /// Moves a window on the timeline (drag), without rebuilding until the drag ends.
    func moveOverlay(_ i: Int, to start: Double) {
        guard project.overlays.indices.contains(i) else { return }
        project.overlays[i].start = max(0, min(start, max(0, total - 0.2)))
    }

    /// Window active at the playhead, if any, preferring the selected one.
    var overlayAtPlayhead: Int? {
        if let s = selectedOverlay, project.overlays.indices.contains(s),
           pos >= project.overlays[s].start, pos < project.overlays[s].end { return s }
        return project.overlays.indices.last { pos >= project.overlays[$0].start && pos < project.overlays[$0].end }
    }

    // MARK: - Window speed and motion

    func setOverlaySpeed(_ i: Int, _ speed: Double) {
        updateOverlay(i) { $0.setSpeed(speed, timelineLength: total) }
    }

    /// Writes (or updates) a motion key of window `i` at the playhead.
    func setOverlayKey(_ i: Int) {
        guard let o = project.overlays[safe: i] else { return }
        let t = pos - o.start
        guard t >= 0, t <= o.duration else {
            showToast(localized("Put the playhead where the window is visible"))
            return
        }
        updateOverlay(i) { o in
            o.applyMotion(at: t)
            o.setKey(at: t)
        }
    }

    func removeOverlayKey(_ i: Int) {
        guard let o = project.overlays[safe: i] else { return }
        let t = pos - o.start
        updateOverlay(i) { $0.removeKey(near: t) }
    }

    func clearOverlayMotion(_ i: Int) {
        updateOverlay(i) { $0.keys.removeAll() }
    }

    func overlayMotionPreset(_ i: Int, kind: Int) {
        guard let o = project.overlays[safe: i] else { return }
        let t = max(0, pos - o.start)
        updateOverlay(i) { o in
            o.keys = Motion.preset(kind, for: o.motionState(at: t), length: o.duration)
            o.applyMotion(at: t)
        }
    }
}
