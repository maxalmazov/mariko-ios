import SwiftUI

/// Which picture an effect sheet changes.
enum EffectTarget: Equatable {
    case clip
    case overlay(Int)
}

extension Editor {
    func color(of target: EffectTarget) -> ColorAdjust {
        switch target {
        case .clip: return selectedClipIndex.map { project.clips[$0].color } ?? ColorAdjust()
        case .overlay(let i): return project.overlays.indices.contains(i) ? project.overlays[i].color : ColorAdjust()
        }
    }

    func mask(of target: EffectTarget) -> VideoMask {
        switch target {
        case .clip: return selectedClipIndex.map { project.clips[$0].mask } ?? VideoMask()
        case .overlay(let i): return project.overlays.indices.contains(i) ? project.overlays[i].mask : VideoMask()
        }
    }

    func setColor(_ c: ColorAdjust, of target: EffectTarget) {
        guard c != color(of: target) else { return }
        switch target {
        case .clip: updateClip { $0.color = c }
        case .overlay(let i): updateOverlay(i) { $0.color = c }
        }
    }

    /// Nothing is recorded when the mask stays the same.
    func setMask(_ m: VideoMask, of target: EffectTarget) {
        guard m != mask(of: target) else { return }
        switch target {
        case .clip: updateClip { $0.mask = m }
        case .overlay(let i): updateOverlay(i) { $0.mask = m }
        }
    }
}

/// Basic color correction: three main sliders, the rest under "More".
struct ColorControls: View {
    @ObservedObject var ed: Editor
    let target: EffectTarget
    @State private var values = ColorAdjust()
    @State private var more = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(ColorAdjust.fields.indices.prefix(more ? ColorAdjust.fields.count : 3), id: \.self) { k in
                let f = ColorAdjust.fields[k]
                SliderRow(title: localized(f.name), range: f.range, step: 0.05, value: binding(f.key),
                          format: { ($0 < 0 ? "" : "+") + TimeFmt.decimal($0, places: 2) }) { ed.setColor(values, of: target) }
                    .accessibilityLabel(localized(f.name))
            }
            Chip(label: localized("Fine-tune"), selected: more) { withAnimation { more.toggle() } }
                .accessibilityHint(localized("Temperature, tint, highlights, shadows"))
            SecondaryButton(icon: "ic_undo", label: localized("Reset")) {
                values = ColorAdjust()
                ed.setColor(values, of: target)
            }
        }
        .onAppear { values = ed.color(of: target) }
        // Undo and another part under the playhead change them too.
        .onChange(of: ed.color(of: target)) { _, now in values = now }
    }

    private func binding(_ key: WritableKeyPath<ColorAdjust, Double>) -> Binding<Double> {
        Binding(get: { values[keyPath: key] }, set: { values[keyPath: key] = $0 })
    }
}

/// The bar under the mask: its shape, then place, size, turn and edge by pages. The mask itself is moved, resized and turned
/// with fingers on the picture (`MaskHandles`).
struct MaskControls: View {
    @ObservedObject var ed: Editor
    let target: EffectTarget

    static var pages: [String] { [localized("Shape"), localized("Position"), localized("Size"), localized("Turn and edge")] }

    var body: some View {
        let m = ed.mask(of: target)
        switch m.isOn ? ed.pages.mask : 0 {
        case 0:
            ChipRow {
                ForEach(VideoMask.names.indices, id: \.self) { k in
                    Chip(label: localized(VideoMask.names[k]), selected: m.kind == k) { change { $0.kind = k } }
                }
            }
            if m.isOn {
                Chip(label: localized("Keep the outside"), selected: m.invert) { change { $0.invert.toggle() } }
            }
        case 1:
            slider(localized("Left – right"), \.cx, 0...1)
            slider(localized("Up – down"), \.cy, 0...1)
        case 2:
            if m.kind == 3 {
                MText(localized("A line has no size: change its edge."), size: TextSize.secondary, color: Theme.text2)
            } else {
                slider(localized("Width"), \.w, 0.05...1.5)
                slider(localized("Height"), \.h, 0.05...1.5)
            }
        default:
            CompactSlider(title: localized("Rotation"), range: -180...180, step: 1, value: m.rot, format: { "\(Int($0))°" }) { v in change { $0.rot = v } }
            slider(localized("Soft edge"), \.feather, 0...0.5)
        }
    }

    private func change(_ f: (inout VideoMask) -> Void) {
        var m = ed.mask(of: target)
        f(&m)
        ed.setMask(m, of: target)
    }

    private func slider(_ title: String, _ key: WritableKeyPath<VideoMask, Double>, _ range: ClosedRange<Double>) -> some View {
        CompactSlider(title: title, range: range, value: ed.mask(of: target)[keyPath: key], format: { "\(Int(($0 * 100).rounded()))%" }) { v in
            change { $0[keyPath: key] = v }
        }
    }
}

/// Shake correction of a video part.
struct StabilizeControls: View {
    @ObservedObject var ed: Editor
    @State private var strength: Double = 80

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MText(localized("Measures the shake of the part and moves the picture against it. The picture is zoomed in slightly so the edges do not show."),
                  size: TextSize.secondary, color: Theme.text2)
            SliderRow(title: localized("Strength"), range: 10...100, step: 10, value: $strength, format: { "\(Int($0))%" })
                .accessibilityLabel(localized("Stabilization strength"))
            if let i = ed.selectedClipIndex {
                let c = ed.project.clips[i]
                PrimaryButton(label: c.stabilization.isEmpty ? localized("Stabilize") : localized("Stabilize again"), fullWidth: true) {
                    ed.stabilize(strength: strength / 100)
                }
                if !c.stabilization.isEmpty {
                    MText(localized("On. Zoom: %d%%", Int((Stabilizer.path(for: c.stabilization, visible: c.cropRect.size).zoom * 100).rounded())), size: TextSize.secondary, color: Theme.text2)
                    SecondaryButton(icon: "ic_close", label: localized("Turn off"), danger: true) {
                        ed.updateClip { $0.stabilization = [] }
                    }
                }
            }
        }
        .onAppear { if let i = ed.selectedClipIndex { strength = ed.project.clips[i].stabStrength * 100 } }
    }
}
