import CoreGraphics
import Foundation

/// Zoom on phrases: some phrases are shown closer, others at normal size.
///
/// `plan` only decides the moments, from the words and pauses of the subtitles; `keys` turns them into
/// ordinary zoom points. The rules are in docs/keywords-and-zoom.md; the shared cases in
/// `MarikoTests/Cases/zoom.json` are for Android too.
enum AutoZoom {
    struct Settings: Equatable, Sendable {
        /// Zoom of the closer phrases.
        var strength = 1.2
        var isSmooth = true
        /// The least time between the end of a change and the start of the next one, seconds.
        var spacing = 4.0

        static let strengths = [1.1, 1.2, 1.3]
        /// Often, normal, rarely.
        static let spacings = [1.5, 4.0, 7.0]
        static let minimumSpacing = 1.5
    }

    /// How long a smooth change takes, timeline seconds.
    static let glide = 0.4
    /// A gap between words that starts a new phrase.
    static let pause = 0.3
    /// Middle of the closer picture when there is no face.
    static let defaultCenter = CGPoint(x: 0.5, y: 0.45)

    struct Change: Equatable, Sendable {
        /// Timeline seconds from the start of the part; equal when the picture changes at once.
        var start: Double
        var end: Double
        var isCloser: Bool
    }

    /// What happens in one part.
    struct PartPlan: Equatable, Sendable {
        /// The state the part starts in; nil when the part needs no point at its start.
        var entry: Bool?
        var changes: [Change] = []
    }

    struct Word: Equatable, Sendable {
        var start: Double
        var end: Double
        var startsPhrase: Bool
        /// End of the word before it, or 0.
        var previousEnd: Double
    }

    /// Spoken words in timeline order. A line starts a phrase, and so does a word after a pause.
    static func words(in cues: [Cue]) -> [Word] {
        var out: [Word] = []
        var previousEnd = 0.0
        for cue in cues.sorted(by: { $0.start < $1.start }) {
            let words = Cue.words(in: cue.text), starts = cue.resolvedWordStarts()
            for k in words.indices {
                let start = starts[k]
                let next = k + 1 < words.count ? starts[k + 1] : cue.end
                let end = max(start, min(next, cue.end, start + SmartCut.estimatedDuration(ofWord: words[k])))
                // A line on a cut stands in both parts; its words outside this part are not said here.
                if start >= cue.start - 0.06, start < cue.end {
                    let s = max(start, previousEnd)
                    out.append(Word(start: s, end: max(s, end), startsPhrase: k == 0 || s - previousEnd >= pause, previousEnd: previousEnd))
                }
                previousEnd = max(previousEnd, end)
            }
        }
        return out
    }

    /// When the picture changes. `clips` follow each other on the timeline from 0, `cues` are in its time.
    /// Changes start only between words. Points set by hand stay, and automatic ones come only after them.
    static func plan(clips: [Clip], cues: [Cue], settings: Settings) -> [PartPlan] {
        let spacing = max(Settings.minimumSpacing, settings.spacing)
        let words = Self.words(in: cues)
        let total = clips.reduce(0) { $0 + $1.duration }
        var plans: [PartPlan] = []
        var isCloser = false
        var lastEnd = 0.0
        var begin = 0.0
        for (n, clip) in clips.enumerated() {
            let end = begin + clip.duration
            defer { begin = end }
            var plan = PartPlan()
            if clip.isPhoto {
                // A photo has its own motion: the zoom starts over after it.
                isCloser = false
                lastEnd = end
                plans.append(plan)
                continue
            }
            let byHand = clip.zoomKeys.last { !$0.isAutomatic }
            if let byHand {
                isCloser = byHand.isCloser
                lastEnd = max(lastEnd, begin + clip.timeMap.local(sourceOffset: byHand.t - clip.srcStart))
            }
            var entry = isCloser
            for word in words where word.startsPhrase && word.start >= begin && word.start < end && word != words.first {
                var change: Change
                if n > 0, byHand == nil, plan.changes.isEmpty, word.previousEnd <= begin + 1e-6, word.start - begin < glide {
                    // The cut between the parts is the most natural place.
                    change = Change(start: begin, end: begin, isCloser: !isCloser)
                } else if settings.isSmooth {
                    // The movement uses the pause before the phrase, as far as there is one.
                    let start = max(word.previousEnd, word.start - glide)
                    change = Change(start: start, end: start + glide, isCloser: !isCloser)
                } else {
                    change = Change(start: word.start, end: word.start, isCloser: !isCloser)
                }
                guard change.start >= begin, change.end <= end, change.start - lastEnd >= spacing - 1e-6,
                      total - change.end >= Settings.minimumSpacing - 1e-6 else { continue }
                isCloser.toggle()
                lastEnd = change.end
                if change.start == begin, change.end == begin {
                    entry = isCloser
                } else {
                    change.start -= begin
                    change.end -= begin
                    plan.changes.append(change)
                }
            }
            if byHand == nil, entry || !plan.changes.isEmpty { plan.entry = entry }
            if byHand != nil, plan.changes.isEmpty { isCloser = clip.zoomWindow(at: clip.duration).zoom > 1.02 }
            // A point hidden behind the end of the part does not hold back the next parts.
            lastEnd = min(lastEnd, end)
            plans.append(plan)
        }
        return plans
    }

