import SwiftUI

/// Keys of the motion of a window or a sticker at the playhead.
struct MotionKeyTiles: View {
    let hasKey: Bool
    let hasMotion: Bool
    let onSet: () -> Void
    let onRemove: () -> Void
    let onClear: () -> Void

    var body: some View {
        ActionGrid(actions: [
            ContextAction(id: "setkey", icon: "ic_add", label: localized(hasKey ? "Update key" : "Key here"), perform: onSet),
            ContextAction(id: "removekey", icon: "ic_close", label: localized("Remove key"), danger: true, enabled: hasKey, perform: onRemove),
            ContextAction(id: "clearkeys", icon: "ic_delete", label: localized("Remove motion"), danger: true, enabled: hasMotion, perform: onClear),
        ])
    }
}

/// Ready-made motions; `onPick` gets the number for `Motion.preset`.
struct MotionPresetTiles: View {
    let onPick: (Int) -> Void
    private static let presets = [("ic_forward", "Fly in from the left"), ("ic_back", "Fly in from the right"), ("ic_up", "Float up"),
                                  ("ic_add", "Zoom in"), ("ic_record", "Blink")]

    var body: some View {
        ActionGrid(actions: Self.presets.indices.map { k in
            ContextAction(id: "motion\(k)", icon: Self.presets[k].0, label: localized(Self.presets[k].1)) { onPick(k) }
        })
    }
}
