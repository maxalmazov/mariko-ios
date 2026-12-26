import SwiftUI
import UIKit

// What is on the screen while something is edited (docs/design.md, section 11). An open tool is either in the panel
// (adjust mode) or takes the whole screen for the picture (focus mode); everything else steps aside. The shared looks of
// the modes are in ModeComponents.swift.

/// A tool with sliders or choices: only its controls are in the panel.
enum AdjustTool: Equatable {
    case color(EffectTarget)
    case chroma(Int)
    case backdrop, stabilize, reframe, volume, speedCurve
    case videoProcessing, videoSound
    case trackVolume(Int), trackProcessing(Int), trackFades(Int), trackPoints(Int), trackDucking(Int), trackPlayback(Int), trackSubtitles(Int)
    /// Length, fit and motion of a photo part.
    case photo
    case windowLook(Int), windowMotion(Int), windowTrim(Int), windowFilters(Int), windowVolume(Int)
    case stickerLook, stickerMotion
    case titleText, titleLook, titleAppear

    var title: String {
        switch self {
        case .color: return localized("Adjust")
        case .chroma: return localized("Chroma key")
        case .backdrop: return localized("Background")
        case .stabilize: return localized("Stabilization")
        case .reframe: return localized("Follow the face")
        case .volume: return localized("Part volume")
        case .speedCurve: return localized("Speed curve")
        case .videoProcessing: return localized("Sound processing")
        case .trackProcessing: return ObjectAction.processing.name
        case .trackVolume, .windowVolume: return ObjectAction.volume.name
        case .trackFades: return ObjectAction.fades.name
        case .trackPoints: return ObjectAction.points.name
        case .trackDucking: return ObjectAction.duck.name
        case .trackPlayback: return ObjectAction.playback.name
        case .trackSubtitles: return ObjectAction.trackSubtitles.name
        case .photo: return ObjectAction.photo.name
        case .windowLook, .stickerLook, .titleLook: return ObjectAction.look.name
        case .windowMotion, .stickerMotion: return ObjectAction.motion.name
        case .windowTrim: return ObjectAction.trim.name
        case .windowFilters: return ObjectAction.filters.name
        case .titleText: return ObjectAction.text.name
        case .titleAppear: return ObjectAction.appear.name
        case .videoSound: return localized("Video sound: advanced")
        }
    }

    /// Takes the effect of the tool away, to compare the picture with and without it. Nil: there is nothing to compare.
    func withoutEffect(_ project: Project, at clip: Int?) -> Project? {
        var p = project
        switch self {
        case .color(.clip):
            guard let clip, p.clips.indices.contains(clip), !p.clips[clip].color.isNeutral else { return nil }
            p.clips[clip].color = ColorAdjust()
        case .color(.overlay(let i)):
            guard p.overlays.indices.contains(i), !p.overlays[i].color.isNeutral else { return nil }
            p.overlays[i].color = ColorAdjust()
        case .chroma(let i):
            guard p.overlays.indices.contains(i), p.overlays[i].chroma.on else { return nil }
            p.overlays[i].chroma.on = false
        case .backdrop:
            guard let clip, p.clips.indices.contains(clip), p.backdrop(of: p.clips[clip]).kind != .black else { return nil }
            p.clips[clip].backdrop = Backdrop()
        case .windowFilters(let i):
            guard p.overlays.indices.contains(i), p.overlays[i].filter != 0 else { return nil }
            p.overlays[i].filter = 0
        default:
            return nil
        }
        return p
    }
}

/// A tool that needs a finger on the picture: the picture takes the screen.
enum FocusTool: Equatable {
    /// "Arrange": everything visible at the playhead can be moved. It is not one change but many.
    case arrange
    case chromaColor(Int)
    case mask(EffectTarget)
    case zoom
    case frame(EffectTarget)

    /// Whether the line of time stands under the picture.
    var showsTime: Bool {
        switch self {
        case .arrange, .chromaColor, .zoom: return true
        case .mask, .frame: return false
        }
    }

    var title: String {
        switch self {
        case .arrange: return localized("Arrange")
        case .chromaColor: return localized("Background color")
        case .mask: return localized("Mask")
        case .zoom: return localized("Zoom the picture")
        case .frame: return localized("Frame")
        }
    }

    /// Two fingers enlarge the view; elsewhere they change the object itself.
    var enlargesView: Bool {
        switch self {
        case .chromaColor, .frame: return true
        case .arrange, .mask, .zoom: return false
        }
    }

