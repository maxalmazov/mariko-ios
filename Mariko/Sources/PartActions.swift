import SwiftUI

/// Everything that can be done with the part under the playhead.
enum PartAction: String, CaseIterable, Sendable {
    case split, speed, volume, frame, filters, duplicate, delete
    case color, mask, stabilize, reframe, zoom, backdrop
    case pauses, fillers, transcript, soundCheck
    case left, right, freeze, transition
}

/// Where the actions of a part are shown: the most used ones in the panel, the rest under three dots, in groups
/// by what they change. The Android version uses the same layout (docs/ease-of-use.md).
enum PartActionLayout {
    enum Group: CaseIterable, Sendable {
        case picture, speech, order

        var title: String {
            switch self {
            case .picture: return localized("Picture")
            case .speech: return localized("Speech")
            case .order: return localized("Order")
            }
        }
    }

    /// Actions always visible in the panel (three dots follow them). A photo has its own settings below
    /// instead of speed and volume.
    static func main(isPhoto: Bool) -> [PartAction] {
        isPhoto ? [.split, .frame, .filters, .duplicate, .delete]
            : [.split, .speed, .volume, .frame, .filters, .duplicate, .delete]
    }

    static func more(isPhoto: Bool) -> [(group: Group, actions: [PartAction])] {
        if isPhoto {
            // A photo has its own motion, no shake, no speech and is already a still.
            return [(.picture, [.color, .mask, .backdrop]), (.order, [.left, .right, .transition])]
        }
        return [(.picture, [.zoom, .color, .mask, .stabilize, .reframe, .backdrop]),
                (.speech, [.pauses, .fillers, .transcript, .soundCheck]),
                (.order, [.left, .right, .freeze, .transition])]
    }

    /// Every action a part offers, wherever it is shown.
    static func all(isPhoto: Bool) -> [PartAction] { main(isPhoto: isPhoto) + more(isPhoto: isPhoto).flatMap(\.actions) }
}

/// The less used actions, in titled groups. An action runs after the sheet is gone, because many of them
/// open a sheet of their own.
struct MoreActionsSheet: View {
    let groups: [(title: String, actions: [ContextAction])]
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                WindowTitle(title: localized("Other actions"), onClose: { dismiss() })
                ForEach(groups.indices, id: \.self) { g in
                    ToolGroup(title: groups[g].title, actions: groups[g].actions.map(closing))
                }
            }
            .padding(Metrics.padding)
        }
        .background(Theme.surface.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.surface)
        .presentationDragIndicator(.visible)
        .runsWhenClosed(chosen)
    }

    private func closing(_ a: ContextAction) -> ContextAction {
        ContextAction(id: a.id, icon: a.icon, label: a.label, danger: a.danger, enabled: a.enabled) {
            chosen = a.perform
            dismiss()
        }
    }
}
