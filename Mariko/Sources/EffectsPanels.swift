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
struct ColorSheet: View {
    @ObservedObject var ed: Editor
    let target: EffectTarget
    @Environment(\.dismiss) private var dismiss
    @State private var values = ColorAdjust()
    @State private var more = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    MText(localized("Color"), size: 18, bold: true)
                    Spacer()
                    IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
                }
                ForEach(ColorAdjust.fields.indices.prefix(more ? ColorAdjust.fields.count : 3), id: \.self) { k in
                    let f = ColorAdjust.fields[k]
                    SliderRow(title: localized(f.name), range: f.range, step: 0.05, value: binding(f.key),
                              format: { String(format: "%+.2f", $0) }) { ed.setColor(values, of: target) }
                        .accessibilityLabel(localized(f.name))
                }
                Button { withAnimation { more.toggle() } } label: {
                    MText((more ? "▾ " : "▸ ") + localized("Temperature, tint, highlights, shadows"), size: 13, color: Theme.accent, bold: true)
                        .frame(minHeight: 44)
                }
                ActionChip(icon: "ic_undo", label: localized("Reset")) {
                    values = ColorAdjust()
                    ed.setColor(values, of: target)
                }
            }
            .padding(18)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .onAppear { values = ed.color(of: target) }
    }

    private func binding(_ key: WritableKeyPath<ColorAdjust, Double>) -> Binding<Double> {
        Binding(get: { values[keyPath: key] }, set: { values[keyPath: key] = $0 })
    }
}

/// Mask: shape first, then position, size, rotation, soft edge. While it is open the mask can also be
/// moved, resized and turned with fingers on the video (`MaskHandles`).
struct MaskSheet: View {
    @ObservedObject var ed: Editor
    let target: EffectTarget
    @Environment(\.dismiss) private var dismiss
    @State private var m = VideoMask()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    MText(localized("Mask"), size: 18, bold: true)
                    Spacer()
                    IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(VideoMask.names.indices, id: \.self) { k in
                            Chip(label: localized(VideoMask.names[k]), selected: m.kind == k) {
                                m.kind = k
                                ed.setMask(m, of: target)
                            }
                        }
                    }
                }
                if m.isOn {
                    MText(localized("Move the mask with a finger on the video; resize and turn it with two fingers."), size: 12, color: Theme.text2)
                    slider(localized("Left – right"), \.cx, 0...1)
                    slider(localized("Up – down"), \.cy, 0...1)
                    if m.kind != 3 {
                        slider(localized("Width"), \.w, 0.05...1.5)
                        slider(localized("Height"), \.h, 0.05...1.5)
                    }
                    SliderRow(title: localized("Rotation"), range: -180...180, step: 1, value: $m.rot, format: { "\(Int($0))°" }) {
                        ed.setMask(m, of: target)
                    }
                    slider(localized("Soft edge"), \.feather, 0...0.5)
                    SwitchRow(title: localized("Invert"), subtitle: localized("Keep the outside instead"),
                              isOn: Binding(get: { m.invert }, set: { m.invert = $0; ed.setMask(m, of: target) }))
                }
            }
            .padding(18)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        // Low enough to leave the video above it free for fingers.
        .presentationDetents([Self.low, .medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .onAppear {
            m = ed.mask(of: target)
            ed.maskTarget = target
        }
        .onDisappear { ed.maskTarget = nil }
        // Fingers on the video and Undo change the mask too.
        .onChange(of: ed.mask(of: target)) { _, now in m = now }
    }

    private static let low = PresentationDetent.height(300)

    private func slider(_ title: String, _ key: WritableKeyPath<VideoMask, Double>, _ range: ClosedRange<Double>) -> some View {
        SliderRow(title: title, range: range, step: 0.01, value: Binding(get: { m[keyPath: key] }, set: { m[keyPath: key] = $0 }),
                  format: { "\(Int(($0 * 100).rounded()))%" }) { ed.setMask(m, of: target) }
            .accessibilityLabel(title)
    }
}

/// Green screen removal of a window.
struct ChromaSheet: View {
    @ObservedObject var ed: Editor
    let index: Int
    @Environment(\.dismiss) private var dismiss
    @State private var k = ChromaKey()

    private static let colors: [(String, Double)] = [("Green", 120), ("Blue", 230)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    MText(localized("Chroma key"), size: 18, bold: true)
                    Spacer()
                    IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
                }
                SwitchRow(title: localized("Remove the background color"), subtitle: localized("For videos shot on a green or blue screen"),
                          isOn: Binding(get: { k.on }, set: { k.on = $0; save() }))
                if k.on {
                    HStack(spacing: 8) {
                        ForEach(Self.colors.indices, id: \.self) { c in
                            Chip(label: localized(Self.colors[c].0), selected: abs(k.hue - Self.colors[c].1) < 1) {
                                k.hue = Self.colors[c].1
                                save()
                            }
                        }
                    }
                    SliderRow(title: localized("Color hue"), range: 0...359, step: 1, value: $k.hue, format: { "\(Int($0))°" }) { save() }
                    SliderRow(title: localized("Tolerance"), range: 0.02...0.6, step: 0.01, value: $k.tolerance,
                              format: { "\(Int(($0 * 100).rounded()))%" }) { save() }
                    SliderRow(title: localized("Edge softness"), range: 0...0.4, step: 0.01, value: $k.softness,
                              format: { "\(Int(($0 * 100).rounded()))%" }) { save() }
                }
            }
            .padding(18)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .onAppear { if ed.project.overlays.indices.contains(index) { k = ed.project.overlays[index].chroma } }
    }

    private func save() {
        let v = k
        ed.updateOverlay(index) { $0.chroma = v }
    }
}

/// Shake correction of a video part.
struct StabilizeSheet: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var strength: Double = 80

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                MText(localized("Stabilization"), size: 18, bold: true)
                Spacer()
                IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
            }
            MText(localized("Measures the shake of the part and moves the picture against it. The picture is zoomed in slightly so the edges do not show."),
                  size: 12, color: Theme.text2)
            SliderRow(title: localized("Strength"), range: 10...100, step: 10, value: $strength, format: { "\(Int($0))%" })
                .accessibilityLabel(localized("Stabilization strength"))
            if let i = ed.selectedClipIndex {
                let c = ed.project.clips[i]
                PrimaryButton(label: c.stabilization.isEmpty ? localized("Stabilize") : localized("Stabilize again"), fullWidth: true) {
                    ed.stabilize(strength: strength / 100)
                    dismiss()
                }
                if !c.stabilization.isEmpty {
                    MText(localized("On. Zoom: %d%%", Int((Stabilizer.path(for: c.stabilization, visible: c.cropRect.size).zoom * 100).rounded())), size: 12, color: Theme.text2)
                    ActionChip(icon: "ic_close", label: localized("Turn off"), danger: true) {
                        ed.updateClip { $0.stabilization = [] }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium])
        .onAppear { if let i = ed.selectedClipIndex { strength = ed.project.clips[i].stabStrength * 100 } }
    }
}
