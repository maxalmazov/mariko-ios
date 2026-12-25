import SwiftUI

// MARK: - Previewing a cut

extension Editor {
    /// Plays the place of a cut as it will sound after it: 1.5 s before it, then a jump over it and 1.5 s after.
    func previewCut(from a: Double, to b: Double) {
        previewTask?.cancel()
        pause()
        seek(to: max(0, a - 1.5), force: true)
        previewTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(150))
            self.player.play()
            self.playing = true
            while !Task.isCancelled, self.playing, self.pos < a - 0.03 {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard !Task.isCancelled, self.playing else { return }
            self.seek(to: b, force: true)
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self.pause()
        }
    }

    func stopPreview() {
        previewTask?.cancel()
        previewTask = nil
        pause()
    }
}

// MARK: - Reviewing cuts

/// Every found pause or piece with its own switch, a preview and the total, before anything is cut.
struct CutReviewSheet: View {
    @ObservedObject var ed: Editor
    let cuts: PendingCuts
    @Environment(\.dismiss) private var dismiss
    @State private var items: [PendingCuts.Item] = []
    @State private var off: Set<Int> = []
    @State private var minPause: Double = 0.7

    var body: some View {
        let chosen = items.filter { !off.contains($0.id) }
        VStack(alignment: .leading, spacing: 8) {
            WindowTitle(title: cuts.pauses ? localized("Pauses found") : localized("Pieces to cut"), closeLabel: localized("Cancel")) {
                ed.stopPreview()
                ed.pendingCuts = nil
            }
            HStack(spacing: Metrics.gap) {
                Chip(label: localized("All"), selected: off.isEmpty) { off = [] }
                Chip(label: localized("None of them"), selected: chosen.isEmpty) { off = Set(items.map(\.id)) }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metrics.gap) {
                    if cuts.pauses {
                        SliderRow(title: localized("Pause from"), range: 0.3...3, step: 0.1, value: $minPause,
                                  format: { localized("%@ s", TimeFmt.decimal($0)) }) {
                            ed.stopPreview()
                            dismiss()
                            let v = minPause
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { ed.findPauses(minPause: v) }
                        }
                    }
                    ForEach(items) { it in row(it) }
                    MText(localized("Recognition and pause detection can be wrong: check the places you are not sure about. Cutting can be undone."),
                          size: TextSize.caption, color: Theme.text2)
                }
            }
            MText(localized("Selected %d of %d · %@ s shorter", chosen.count, items.count,
                            TimeFmt.decimal(chosen.reduce(0) { $0 + $1.range.b - $1.range.a })), size: TextSize.secondary, bold: true)
                .frame(maxWidth: .infinity)
            PrimaryButton(label: localized("Cut"), fullWidth: true) {
                ed.stopPreview()
                if chosen.isEmpty { ed.pendingCuts = nil } else { ed.applyCuts(cuts.keeping(chosen)) }
            }
            .disabled(chosen.isEmpty)
            .accessibilityIdentifier("cuts.apply")
        }
        .padding(Metrics.padding)
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled()
        .onAppear {
            var offsets: [UUID: Double] = [:]
            for (i, c) in ed.project.clips.enumerated() { offsets[c.id] = ed.offset(of: i) }
            items = cuts.items(offsets: offsets)
            minPause = ed.prefs.layers.pauseThreshold
        }
    }

    private func row(_ it: PendingCuts.Item) -> some View {
        let len = it.range.b - it.range.a
        let words = context(it) ?? ""
        return HStack(spacing: 4) {
            SwitchRow(title: localized("At %@ · %@ s", TimeFmt.precise(it.start), TimeFmt.decimal(len)), subtitle: words.isEmpty ? nil : "«\(words)»",
                      isOn: Binding(get: { !off.contains(it.id) }, set: { v in if v { off.remove(it.id) } else { off.insert(it.id) } }))
            IconButton(icon: "ic_play", tint: Theme.accent, label: localized("Listen to how it will sound")) {
                ed.previewCut(from: it.start, to: it.start + len)
            }
        }
    }

    /// Words spoken inside the range, if any.
    private func context(_ it: PendingCuts.Item) -> String? {
        guard let c = ed.project.clips.first(where: { $0.id == it.clipID }) else { return nil }
        var out: [String] = []
        for q in c.cues where q.start < it.range.b && q.end > it.range.a {
            let w = Cue.words(in: q.text), st = q.resolvedWordStarts()
            for k in w.indices where st[k] >= it.range.a - 0.06 && st[k] < it.range.b { out.append(w[k]) }
        }
        return out.joined(separator: " ")
    }
}

