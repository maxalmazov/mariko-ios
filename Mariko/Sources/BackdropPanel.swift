import SwiftUI

extension Editor {
    /// The background of the part under the playhead.
    var currentBackdrop: Backdrop {
        guard let i = selectedClipIndex else { return project.backdrop }
        return project.backdrop(of: project.clips[i])
    }

    /// One undo step; setting what is already there adds none.
    /// - Parameter onlyPart: the part under the playhead gets its own background; otherwise all parts without their own
    ///   change, and this one follows the project again.
    func setBackdrop(_ backdrop: Backdrop, onlyPart: Bool) {
        var content = EditableContent(of: project)
        if let i = selectedClipIndex { content.clips[i].backdrop = onlyPart ? backdrop : nil }
        if !onlyPart { content.backdrop = backdrop }
        guard content != EditableContent(of: project) else { return }
        pushUndo()
        content.apply(to: &project)
        clipsChanged()
    }

    /// Gives the part its own background, at first the same one, or takes it away.
    func setOwnBackdrop(_ isOwn: Bool) {
        updateClip { $0.backdrop = isOwn ? $0.backdrop ?? self.project.backdrop : nil }
    }
}

/// What is behind the picture where it does not fill the frame.
struct BackdropSheet: View {
    @ObservedObject var ed: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var backdrop = Backdrop()

    private var isOwn: Bool { ed.selectedClipIndex.map { ed.project.clips[$0].backdrop != nil } ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    MText(localized("Background"), size: 18, bold: true)
                    Spacer()
                    IconButton(icon: "ic_close", label: localized("Close")) { dismiss() }
                }
                MText(localized("Seen where the picture does not fill the frame and where a mask cuts it away."), size: 12, color: Theme.text2)
                HStack(spacing: 8) {
                    ForEach(Backdrop.Kind.allCases, id: \.self) { kind in
                        Chip(label: localized(kind.name), selected: backdrop.kind == kind, size: 14, height: Metrics.touch) {
                            backdrop.kind = kind
                            save()
                        }
                    }
                }
                if backdrop.kind == .blur {
                    SliderRow(title: localized("Blur strength"), range: 0...1, step: 0.05, value: $backdrop.strength,
                              format: { "\(Int(($0 * 100).rounded()))%" }) { save() }
                        .accessibilityLabel(localized("Blur strength"))
                }
                if backdrop.kind == .color {
                    Swatches(selected: backdrop.color) { backdrop.color = $0 }
                }
                SwitchRow(title: localized("Only for this part"), subtitle: localized("Other parts keep the background of the project"),
                          isOn: Binding(get: { isOwn }, set: { v in
                              save()
                              ed.setOwnBackdrop(v)
                              backdrop = ed.currentBackdrop
                          }))
            }
            .padding(18)
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.height(340), .medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .onAppear { backdrop = ed.currentBackdrop }
        .onDisappear { save() }
        // The color picker reports every movement of the finger: only the color it stops at becomes an undo step.
        .task(id: backdrop.color) {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { save() }
        }
        // Undo and another part under the playhead change it too.
        .onChange(of: ed.currentBackdrop) { _, now in backdrop = now }
    }

    private func save() {
        guard backdrop != ed.currentBackdrop else { return }
        ed.setBackdrop(backdrop, onlyPart: isOwn)
    }
}
