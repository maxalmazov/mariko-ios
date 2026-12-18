import AVKit
import PhotosUI
import SwiftUI

struct EditorView: View {
    @StateObject private var ed = Editor()
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPicker = false
    @State private var overlayItems: [PhotosPickerItem] = []
    @State private var showOverlayPicker = false
    @State private var showProjects = false
    @State private var showSettings = false
    @State private var showExport = false
    @State private var showFiles = false
    @State private var filesForOverlay = false
    @State private var showTimelineOptions = false
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Theme.themeKey) private var themeIndex = 0

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                topBar
                StageView(ed: ed, onPickVideo: { chooseSource(overlay: false) })
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                    .frame(minHeight: 110, maxHeight: .infinity)
                controls
                WorkspaceHandle(ed: ed)
                TimelineView(ed: ed, onAddClip: { chooseSource(overlay: false) })
                bottomArea(maxPanelHeight: geo.size.height * panelShare)
            }
            .animation(.easeInOut(duration: 0.25), value: ed.prefs.workspace)
            .background(Theme.bg.ignoresSafeArea())
        }
        // A new theme redraws the whole interface.
        .id(themeIndex)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .photosPicker(isPresented: $showPicker, selection: $pickerItems, maxSelectionCount: 20,
                      matching: .videos, preferredItemEncoding: .current)
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            ed.addVideos(items)
            pickerItems = []
        }
        .photosPicker(isPresented: $showOverlayPicker, selection: $overlayItems, maxSelectionCount: 5,
                      matching: .videos, preferredItemEncoding: .current)
        .onChange(of: overlayItems) { _, items in
            guard !items.isEmpty else { return }
            ed.addOverlays(items)
            overlayItems = []
        }
        .alert(ed.pendingCuts.map { p in p.pauses ? localized("Cut %d pauses?", p.count) : localized("Cut %d pieces?", p.count) } ?? "",
               isPresented: Binding(get: { ed.pendingCuts != nil }, set: { if !$0 { ed.pendingCuts = nil } })) {
            Button(localized("Cut"), role: .destructive) { if let p = ed.pendingCuts { ed.applyCuts(p) } }
            Button(localized("No need"), role: .cancel) { ed.pendingCuts = nil }
        } message: {
            if let p = ed.pendingCuts {
                Text(verbatim: localized("%@ s of %@ will go away (%d%%). Sound and subtitles move by themselves; music, voice and windows are pulled together too.",
                                 String(format: "%.1f", p.seconds).replacingOccurrences(of: ".", with: ","), TimeFmt.clock(ed.total),
                                 Int((p.seconds * 100 / max(0.1, ed.total)).rounded())))
            }
        }
        .fullScreenCover(isPresented: $showProjects) { ProjectsView(ed: ed) }
        .sheet(isPresented: $showSettings) { SettingsView(ed: ed) }
        .sheet(isPresented: $showTimelineOptions) { TimelineOptionsSheet(ed: ed) }
        .sheet(isPresented: $showExport) { ExportSheet(ed: ed) }
        .sheet(item: $ed.sheet) { ActionSheetView(content: $0) }
        .sheet(item: $ed.importFailure) { ImportErrorView(failure: $0) }
        .sheet(item: $ed.exported, onDismiss: { ed.discardExport() }) { ExportResultView(video: $0) }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: VideoImporter.fileTypes, allowsMultipleSelection: true) { r in
            if case .success(let urls) = r, !urls.isEmpty { ed.addVideoFiles(urls, overlay: filesForOverlay) }
        }
        .fullScreenCover(item: Binding(get: { ed.checkURL.map { CheckItem(url: $0) } },
                                       set: { if $0 == nil { ed.checkURL = nil } })) { item in
            CheckPlayerView(url: item.url) {
                try? FileManager.default.removeItem(at: item.url)
                ed.checkURL = nil
            }
        }
        .overlay { if let w = ed.work { WorkOverlay(work: w) { ed.cancelWork() } } }
        .overlay(alignment: .bottom) {
            if let t = ed.toast {
                MText(t, size: 14)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(Theme.surface2))
                    .padding(.bottom, 120)
                    .padding(.horizontal, 24)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: ed.toast)
        .alert(localized("The accurate model is not downloaded"), isPresented: Binding(get: { ed.modelOffer != nil }, set: { if !$0 { ed.modelOffer = nil } })) {
            Button(localized("Download")) {
                let next = ed.modelOffer
                ed.modelOffer = nil
                ed.downloadModel(then: next)
            }
            Button(localized("Use the built-in one for now")) {
                let next = ed.modelOffer
                ed.modelOffer = nil
                next?()
            }
            Button(localized("Don't ask again")) {
                let next = ed.modelOffer
                ed.modelOffer = nil
                ed.prefs.skipModelOffer = true
                next?()
            }
            Button(localized("Cancel"), role: .cancel) { ed.modelOffer = nil }
        } message: {
            Text(verbatim: localized("The built-in recognizer makes more mistakes. The accurate GigaAM model (about 225 MB) is downloaded once; after that no internet is needed."))
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: ed.enterBackground()
            case .active: ed.enterForeground()
            default:
                // Inactive (Control Center, a call banner): pause and save, but let work continue.
                ed.pause()
                ed.saveNow()
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 0) {
            Image("Logo").resizable().scaledToFit().frame(width: 34, height: 34).padding(.trailing, 8)
            Button {
                ed.pause()
                ed.saveNow()
                showProjects = true
            } label: {
                Text(verbatim: ed.project.name + " ▾")
                    .font(AppFont.brand(17))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.vertical, 10)
                    .padding(.trailing, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            IconButton(icon: "ic_undo", tint: ed.canUndo ? Theme.text : Theme.text2.opacity(0.4)) { ed.undo() }
                .disabled(!ed.canUndo)
            IconButton(icon: "ic_undo", tint: ed.canRedo ? Theme.text : Theme.text2.opacity(0.4), label: localized("Redo")) { ed.redo() }
                .scaleEffect(x: -1, y: 1)
                .disabled(!ed.canRedo)
            IconButton(icon: "ic_video", tint: Theme.accent) { ed.checkResult() }
            IconButton(icon: "ic_settings") { showSettings = true }
            PrimaryButton(label: localized("Export")) {
                guard !ed.project.clips.isEmpty else {
                    ed.showToast(localized("Add a video first"))
                    return
                }
                ed.pause()
                showExport = true
            }
            .padding(.leading, 4)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 56)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            TimeLabel(clock: ed.clock, total: ed.total)
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
            IconButton(icon: ed.playing ? "ic_pause" : "ic_play", label: ed.playing ? localized("Pause") : localized("Play")) { ed.togglePlay() }
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                IconButton(icon: "ic_list", label: localized("Timeline view")) { showTimelineOptions = true }
                Chip(label: localized("Format: %@", localized(OutputSpec.aspectLabels[ed.project.aspectIdx])), size: 13, height: 32) {
                    ed.sheet = ActionSheetContent(title: localized("Frame format"), actions: OutputSpec.aspectDescriptions.indices.map { i in
                        SheetAction(icon: "ic_crop", title: localized(OutputSpec.aspectDescriptions[i]), selected: i == ed.project.aspectIdx) {
                            ed.setAspect(i)
                        }
                    })
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(height: 46)
    }

    /// "Gallery" or "Files": rare formats (AVI, MKV, WMV…) usually live in Files.
    private func chooseSource(overlay: Bool) {
        ed.sheet = ActionSheetContent(title: overlay ? localized("Video over the main one") : localized("Add video"), actions: [
            SheetAction(icon: "ic_video", title: localized("From the gallery"), subtitle: localized("Photos and videos on the phone")) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    if overlay { showOverlayPicker = true } else { showPicker = true }
                }
            },
            SheetAction(icon: "ic_list", title: localized("From files"), subtitle: localized("Any format: MP4, MOV, MKV, AVI, WebM, WMV…")) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    filesForOverlay = overlay
                    showFiles = true
                }
            },
        ])
    }

    /// Share of the screen the bottom panel may take: more when the timeline is compact.
    private var panelShare: CGFloat {
        switch ed.prefs.workspace {
        case .compact: return 0.46
        case .normal: return 0.38
        case .expanded: return 0.28
        }
    }

    private static let tools: [(Panel, String, String)] = [
        (.video, "ic_video", "Video"), (.captions, "ic_text", "Subtitles"), (.sound, "ic_music", "Sound"),
        (.overlay, "ic_overlay", "Overlay"), (.stickers, "ic_sticker", "Stickers"), (.titles, "ic_style", "Text"),
        (.filters, "ic_filter", "Filters"),
    ]

    @ViewBuilder
    private func bottomArea(maxPanelHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            if let panel = ed.panel {
                PanelHost(ed: ed, panel: panel, maxHeight: maxPanelHeight, onPickVideo: { chooseSource(overlay: false) },
                          onPickOverlay: { chooseSource(overlay: true) })
            }
            // The tool tabs stay visible; the open one is marked.
            HStack(spacing: 2) {
                ForEach(Self.tools.indices, id: \.self) { k in
                    let tool = Self.tools[k]
                    let open: Panel? = ed.panel == .style ? .captions : ed.panel
                    ToolItem(icon: tool.1, label: localized(tool.2), selected: open == tool.0, compact: ed.panel != nil) {
                        ed.toggleTool(tool.0)
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
                .fill(Theme.surface)
                .ignoresSafeArea(edges: .bottom)
        )
    }
}

private struct CheckItem: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// Modal progress card for long work, with a cancel button.
struct WorkOverlay: View {
    let work: WorkProgress
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                MText(work.title, size: 17, bold: true)
                if !work.message.isEmpty { MText(work.message, size: 13, color: Theme.text2) }
                if work.keepsScreenOn {
                    HStack(alignment: .top, spacing: 8) {
                        MIcon(name: "ic_video", size: 18, tint: Theme.coral)
                        MText(localized("Do not leave the app and do not lock the screen until it is done: iOS stops video work in the background."),
                              size: 12, color: Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.coral.opacity(0.15)))
                }
                if let f = work.fraction {
                    ProgressView(value: min(1, max(0, f))).tint(Theme.accent)
                    MText("\(Int((f * 100).rounded()))%", size: 13, color: Theme.text2)
                } else {
                    ProgressView().tint(Theme.accent).frame(maxWidth: .infinity)
                }
                HStack {
                    Spacer()
                    Button(action: onCancel) {
                        MText(localized("Cancel"), size: 15, color: Theme.accent, bold: true)
                            .frame(minHeight: 44)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 340)
            .background(RoundedRectangle(cornerRadius: 24).fill(Theme.surface))
            .padding(24)
        }
    }
}