// MARK: - Transcript editing

/// One token of the transcript: a word, or a long pause between words.
struct TranscriptToken: Identifiable, Equatable {
    let id: Int
    let clipID: UUID
    /// Number of the subtitle line in its part.
    let line: Int
    /// Clip-local time.
    let start: Double
    let end: Double
    let text: String
    let isPause: Bool
    let isFiller: Bool
}

enum Transcript {
    /// Words of the video subtitles in timeline order, with long pauses as their own tokens.
    static func tokens(of project: Project, pauseThreshold: Double) -> [TranscriptToken] {
        var out: [TranscriptToken] = []
        var n = 0
        for c in project.clips {
            let fillers = SmartCut.findFillers(c.cues, enabled: SmartCut.all)
            var prevEnd: Double?
            for (qi, q) in c.cues.enumerated() where q.start < c.duration {
                let w = Cue.words(in: q.text), st = q.resolvedWordStarts()
                guard st.count == w.count else { continue }
                for k in w.indices {
                    let s = st[k]
                    let next = k + 1 < w.count ? st[k + 1] : q.end
                    let e = min(next, q.end, s + SmartCut.estimatedDuration(ofWord: w[k]))
                    if let p = prevEnd, s - p >= pauseThreshold {
                        out.append(TranscriptToken(id: n, clipID: c.id, line: qi, start: p, end: s, text: String(format: "%.1f", s - p), isPause: true, isFiller: false))
                        n += 1
                    }
                    let filler = fillers.contains { $0.cueIndex == qi && k >= $0.wordIdx && k < $0.wordIdx + $0.take }
                    out.append(TranscriptToken(id: n, clipID: c.id, line: qi, start: s, end: max(s + 0.05, e), text: w[k], isPause: false, isFiller: filler))
                    n += 1
                    prevEnd = max(s + 0.05, e)
                }
            }
        }
        return out
    }

    /// Clip-local ranges covering the tokens, joined per clip (a little margin on both sides of words).
    static func ranges(of tokens: [TranscriptToken]) -> [UUID: [SmartCut.Range]] {
        var out: [UUID: [SmartCut.Range]] = [:]
        for t in tokens {
            let margin = t.isPause ? 0.0 : 0.03
            out[t.clipID, default: []].append(SmartCut.Range(a: max(0, t.start - margin), b: t.end + margin))
        }
        for k in out.keys { out[k] = SmartCut.merged(out[k] ?? [], minimumLength: 0.05) }
        return out
    }
}