    /// The zoom points of a part: those set by hand and the planned ones.
    /// - Parameter center: middle of the closer picture at a source time.
    static func keys(for plan: PartPlan, in clip: Clip, settings: Settings, center: (Double) -> CGPoint) -> [ZoomKey] {
        let map = clip.timeMap
        func key(at t: Double, _ isCloser: Bool, travel: Double) -> ZoomKey {
            guard isCloser else { return ZoomKey(t: t, zoom: 1, travel: travel, isAutomatic: true) }
            let c = center(t)
            // As far as the edges allow, so the stored place is the shown one.
            let w = ZoomWindow(zoom: settings.strength, cx: Double(c.x), cy: Double(c.y))
            return ZoomKey(t: t, zoom: settings.strength, cx: w.cx, cy: w.cy, travel: travel, isAutomatic: true)
        }
        var out = clip.zoomKeys.filter { !$0.isAutomatic }
        if let entry = plan.entry { out.append(key(at: map.source(local: 0), entry, travel: 0)) }
        for c in plan.changes {
            let t = map.source(local: c.end)
            out.append(key(at: t, c.isCloser, travel: t - map.source(local: c.start)))
        }
        return out.sorted { $0.t < $1.t }
    }

    /// Source times at which a closer picture begins: a face is looked for there.
    static func closerTimes(of plan: PartPlan, in clip: Clip) -> [Double] {
        let map = clip.timeMap
        return (plan.entry == true ? [map.source(local: 0)] : []) + plan.changes.filter(\.isCloser).map { map.source(local: $0.end) }
    }