/// Draft render playback ("Check").
struct CheckPlayerView: View {
    let url: URL
    let onClose: () -> Void
    @State private var player: AVPlayer?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                IconButton(icon: "ic_close") { onClose() }
                MText(localized("Check (draft quality, as in the final video)"), size: 15, bold: true)
                Spacer()
            }
            .padding(.horizontal, 4)
            .frame(height: 56)
            VideoPlayer(player: player)
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear {
            let p = AVPlayer(url: url)
            player = p
            p.play()
        }
        .onDisappear { player?.pause() }
    }
}

/// Current time / length, following the playhead live.
struct TimeLabel: View {
    @ObservedObject var clock: Clock
    let total: Double

    var body: some View {
        MText("\(TimeFmt.tenths(clock.t)) / \(TimeFmt.clock(total))", size: 13, color: Theme.text2)
    }
}

/// After export: the video is in Photos; it can also be shared or saved to Files.
struct ExportResultView: View {
    let video: ExportedVideo
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MText(video.savedToPhotos ? localized("Video saved to Photos") : localized("The video is ready"), size: 20, bold: true)
            if !video.savedToPhotos {
                MText(localized("It could not be saved to Photos (no access?). Share it or save it to Files."), size: 13, color: Theme.text2)
            }
            ShareLink(item: video.url) {
                HStack(spacing: 10) {
                    MIcon(name: "ic_export", size: 22, tint: Theme.onAccent)
                    MText(localized("Share or save to Files"), size: 16, color: Theme.onAccent, bold: true)
                }
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(RoundedRectangle(cornerRadius: 26).fill(Theme.accent))
            }
            Chip(label: localized("Done")) { dismiss() }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .presentationDetents([.height(260)])
        .presentationBackground(Theme.surface)
        .preferredColorScheme(.dark)
    }
}
