import SwiftUI

/// What is under the picture in focus mode: the line of time where the moment matters, and the bar of the tool.
struct FocusBottom: View {
    @ObservedObject var ed: Editor
    let tool: FocusTool
    let maxHeight: CGFloat

    /// The bar takes at most a quarter of the screen, and leaves at least 60 % of it to the picture.
    static func barHeight(of tool: FocusTool, screen: GeometryProxy) -> CGFloat {
        let whole = screen.size.height + screen.safeAreaInsets.top + screen.safeAreaInsets.bottom
        let time: CGFloat = tool.showsTime ? Metrics.touch : 0
        return min(whole * 0.25, screen.size.height - FocusTopBar.height - time - whole * 0.6 - 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            timeBar
            bar
        }
        .background(Theme.bg.ignoresSafeArea())
    }

    @ViewBuilder private var bar: some View {
        switch tool {
        case .arrange:
            FocusBar(maxHeight: maxHeight) {
                MText(ed.arrangedName ?? localized("Tap an object to choose it"), color: ed.arranged == nil ? Theme.text2 : Theme.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .accessibilityIdentifier("arrange.name")
            }
        case .chromaColor(let i):
            FocusBar(hint: ed.pages.chroma == .color ? localized("Move a finger over the background and lift it on the color to remove.") : nil, maxHeight: maxHeight) {
                ChromaColorControls(ed: ed, index: i)
            }
        case .mask(let target):
            FocusBar(hint: ed.mask(of: target).isOn && ed.pages.mask == 0 ? localized("One finger moves the mask, two resize and turn it.") : nil,
                     pages: ed.mask(of: target).isOn ? MaskControls.pages : [], page: ed.pages.mask, onPage: { ed.pages.mask = $0 }, maxHeight: maxHeight) {
                MaskControls(ed: ed, target: target)
            }
        case .zoom:
            FocusBar(hint: ed.pages.zoom == 0 ? localized("Pinch the video to zoom, drag it to choose the place.") : nil,
                     pages: ZoomControls.pages, page: ed.pages.zoom, onPage: { ed.pages.zoom = $0 }, maxHeight: maxHeight) {
                ZoomControls(ed: ed)
            }
        case .frame(let target):
            FocusBar(hint: localized("Drag the corners of the frame, or move it whole. Two fingers enlarge the picture."), maxHeight: maxHeight) {
                FrameControls(ed: ed, target: target)
            }
        }
    }

    @ViewBuilder private var timeBar: some View {
        switch tool {
        case .arrange:
            line(0...max(0.1, ed.total))
        case .chromaColor(let i):
            if let o = ed.project.overlays[safe: i] { line(o.start...max(o.start + 0.1, min(o.end - 0.01, ed.total))) }
        case .zoom:
            if let i = ed.selectedClipIndex {
                let clip = ed.project.clips[i], start = ed.offset(of: i), points = clip.visibleZoomKeys
                let current = clip.zoomKeyIndex(near: ed.pos - start)
                TimeBar(clock: ed.clock, range: 0...max(0.1, ed.total), isPlaying: ed.playing,
                        marks: points.map { TimeBar.Mark(id: $0.index, time: start + $0.local, isSelected: $0.index == current) },
                        onPlay: { ed.togglePlay() }, onSeek: seek, onMark: { mark in
                    ed.pause()
                    ed.seekToZoomKey(at: mark.time - start)
                }, onMoveMark: { mark, time, isLast in
                    guard isLast else { return }
                    ed.pause()
                    ed.updateClip { $0.moveZoomKey(at: mark.id, to: time - start) }
                })
            }
        case .mask, .frame: EmptyView()
        }
    }

    private func line(_ range: ClosedRange<Double>) -> some View {
        TimeBar(clock: ed.clock, range: range, isPlaying: ed.playing, onPlay: { ed.togglePlay() }, onSeek: seek)
    }

    private func seek(_ time: Double) {
        ed.pause()
        ed.seek(to: time)
    }
}