    /// Middle of the most noticeable face near source time `t`, in fractions of the picture that the part shows
    /// there without zoom; nil without a visible face.
    static func faceCenter(in samples: [FaceSample], of clip: Clip, at t: Double, outputAspect: Double) -> CGPoint? {
        var plain = clip
        plain.zoomKeys = []
        let local = clip.timeMap.local(sourceOffset: t - clip.srcStart)
        let shown = PictureWindow(of: plain, vertical: outputAspect < Reframe.widestVertical)
            .rect(at: local, frame: CGSize(width: clip.dispW, height: clip.dispH), outputAspect: outputAspect)
        let near = samples.filter { $0.t >= t - 0.35 && $0.t <= t + 1.2 }
        let faces = Reframe.samples(near, inside: shown).flatMap(\.faces)
        return faces.max { Reframe.prominence($0) < Reframe.prominence($1) }.map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    /// Points for all `clips`; faces are looked for only where the picture gets closer.
    static func run(clips: [Clip], cues: [Cue], settings: Settings, outputAspect: Double, detector: FaceDetecting = VisionFaceDetector(),
                    progress: @Sendable (Double) -> Void) async throws -> [[ZoomKey]] {
        let plans = plan(clips: clips, cues: cues, settings: settings)
        let places = zip(clips, plans).map { closerTimes(of: $1, in: $0) }
        let count = places.reduce(0) { $0 + $1.count }
        var done = 0
        var out: [[ZoomKey]] = []
        for (n, clip) in clips.enumerated() {
            var centers: [Double: CGPoint] = [:]
            for t in places[n] {
                try Task.checkCancellation()
                var center = faceCenter(in: clip.faces, of: clip, at: t, outputAspect: outputAspect)
                if center == nil {
                    // Three looks into the phrase: one frame may have closed eyes or a turned head.
                    let length = max(0, min(0.9, clip.srcStart + clip.srcSpan - t))
                    let samples = try await Reframe.analyze(url: clip.url, start: t, duration: length, rate: 3, detector: detector) { _ in }
                    center = faceCenter(in: samples, of: clip, at: t, outputAspect: outputAspect)
                }
                centers[t] = center
                done += 1
                progress(Double(done) / Double(max(1, count)))
            }
            let found = centers
            out.append(clip.isPhoto ? clip.zoomKeys : keys(for: plans[n], in: clip, settings: settings) { found[$0] ?? defaultCenter })
        }
        return out
    }
}

// MARK: - Editing

extension Editor {
    /// Which parts auto zoom changes.
    enum AutoZoomScope { case part, video }

    private func autoZoomRange(_ scope: AutoZoomScope) -> Range<Int> {
        switch scope {
        case .video: return project.clips.indices
        case .part: return selectedClipIndex.map { $0..<($0 + 1) } ?? 0..<0
        }
    }

    /// Lines shown over the parts of `range`, in time from its start.
    private func cues(over range: Range<Int>) -> [Cue] {
        let start = offset(of: range.lowerBound), end = offset(of: range.upperBound)
        return project.globalCues().filter { $0.end > start && $0.start < end }.map { cue in
            var q = cue
            q.start = max(start, q.start)
            q.end = min(end, q.end)
            return q.shifted(by: -start)
        }
    }

    func hasSubtitles(for scope: AutoZoomScope) -> Bool {
        let range = autoZoomRange(scope)
        return !range.isEmpty && !cues(over: range).isEmpty
    }

    /// Makes zoom points from phrases, as one Undo step. Points set by hand stay.
    func autoZoom(_ settings: AutoZoom.Settings, scope: AutoZoomScope) {
        let range = autoZoomRange(scope)
        guard !range.isEmpty else { return }
        let cues = self.cues(over: range)
        guard !cues.isEmpty else {
            showToast(localized("Create subtitles first"))
            return
        }
        pause()
        let clips = Array(project.clips[range])
        let aspect = canvasAspect
        runWork(WorkProgress(title: localized("Auto zoom"), fraction: 0, keepsScreenOn: true, background: .cancel)) { [weak self] report in
            report.message(localized("Looking for faces in the part"))
            let keys = try await AutoZoom.run(clips: clips, cues: cues, settings: settings, outputAspect: aspect) { report.fraction($0) }
            await MainActor.run { self?.applyAutoZoom(keys, to: clips) }
        }
    }

    /// Puts the points into the parts they were made for, unless those were edited meanwhile.
    func applyAutoZoom(_ keys: [[ZoomKey]], to clips: [Clip]) {
        guard let start = project.clips.firstIndex(where: { $0.id == clips.first?.id }), start + clips.count <= project.clips.count,
              Array(project.clips[start..<(start + clips.count)]) == clips else { return }
        let count = keys.reduce(0) { $0 + $1.filter { $0.isAutomatic && $0.isCloser }.count }
        guard zip(keys, clips).contains(where: { $0 != $1.zoomKeys }) else {
            showToast(count == 0 ? localized("The phrases are too short for auto zoom") : localized("Auto zoom is already like this"))
            return
        }
        pushUndo()
        for (n, k) in keys.enumerated() { project.clips[start + n].zoomKeys = k }
        clipsChanged()
        showToast(count == 0 ? localized("The phrases are too short for auto zoom") : localized("Closer places: %d. The points can be changed.", count))
    }
}