    /// The project as the preview draws it: only the edited object is bright, other windows are not drawn.
    func seen(_ project: Project) -> Project {
        var p = project
        func hide(except shown: Int? = nil) {
            for i in p.overlays.indices where i != shown {
                p.overlays[i].alpha = 0
                p.overlays[i].keys = []
            }
        }
        switch self {
        case .arrange: break
        case .chromaColor(let i), .mask(.overlay(let i)), .frame(.overlay(let i)): hide(except: i)
        case .mask(.clip), .zoom, .frame(.clip): hide()
        }
        return p
    }
}

/// Which page of its controls a tool shows, and what is chosen on the picture but not in the project yet. Made anew each time
/// a tool opens.
struct FocusPages: Equatable {
    enum Chroma: Equatable { case color, result }

    var chroma = Chroma.color
    /// Which slider of the result is shown: tolerance, softness, tint.
    var chromaSlider = 0
    /// Where the color was taken, in fractions of the window's frame.
    var marker: CGPoint?
    var mask = 0
    var zoom = 0
    var crop = CropFrame.full
    /// Width to height to keep; 0: free.
    var cropLock = 0.0
    var cropsAllParts = false
    /// The user chose which parts are cut, so it matters even when the frame stays the same.
    var isScopeChosen = false
}

/// Whether the changes made in a mode stay.
enum ModeEnd { case keep, discard }

extension Editor {
    // MARK: Moving between modes

    func open(_ tool: AdjustTool) {
        guard adjust != tool else { return }
        if adjust != nil { closeAdjust(.keep) }
        pause()
        adjustStart = beginStep()
        withAnimation(ModeMotion.change) {
            isPanelFolded = false
            isPanelExpanded = false
            adjust = tool
        }
        announce(tool.title)
    }

    func closeAdjust(_ end: ModeEnd) {
        guard adjust != nil else { return }
        isComparing = false
        if let start = adjustStart { endStep(start, end) }
        adjustStart = nil
        withAnimation(ModeMotion.change) {
            isPanelExpanded = false
            adjust = nil
        }
        announce(nil)
    }

    func open(_ tool: FocusTool) {
        guard focus == nil else { return }
        hideKeyboard()
        pause()
        // In "Arrange" every gesture is a step of its own.
        focusStart = tool == .arrange ? nil : beginStep()
        if tool == .arrange { arranged = arrangedAtStart }
        viewZoom = ViewZoom()
        pages = FocusPages()
        prepare(tool)
        withAnimation(ModeMotion.change) {
            isPanelExpanded = false
            focus = tool
        }
        redrawPreview()
        announce(tool.title)
    }

    func closeFocus(_ end: ModeEnd) {
        guard let tool = focus else { return }
        if end == .keep, case .frame(let target) = tool { applyCrop(to: target) }
        if let start = focusStart { endStep(start, end) }
        focusStart = nil
        arranged = nil
        viewZoom = ViewZoom()
        withAnimation(ModeMotion.change) { focus = nil }
        redrawPreview()
        announce(adjust?.title)
    }

    private func prepare(_ tool: FocusTool) {
        switch tool {
        case .frame(let target):
            guard let source = cropSource(of: target) else { return }
            pages.crop = source.crop
            pages.cropsAllParts = source.parts > 1
        case .chromaColor(let i):
            // The window must be on the screen to take a color from it.
            guard let o = project.overlays[safe: i], pos < o.start || pos >= o.end else { return }
            seek(to: min(o.start + 0.05, max(o.start, o.end - 0.01)))
        case .arrange, .mask, .zoom: break
        }
    }

    /// VoiceOver goes to the new screen and says its name.
    private func announce(_ title: String?) {
        UIAccessibility.post(notification: .screenChanged, argument: title)
    }

    // MARK: Panel

    /// Opens the panel of an object touched on the video. It stays folded: the object is going to be moved, and the video must be large.
    func selectOnVideo(_ layer: LayerRef) {
        let target = layer == .subtitle ? Panel.captions : .layers
        let wasOpen = panel == target && (layer == .subtitle || openLayer != nil)
        withAnimation(ModeMotion.change) {
            if layer != .subtitle { select(layer) }
            if panel != target { panel = target }
            if !wasOpen { isPanelFolded = true }
        }
    }

    /// Opens a layer chosen on the timeline or in the list, at the normal height of the panel.
    func openLayer(_ layer: LayerRef) {
        select(layer)
        openPanel(.layers)
    }

    /// Selects a layer, or nothing: then the page of layers shows the list.
    func select(_ layer: LayerRef?) {
        guard selectedLayer != layer || isStickerLibraryOpen else { return }
        // The open tool belonged to the previous one.
        if adjust != nil { closeAdjust(.keep) }
        isStickerLibraryOpen = false
        selectedLayer = layer
    }

