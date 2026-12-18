import AVFoundation
import SwiftUI
import UIKit

/// One action of the contextual bar for the selected object.
struct ContextAction: Identifiable {
    let id: String
    let icon: String
    let label: String
    var danger = false
    var enabled = true
    let perform: () -> Void
}

/// Actions for the selected object in one scrolling row of equal, large targets.
/// The selected object's name sits on the left so it is clear what the actions apply to.
struct ContextBar: View {
    let title: String
    let actions: [ContextAction]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(Theme.accent).frame(width: 7, height: 7)
                MText(title, size: 12, color: Theme.text2).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(localized("Selected: %@", title))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(actions) { a in
                        Button(action: a.perform) {
                            VStack(spacing: 4) {
                                MIcon(name: a.icon, size: 24, tint: a.danger ? Theme.danger : Theme.text)
                                Text(verbatim: a.label)
                                    .font(AppFont.regular(11))
                                    .foregroundStyle(a.danger ? Theme.danger : Theme.text)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            .frame(minWidth: 70, minHeight: 58)
                            .padding(.horizontal, 6)
                            .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall + 2).fill(Theme.surface2))
                            .opacity(a.enabled ? 1 : 0.4)
                        }
                        .buttonStyle(PressStyle())
                        .disabled(!a.enabled)
                        .accessibilityLabel(a.label)
                        .accessibilityIdentifier("action.\(a.id)")
                    }
                }
            }
        }
    }
}

/// A titled group of actions shown as a grid of equal tiles. Used in panels instead of a generic
/// overflow menu: every action stays visible under a heading that says what it is about.
struct ToolGroup: View {
    let title: String
    let actions: [ContextAction]

    private let columns = [GridItem(.adaptive(minimum: 76, maximum: 120), spacing: 6)]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(text: title)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                ForEach(actions) { a in
                    Button(action: a.perform) {
                        VStack(spacing: 4) {
                            MIcon(name: a.icon, size: 22, tint: a.danger ? Theme.danger : Theme.text)
                            Text(verbatim: a.label)
                                .font(AppFont.regular(12))
                                .foregroundStyle(a.danger ? Theme.danger : Theme.text)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 62)
                        .padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: Metrics.radiusSmall + 2).fill(Theme.surface2))
                        .opacity(a.enabled ? 1 : Metrics.disabledOpacity)
                    }
                    .buttonStyle(PressStyle())
                    .disabled(!a.enabled)
                    .accessibilityLabel(a.label)
                    .accessibilityIdentifier("action.\(a.id)")
                }
            }
        }
    }
}

// MARK: - Operations on the selected object

extension Editor {
    /// A copy of the part under the playhead right after it.
    func duplicateClip() {
        guard let i = selectedClipIndex else { return }
        pushUndo()
        var copy = project.clips[i]
        copy.id = UUID()
        copy.trans = 0
        project.clips.insert(copy, at: i + 1)
        pos = offset(of: i + 1) + 0.001
        clipsChanged()
    }