/// The spoken text as words: tap a word, tap another to select everything between, then remove it or play it.
struct TranscriptSheet: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var tokens: [TranscriptToken] = []
    @State private var anchor: Int?
    @State private var focus: Int?

    private var selection: ClosedRange<Int>? {
        guard let a = anchor else { return nil }
        let b = focus ?? a
        return min(a, b)...max(a, b)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WindowTitle(title: localized("Edit by text"), onClose: { dismiss() })
            ScrollView {
                if tokens.isEmpty {
                    MText(localized("No words with timings yet: create subtitles first."), color: Theme.text2)
                } else {
                    LazyVStack(alignment: .leading, spacing: Metrics.gap) {
                        MText(localized("Tap a word to select it, then another one to select everything between them. Filler words are underlined; ⏸ is a long pause."),
                              size: TextSize.secondary, color: Theme.text2)
                        ForEach(lines) { line in
                            if let part = line.part { SectionLabel(text: localized("Part %d", part)).padding(.top, 4) }
                            MText(TimeFmt.clock(line.time), size: TextSize.caption, color: Theme.text2)
                            FlowLayout(spacing: 4) { ForEach(line.tokens) { t in token(t) } }
                        }
                    }
                }
            }
            actions
        }
        .padding(Metrics.padding)
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .onAppear { tokens = Transcript.tokens(of: ed.project, pauseThreshold: ed.prefs.layers.pauseThreshold) }
    }

    /// The words of one subtitle; the first line of a part has its number.
    private struct Line: Identifiable {
        let id: Int
        let part: Int?
        let time: Double
        var tokens: [TranscriptToken]
    }

    private var lines: [Line] {
        var out: [Line] = []
        for t in tokens {
            if let last = out.last?.tokens.last, last.clipID == t.clipID, last.line == t.line {
                out[out.count - 1].tokens.append(t)
                continue
            }
            let isNewPart = out.last?.tokens.last?.clipID != t.clipID
            let i = ed.project.clips.firstIndex { $0.id == t.clipID } ?? 0
            out.append(Line(id: t.id, part: isNewPart ? i + 1 : nil, time: ed.offset(of: i) + t.start, tokens: [t]))
        }
        return out
    }

    private func token(_ t: TranscriptToken) -> some View {
        let selected = selection?.contains(t.id) ?? false
        return PressArea {
            if anchor == nil || focus != nil && anchor != focus {
                anchor = t.id
                focus = nil
            } else {
                focus = t.id
            }
        } content: {
            Text(verbatim: t.isPause ? "⏸ " + localized("%@ s", t.text.replacingOccurrences(of: ".", with: ",")) : t.text)
                .font(AppFont.regular(t.isPause ? TextSize.secondary : TextSize.panelTitle))
                .foregroundStyle(selected ? Theme.onAccent : (t.isPause ? Theme.text2 : Theme.text))
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .wordLook(selected: selected, isMarked: t.isFiller)
        }
        .accessibilityLabel(t.isPause ? localized("Pause, %@ seconds", t.text) : t.text)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(t.isFiller ? localized("Filler word") : "")
    }

    private var actions: some View {
        let chosen = selection.map { r in tokens.filter { r.contains($0.id) } } ?? []
        let words = chosen.filter { !$0.isPause }.count
        let length = Transcript.ranges(of: chosen).values.joined().reduce(0) { $0 + $1.b - $1.a }
        return HStack(spacing: Metrics.gap) {
            IconButton(icon: "ic_close", label: localized("Clear the selection")) {
                anchor = nil
                focus = nil
            }
            .disabled(chosen.isEmpty)
            IconButton(icon: "ic_play", label: localized("Play")) {
                guard let first = chosen.first, let i = ed.project.clips.firstIndex(where: { $0.id == first.clipID }) else { return }
                ed.seek(to: ed.offset(of: i) + first.start, force: true)
                ed.togglePlay()
                dismiss()
            }
            .disabled(chosen.isEmpty)
            PrimaryButton(label: chosen.isEmpty ? localized("Cut") : localized("Cut words: %d · %@ s", words, TimeFmt.decimal(length)), fullWidth: true) {
                let ranges = Transcript.ranges(of: chosen)
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    ed.confirmCuts(ranges, pauses: false, fillers: nil, dropWords: true)
                }
            }
            .disabled(chosen.isEmpty)
            .accessibilityIdentifier("transcript.cut")
        }
    }
}

// MARK: - Voice quality

/// Possible sound problems found by measuring, with a suggestion that changes nothing until applied.
struct SoundIssue: Identifiable, Equatable {
    enum Kind: String {
        case noise, quiet, clipping, uneven
    }

    let kind: Kind
    let detail: String
    var id: String { kind.rawValue }
}

enum SoundCheck {
    /// Measures of one part: noise floor and speech level (dBFS of 20 ms windows), share of clipped peaks.
    struct Measure: Equatable {
        var floor: Float
        var speech: Float
        var clipped: Double
    }

    static func measure(db: [Float], peaks: [UInt8]) -> Measure? {
        guard db.count >= 25 else { return nil }
        let s = db.sorted()
        let floor = s[Int(Double(s.count) * 0.1)], speech = s[Int(Double(s.count) * 0.9)]
        let clipped = peaks.isEmpty ? 0 : Double(peaks.filter { $0 >= 254 }.count) / Double(peaks.count)
        return Measure(floor: floor, speech: speech, clipped: clipped)
    }