    /// Opens a panel at its normal height: something was chosen on the timeline or in a list.
    func openPanel(_ target: Panel) {
        if panel != target { panel = target }
        if isPanelFolded { isPanelFolded = false }
    }

    func setPanelFolded(_ folded: Bool) {
        guard panel != nil, isPanelFolded != folded else { return }
        if folded { hideKeyboard() }
        withAnimation(ModeMotion.change) {
            isPanelFolded = folded
            isPanelExpanded = false
        }
    }

    /// Lays the panel over the timeline and the video, or gives it its usual height again.
    func setPanelExpanded(_ expanded: Bool) {
        guard panel != nil, isPanelExpanded != expanded else { return }
        withAnimation(ModeMotion.change) {
            if expanded { isPanelFolded = false }
            isPanelExpanded = expanded
        }
    }

    /// Fades everything but the video while an object is moved with a finger.
    /// - Parameter layer: The object. It becomes the selected one: at once when the page of layers is closed, otherwise when the
    ///   finger is lifted, because the page and the timeline change with the selection and the video would jump under the finger.
    func setMoving(_ moving: Bool, _ layer: LayerRef? = nil) {
        let now: HeldControl? = moving ? .object : nil
        if held != now { held = now }
        if moving {
            movedLayer = layer
            if panel != .layers, focus == nil, let layer { selectedLayer = layer }
        } else if let moved = movedLayer {
            movedLayer = nil
            if focus == nil { select(moved) }
        }
    }
}

/// How the screen changes between modes: 200 ms, or at once with reduced motion.
enum ModeMotion {
    static var change: Animation? { UIAccessibility.isReduceMotionEnabled ? nil : .easeInOut(duration: 0.2) }
    static var fade: Animation? { UIAccessibility.isReduceMotionEnabled ? nil : .easeOut(duration: 0.15) }
}

/// What a finger holds. Everything else fades for that time, but keeps its place.
enum HeldControl: Equatable {
    case slider(UUID)
    case object
}

/// How much the picture is enlarged and moved, only on the screen: the project does not change.
struct ViewZoom: Equatable {
    static let range: ClosedRange<Double> = 1...8
    private(set) var scale: Double = 1
    /// How far the middle of the picture lies from the middle of the screen, in screen points.
    private(set) var offset: CGSize = .zero

    var isEnlarged: Bool { scale > 1.001 || abs(offset.width) > 0.5 || abs(offset.height) > 0.5 }

    /// Enlarged by `k` around `anchor` (from the middle of the picture area) and moved, never past the edges of the picture.
    func changed(by k: Double, around anchor: CGPoint, moved: CGSize = .zero, picture: CGSize, area: CGSize) -> ViewZoom {
        var z = self
        z.scale = min(Self.range.upperBound, max(Self.range.lowerBound, scale * k))
        let f = CGFloat(z.scale / scale)
        // The point under the fingers stays under them.
        let x = anchor.x - (anchor.x - offset.width) * f + moved.width
        let y = anchor.y - (anchor.y - offset.height) * f + moved.height
        let spareX = max(0, (picture.width * CGFloat(z.scale) - area.width) / 2)
        let spareY = max(0, (picture.height * CGFloat(z.scale) - area.height) / 2)
        z.offset = CGSize(width: min(spareX, max(-spareX, x)), height: min(spareY, max(-spareY, y)))
        return z
    }

    /// Shows a part of the picture (fractions of it) as large as it fits.
    static func showing(_ part: CGRect, of picture: CGSize, in area: CGSize) -> ViewZoom {
        let w = max(1, part.width * picture.width), h = max(1, part.height * picture.height)
        let k = Double(min(area.width / w, area.height / h)) * 0.9
        var z = ViewZoom()
        z.scale = min(range.upperBound, max(range.lowerBound, k))
        let s = CGFloat(z.scale)
        z.offset = CGSize(width: (0.5 - part.midX) * picture.width * s, height: (0.5 - part.midY) * picture.height * s)
        return z
    }

    /// The place of the picture (fractions from its corner) under a point measured from the middle of the area.
    func place(of point: CGPoint, picture: CGSize) -> CGPoint {
        CGPoint(x: (point.x - offset.width) / CGFloat(scale) / max(1, picture.width) + 0.5,
                y: (point.y - offset.height) / CGFloat(scale) / max(1, picture.height) + 0.5)
    }

    /// Where a place of the picture is, from the middle of the area.
    func point(of place: CGPoint, picture: CGSize) -> CGPoint {
        CGPoint(x: (place.x - 0.5) * picture.width * CGFloat(scale) + offset.width,
                y: (place.y - 0.5) * picture.height * CGFloat(scale) + offset.height)
    }
}