    /// Splits the part at the playhead and puts a still of that frame between the halves.
    func freezeFrame(seconds: Double = 2) {
        guard let i = selectedClipIndex, !project.clips[i].isPhoto else { return }
        let c = project.clips[i]
        let local = pos - offset(of: i)
        let srcTime = c.timeMap.source(local: min(c.duration - 0.01, local))
        pause()
        runWork(WorkProgress(title: localized("Freezing the frame"))) { [weak self] _ in
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: c.url))
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            let image = try await gen.image(at: CMTime(seconds: srcTime, preferredTimescale: 600)).image
            guard let jpg = UIImage(cgImage: image).jpegData(compressionQuality: 0.92) else { throw CocoaError(.fileWriteUnknown) }
            let file = UUID().uuidString + ".jpg"
            try jpg.write(to: MediaStore.url(for: file), options: .atomic)
            await MainActor.run {
                guard let self else {
                    MediaStore.discard([file])
                    return
                }
                self.insertFreeze(file: file, size: CGSize(width: image.width, height: image.height), of: c.id,
                                  at: local, seconds: seconds)
            }
        }
    }

    /// Puts the still `file` into the part `id` at `local` seconds (one undo step).
    func insertFreeze(file: String, size: CGSize, of id: UUID, at local: Double, seconds: Double) {
        guard let i = project.clips.firstIndex(where: { $0.id == id }) else {
            MediaStore.discard([file])
            return
        }
        pushUndo()
        var still = PhotoImporter.makeClip(file: file, name: localized("Freeze frame"), size: size)
        still.duration = seconds
        still.photoMotion = 0
        still.keys = []
        // The still looks like the video around it: same frame, filter, fitting.
        still.photoFill = false
        still.cropL = project.clips[i].cropL
        still.cropT = project.clips[i].cropT
        still.cropR = project.clips[i].cropR
        still.cropB = project.clips[i].cropB
        still.filter = project.clips[i].filter
        still.filterPct = project.clips[i].filterPct
        var at = i + 1
        if local > 0.05 && local < project.clips[i].duration - 0.05 {
            let tail = project.clips[i].split(at: local)
            project.clips.insert(tail, at: i + 1)
        } else if local <= 0.05 {
            at = i
        }
        project.clips.insert(still, at: at)
        pos = offset(of: at) + 0.001
        clipsChanged()
    }

    func duplicateTrack(_ i: Int) {
        guard project.audios.indices.contains(i) else { return }
        pushUndo()
        var copy = project.audios[i]
        copy.id = UUID()
        copy.loop = false
        copy.start = min(copy.start + copy.duration, max(0, total - 0.2))
        project.audios.append(copy)
        selectedAudio = project.audios.count - 1
        clipsChanged()
    }

    /// Cuts the track at the playhead into two tracks; looping tracks are cut only inside their first pass.
    func splitTrack(_ i: Int) {
        guard project.audios.indices.contains(i) else { return }
        let a = project.audios[i]
        let local = pos - a.start
        guard local > 0.2, local < a.duration - 0.2 else {
            showToast(localized("Put the playhead inside the track, away from its edges"))
            return
        }
        pushUndo()
        let tail = project.audios[i].split(at: local)
        project.audios.insert(tail, at: i + 1)
        selectedAudio = i + 1
        clipsChanged()
    }

    func duplicateOverlay(_ i: Int) {
        guard project.overlays.indices.contains(i) else { return }
        pushUndo()
        var copy = project.overlays[i]
        copy.id = UUID()
        copy.start = min(copy.end, max(0, total - 0.2))
        copy.duration = max(0.2, min(copy.duration, total - copy.start))
        project.overlays.append(copy)
        selectedOverlay = project.overlays.count - 1
        clipsChanged()
    }

    func duplicateSticker() {
        guard let i = stickerIndex else { return }
        pushUndo()
        var copy = project.stickers[i]
        copy.id = UUID()
        // A little lower and to the right so the copy is visible.
        copy.cx = min(0.95, copy.cx + 0.05)
        copy.cy = min(0.95, copy.cy + 0.05)
        project.stickers.append(copy)
        selectedSticker = copy.id
        scheduleAutosave()
    }
}

extension AudioTrack {
    /// Cuts the track at `local` seconds from its start; this track keeps the head (one pass, no loop)
    /// and the returned new track is the tail, with the subtitles of each side.
    mutating func split(at local: Double) -> AudioTrack {
        var tail = self
        tail.id = UUID()
        tail.start = start + local
        tail.srcStart = srcStart + local
        tail.duration = duration - local
        tail.loop = false
        tail.cues = cues.filter { $0.end > local }.map { q in
            var t = q.shifted(by: -local)
            t.start = max(0, t.start)
            return t
        }
        duration = local
        loop = false
        cues = cues.filter { $0.start < local }.map { q in
            var h = q
            h.end = min(h.end, local)
            return h
        }
        return tail
    }
}