    /// Problems for a set of parts' measures.
    static func issues(_ m: [Measure]) -> [SoundIssue] {
        guard !m.isEmpty else { return [] }
        var out: [SoundIssue] = []
        let snr = m.map { $0.speech - $0.floor }.min() ?? 99
        let speech = m.map(\.speech)
        if snr < 22 {
            out.append(SoundIssue(kind: .noise, detail: localized("Speech is only %d dB above the background.", Int(snr.rounded()))))
        }
        if let loudest = speech.max(), loudest < -30 {
            out.append(SoundIssue(kind: .quiet, detail: localized("Speech peaks at about %d dB.", Int(loudest.rounded()))))
        }
        let clipped = m.map(\.clipped).max() ?? 0
        if clipped > 0.001 {
            out.append(SoundIssue(kind: .clipping, detail: localized("%@%% of the sound is at the maximum level.", TimeFmt.decimal(clipped * 100))))
        }
        if m.count > 1, let hi = speech.max(), let lo = speech.min(), hi - lo > 6 {
            out.append(SoundIssue(kind: .uneven, detail: localized("Parts differ in loudness by %d dB.", Int((hi - lo).rounded()))))
        }
        return out
    }
}

extension Editor {
    /// Measures the sound of every video part in the background and shows the result.
    func checkSound() {
        let clips = project.clips.filter { $0.hasAudio && !$0.isPhoto }
        guard !clips.isEmpty else {
            showToast(localized("The video has no sound to check"))
            return
        }
        pause()
        runWork(WorkProgress(title: localized("Checking the sound"), fraction: 0)) { [weak self] report in
            var measures: [SoundCheck.Measure] = []
            for (i, c) in clips.enumerated() {
                try Task.checkCancellation()
                report.fraction(Double(i) / Double(clips.count))
                let e = try await Task.detached { try Recognizer.energy20ms(SpeechSource(clip: c)) }.value
                let wave = try? await WaveformBuilder.build(url: c.url)
                var peaks: [UInt8] = []
                if let w = wave {
                    let a = max(0, Int(c.srcStart * WaveformData.baseRate))
                    let b = min(w.levels[0].count, Int((c.srcStart + c.srcSpan) * WaveformData.baseRate))
                    if a < b { peaks = Array(w.levels[0][a..<b]) }
                }
                if let m = SoundCheck.measure(db: e.db, peaks: peaks) { measures.append(m) }
            }
            let issues = SoundCheck.issues(measures)
            await MainActor.run { self?.soundIssues = issues }
        }
    }
}

/// Results of the sound check with suggestions; nothing changes until a suggestion is applied.
struct SoundCheckSheet: View {
    @ObservedObject var ed: Editor
    let issues: [SoundIssue]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                WindowTitle(title: localized("Sound check"), onClose: { dismiss() })
                if issues.isEmpty {
                    MText(localized("No problems found: the speech is clear and even."))
                }
                ForEach(issues) { issue in
                    VStack(alignment: .leading, spacing: 6) {
                        MText(title(issue.kind), bold: true)
                        MText(issue.detail, size: TextSize.secondary, color: Theme.text2)
                        if let s = suggestion(issue.kind) {
                            SecondaryButton(icon: "ic_check", label: s.label) {
                                s.apply()
                                ed.showToast(localized("Applied. Undo brings it back."))
                            }
                        } else {
                            MText(localized("This cannot be repaired in editing; record again if possible."), size: TextSize.secondary, color: Theme.text2)
                        }
                    }
                    .card()
                }
                MText(localized("The check measures loudness only; it can be wrong about music or loud places."), size: TextSize.caption, color: Theme.text2)
            }
            .padding(18)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }

    private func title(_ k: SoundIssue.Kind) -> String {
        switch k {
        case .noise: return localized("Noticeable background noise")
        case .quiet: return localized("Quiet speech")
        case .clipping: return localized("Distorted loud sounds")
        case .uneven: return localized("Uneven loudness")
        }
    }

    private func suggestion(_ k: SoundIssue.Kind) -> (label: String, apply: () -> Void)? {
        switch k {
        case .noise:
            return (localized("Noise reduction 60%"), {
                // Already strong enough: nothing changes, so no Undo step.
                guard ed.project.videoNoiseReduction < 0.6 else { return }
                ed.pushUndo()
                ed.project.videoNoiseReduction = 0.6
                ed.clipsChanged()
            })
        case .quiet, .uneven:
            return (localized("Even loudness"), { ed.setVideoFx(2) })
        case .clipping:
            return nil
        }
    }
}
