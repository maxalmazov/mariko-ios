import AVKit
import PhotosUI
import SwiftUI

struct EditorView: View {
    @StateObject private var ed: Editor

    /// The app passes nothing; screenshot tests pass an editor with a prepared project.
    init(editor: @autoclosure @escaping () -> Editor = Editor()) {
        _ed = StateObject(wrappedValue: editor())
    }
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPicker = false
    @State private var overlayItems: [PhotosPickerItem] = []
    @State private var showOverlayPicker = false
    @State private var showProjects = false
    @State private var showSettings = false
    @State private var showExport = false
    @State private var showTimelineOptions = false
    /// The height of the panel with the tabs before it was expanded.
    @State private var usualPanelHeight: CGFloat = 0
    /// About the height of the tabs under an open panel.
    private static let tabsHeight: CGFloat = 60
    /// While the keyboard is up, the timeline and tool tabs step aside so the text field stays visible.
    @State private var keyboardUp = false
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Theme.themeKey) private var themeIndex = 0

    var body: some View {
        GeometryReader { geo in
            // The video is always the same view, so it neither starts again nor flashes when a mode changes. The other parts stay
            // alive too: what does not help now takes no room.
            let onlyPicture = ed.focus != nil
            let isAside = keyboardUp || onlyPicture || ed.sheet != nil
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    ZStack {
                        topBar.stepsAside(onlyPicture)
                        if let tool = ed.focus { focusTop(tool) }
                    }
                    .fadesWhileHeld()
                    .zIndex(1)
                    StageView(ed: ed, onPickVideo: { chooseSource(overlay: false) })
                        .padding(.horizontal, onlyPicture ? 0 : 10)
                        .padding(.bottom, onlyPicture ? 0 : 6)
                }
                // Between the short and the large screens the panel gives up a few points for the video.
                .frame(minHeight: 56 + (ed.panel != nil && !keyboardUp ? 150 : 110), maxHeight: .infinity)
                .overlay { if ed.sheet != nil { closesSmallWindow } }
                VStack(spacing: 0) {
                    controls
                    WorkspaceHandle(ed: ed)
                    TimelineView(ed: ed, foldsOtherLanes: ed.panel != nil && (isShort(geo) || ed.adjust != nil || ed.isPanelFolded),
                                 onAddClip: { chooseSource(overlay: false) })
                }
                .fadesWhileHeld()
                .stepsAside(isAside)
                let isExpanded = ed.isPanelExpanded && ed.panel != nil && !isAside
                bottomArea(maxPanelHeight: isExpanded ? geo.size.height * 0.8 - (ed.adjust == nil ? Self.tabsHeight : 0)
                                                      : geo.size.height * (keyboardUp ? 0.62 : panelShare), isExpanded: isExpanded)
                    // Before the frame: it cuts off what is higher than its view.
                    .stepsAside(onlyPicture || ed.sheet != nil)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !ed.isPanelExpanded { usualPanelHeight = $0 } }
                    // The expanded panel lies over the video and the timeline, which keep their places under it.
                    .frame(height: isExpanded && usualPanelHeight > 0 ? usualPanelHeight : nil, alignment: .bottom)
                    .background(alignment: .bottom) {
                        if isExpanded { makesPanelSmaller.frame(height: geo.size.height + 100) }
                    }
                    .zIndex(isExpanded ? 1 : 0)
                    // The panel takes its share only while the rest fits: on a small iPhone the tool tabs were pushed below the screen.
                    .layoutPriority(1)
                if let tool = ed.focus {
                    FocusBottom(ed: ed, tool: tool, maxHeight: FocusBottom.barHeight(of: tool, screen: geo))
                        .layoutPriority(1)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let content = ed.sheet {
                    SmallWindow(content: content, maxHeight: geo.size.height * 0.4) { closeSmallWindow() }
                        .id(content.id)
                        .layoutPriority(1)
                        .transition(.move(edge: .bottom))
                }
            }
            .environment(\.heldControl, ed.held)
            .environment(\.hold, { ed.held = $0 })
            .watchesTouches()
            // Also when the slider itself is gone, for example because Undo has changed the panel.
            .onReceive(TouchWatch.lifted) { if ed.held != nil { ed.held = nil } }
            .animation(ModeMotion.change, value: ed.prefs.workspace)
            .animation(ModeMotion.change, value: keyboardUp)
            .animation(ModeMotion.change, value: ed.sheet?.id)
            .background(Theme.bg.ignoresSafeArea())
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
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
        .sheet(item: $ed.pendingCuts) { CutReviewSheet(ed: ed, cuts: $0) }
        .sheet(item: Binding(get: { ed.soundIssues.map { SoundIssueList(issues: $0) } }, set: { if $0 == nil { ed.soundIssues = nil } })) {
            SoundCheckSheet(ed: ed, issues: $0.issues)
        }
        .fullScreenCover(isPresented: $showProjects) { ProjectsView(ed: ed) }
        .sheet(isPresented: $showSettings, onDismiss: { ed.startRequestedTour() }) { SettingsView(ed: ed) }
        .onChange(of: ed.tourRequested) { _, asked in if asked { showSettings = false } }
        .sheet(isPresented: $showTimelineOptions) { TimelineOptionsSheet(ed: ed) }
        .sheet(item: $ed.titleDraft) { TitleEditorWindow(ed: ed, draft: $0) }
        .sheet(isPresented: $showExport) { ExportSheet(ed: ed) }
        .sheet(item: $ed.importFailure) { ImportErrorView(failure: $0) }
        .sheet(item: $ed.exported, onDismiss: { ed.discardExport() }) { ExportResultView(video: $0) }
        .fullScreenCover(item: Binding(get: { ed.checkURL.map { CheckItem(url: $0) } },
                                       set: { if $0 == nil { ed.checkURL = nil } })) { item in
            CheckPlayerView(url: item.url) {
                try? FileManager.default.removeItem(at: item.url)
                ed.checkURL = nil
            }
        }
        .overlay { if let w = ed.work { WorkOverlay(work: w) { ed.cancelWorkByUser() } } }
        .overlay { if let s = ed.tourStep { TourCard(ed: ed, index: s) } }
        .dialog(localized("The accurate model is not downloaded"),
                isPresented: Binding(get: { ed.modelOffer != nil }, set: { if !$0 { ed.modelOffer = nil } }),
                message: localized("The built-in recognizer makes more mistakes. The accurate GigaAM model (about 225 MB) is downloaded once; after that no internet is needed."),
                actions: modelAnswers(next: ed.modelOffer))
        .dialog(localized("The export was interrupted"), isPresented: Binding(get: { ed.interruptedExport != nil }, set: { if !$0 { ed.interruptedExport = nil } }),
                message: localized("%d%% is ready. Go on from this place?", Int(((ed.interruptedExport?.progress ?? 0) * 100).rounded(.down))),
                actions: exportAnswers(job: ed.interruptedExport))
        // The app was closed while a long export was running.
        .task {
            ed.checkInterruptedExport()
            ed.offerTourIfNew()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: ed.enterBackground()
            case .active: ed.enterForeground()
            default:
                // Inactive (Control Center, a call banner): pause and save, but let work continue.
                ed.pause()
                ed.saveNow()
                ed.saveStyleNow()
            }
        }
    }

    private func modelAnswers(next: (() -> Void)?) -> [DialogAction] {
        [
            DialogAction(label: localized("Download")) { ed.downloadModel(then: next) },
            DialogAction(label: localized("Use the built-in one for now")) { next?() },
            DialogAction(label: localized("Don't ask again")) {
                ed.prefs.skipModelOffer = true
                next?()
            },
            .cancel(),
        ]
    }

    private func exportAnswers(job: ExportJob?) -> [DialogAction] {
        guard let job else { return [.cancel()] }
        return [
            DialogAction(label: localized("Continue")) { ed.resumeExport(job) },
            DialogAction(label: localized("Later"), kind: .cancel),
            DialogAction(label: localized("Delete the finished part"), kind: .danger) { ed.discardInterruptedExport() },
        ]
    }

    /// Too low for a panel and every lane together with a video worth looking at (iPhone SE).
    private func isShort(_ geo: GeometryProxy) -> Bool {
        geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom < 700
    }

    /// What is seen of the video and the timeline over the expanded panel: a tap there brings them back.
    private var makesPanelSmaller: some View {
        Color.black.opacity(0.5)
            .contentShape(Rectangle())
            .onTapGesture { ed.setPanelExpanded(false) }
            .fadesWhileHeld()
            .transition(.opacity)
            .accessibilityElement()
            .accessibilityLabel(localized("Make the panel smaller"))
            .accessibilityAddTraits(.isButton)
    }

    private var closesSmallWindow: some View {
        Color.white.opacity(0.001)
            .contentShape(Rectangle())
            .onTapGesture { closeSmallWindow() }
            .accessibilityElement()
            .accessibilityLabel(localized("Close"))
            .accessibilityAddTraits(.isButton)
    }

    private func closeSmallWindow() { ed.sheet = nil }

    private func focusTop(_ tool: FocusTool) -> some View {
        FocusTopBar(title: tool.title, onClose: tool == .arrange ? nil : { ed.closeFocus(.discard) }, canUndo: ed.canUndo, onUndo: { ed.undo() }) {
            ed.closeFocus(.keep)
        }
    }

    private var topBar: some View {
        HStack(spacing: 0) {
            Image("Logo").resizable().scaledToFit().frame(width: 30, height: 30).padding(.trailing, 8)
                .accessibilityHidden(true)
            // The project name takes what is left, in up to two lines; the buttons never move.
            PressArea {
                ed.pause()
                ed.saveNow()
                showProjects = true
            } content: {
                HStack(spacing: 4) {
                    MText(ed.project.name, bold: true)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    MIcon(name: "ic_down", size: 16, tint: Theme.text2)
                }
                .frame(maxWidth: .infinity, minHeight: Metrics.touch, alignment: .leading)
                .contentShape(Rectangle())
            }
            .layoutPriority(-1)
            .accessibilityLabel(localized("Project: %@", ed.project.name))
            .accessibilityHint(localized("Opens the list of projects"))
            .accessibilityIdentifier("editor.projects")
            // Same size and weight for every action; the accent one is the result.
            HStack(spacing: 0) {
                IconButton(icon: "ic_undo") { ed.undo() }
                    .disabled(!ed.canUndo)
                IconButton(icon: "ic_redo") { ed.redo() }
                    .disabled(!ed.canRedo)
                IconButton(icon: "ic_settings") { showSettings = true }
                IconButton(icon: "ic_download", tint: Theme.accent, label: localized("Export video")) {
                    guard !ed.project.clips.isEmpty else {
                        ed.showToast(localized("Add a video first"))
                        return
                    }
                    ed.pause()
                    showExport = true
                }
                .accessibilityIdentifier("editor.export")
            }
            .fixedSize()
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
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
                Chip(label: localized(OutputSpec.aspectLabels[ed.project.aspectIdx])) {
                    ed.sheet = ActionSheetContent(title: localized("Frame format"), actions: OutputSpec.aspectDescriptions.indices.map { i in
                        SheetAction(icon: "ic_crop", title: localized(OutputSpec.aspectDescriptions[i]), selected: i == ed.project.aspectIdx, keepsOpen: true) {
                            ed.setAspect(i)
                        }
                    })
                }
                .accessibilityLabel(localized("Frame format"))
                .accessibilityValue(localized(OutputSpec.aspectLabels[ed.project.aspectIdx]))
                .accessibilityIdentifier("editor.format")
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
                if overlay { showOverlayPicker = true } else { showPicker = true }
            },
            SheetAction(icon: "ic_list", title: localized("From files"), subtitle: localized("Any format: MP4, MOV, MKV, AVI, WebM, WMV…")) {
                #if DEBUG
                if let urls = DebugMedia.files(overlay ? .overlay : .video) {
                    ed.addVideoFiles(urls, overlay: overlay)
                    return
                }
                #endif
                FilePicker.open(VideoImporter.fileTypes, allowsMultipleSelection: true) { ed.addVideoFiles($0, overlay: overlay) }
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
        (.layers, "ic_layers", "Layers"), (.filters, "ic_filter", "Filters"),
    ]

    @ViewBuilder
    private func bottomArea(maxPanelHeight: CGFloat, isExpanded: Bool) -> some View {
        VStack(spacing: 0) {
            if let panel = ed.panel {
                PanelHost(ed: ed, panel: panel, maxHeight: maxPanelHeight, isExpanded: isExpanded, onPickVideo: { chooseSource(overlay: false) },
                          onPickOverlay: { chooseSource(overlay: true) })
            }
            // The tool tabs stay visible, except while typing and while a tool is open in the panel; the open one is marked.
            ToolTabs(items: Self.tools.map { ToolTabs<Panel>.Item(id: $0.0, icon: $0.1, label: localized($0.2)) },
                     selected: ed.openTab, compact: ed.panel != nil) { p in
                withAnimation(ModeMotion.change) { ed.toggleTool(p) }
            }
            .padding(.horizontal, 6)
            .padding(.top, 2)
            .padding(.bottom, 4)
            .background(Theme.surface.opacity(ed.panel != nil ? 1 : 0).ignoresSafeArea(edges: .bottom))
            .fadesWhileHeld()
            .stepsAside(keyboardUp || ed.adjust != nil)
        }
        .frame(maxWidth: .infinity)
        .panelLook()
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
                MText(work.title, size: TextSize.panelTitle, bold: true)
                if !work.message.isEmpty { MText(work.message, size: TextSize.secondary, color: Theme.text2) }
                if work.keepsScreenOn {
                    HStack(alignment: .top, spacing: 8) {
                        MIcon(name: "ic_video", size: 18, tint: Theme.coral)
                        MText(work.background == .keepProgress
                              ? localized("Better stay in the app: iOS stops video work in the background. If you leave, the finished part is kept and you can continue.")
                              : localized("Do not leave the app and do not lock the screen until it is done: iOS stops video work in the background."),
                              size: TextSize.secondary, color: Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .warningLook()
                }
                if let f = work.fraction {
                    ProgressView(value: min(1, max(0, f))).tint(Theme.accent)
                    MText("\(Int((f * 100).rounded()))%", size: TextSize.secondary, color: Theme.text2)
                } else {
                    ProgressView().tint(Theme.accent).frame(maxWidth: .infinity)
                }
                TextButton(label: localized("Cancel"), action: onCancel)
            }
            .padding(20)
            .frame(maxWidth: 340)
            .windowCard()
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
            WindowTitle(title: localized("Check (draft quality, as in the final video)"), onClose: onClose)
                .padding(.horizontal, Metrics.padding)
                .padding(.vertical, 6)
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
        MText("\(TimeFmt.tenths(clock.t)) / \(TimeFmt.clock(total))", size: TextSize.secondary, color: Theme.text2)
    }
}

/// After export: a preview of the file, what it is, and only the actions that work for it.
struct ExportResultView: View {
    let video: ExportedVideo
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var size: CGSize?
    @State private var duration: Double?
    @State private var bytes: Int64?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    MIcon(name: video.savedToPhotos ? "ic_check" : "ic_save", size: 22, tint: video.savedToPhotos ? Theme.accent : Theme.text2)
                    MText(video.savedToPhotos ? localized("Video saved to Photos") : localized("The video is ready"),
                          size: TextSize.screenTitle, bold: true)
                        .accessibilityAddTraits(.isHeader)
                }
                if !video.savedToPhotos {
                    MText(localized("It could not be saved to Photos (no access?). Share it or save it to Files."), size: TextSize.secondary, color: Theme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VideoPlayer(player: player)
                    .aspectRatio(aspect, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 300)
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.radius))
                    .accessibilityLabel(localized("Preview of the saved video"))
                details
                ShareLink(item: video.url) {
                    PrimaryLabel(icon: "ic_share", label: localized("Share or save to Files"), fullWidth: true)
                }
                .accessibilityIdentifier("result.share")
                if video.savedToPhotos, let photos = URL(string: "photos-redirect://"), UIApplication.shared.canOpenURL(photos) {
                    SecondaryButton(icon: "ic_video", label: localized("Open in Photos")) { UIApplication.shared.open(photos) }
                }
                SecondaryButton(icon: "ic_check", label: localized("Done")) { dismiss() }
                    .accessibilityIdentifier("result.done")
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .presentationDetents([.large])
        .presentationBackground(Theme.surface)
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .task {
            UINotificationFeedbackGenerator().notificationOccurred(video.savedToPhotos ? .success : .warning)
            await load()
        }
        .onDisappear { player?.pause() }
    }

    private var aspect: CGFloat {
        guard let s = size, s.height > 0 else { return 16 / 9 }
        return s.width / s.height
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            detail(localized("File"), video.url.lastPathComponent)
            if let s = size { detail(localized("Resolution"), "\(Int(s.width))×\(Int(s.height))") }
            if let d = duration { detail(localized("Duration"), TimeFmt.clock(d)) }
            if let b = bytes { detail(localized("Size"), VideoImporter.byteString(b)) }
        }
        .card()
    }

    private func detail(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            MText(k, size: TextSize.secondary, color: Theme.text2).frame(width: 96, alignment: .leading)
            MText(v, size: TextSize.secondary).lineLimit(2).truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        let asset = AVURLAsset(url: video.url)
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        if let t = try? await asset.loadTracks(withMediaType: .video).first,
           let (n, tr) = try? await t.load(.naturalSize, .preferredTransform) {
            let r = CGRect(origin: .zero, size: n).applying(tr)
            size = CGSize(width: abs(r.width), height: abs(r.height))
        }
        if let d = try? await asset.load(.duration).seconds, d.isFinite { duration = d }
        if let n = (try? FileManager.default.attributesOfItem(atPath: video.url.path)[.size]) as? NSNumber { bytes = n.int64Value }
    }
}

/// Sound check results as a sheet item.
struct SoundIssueList: Identifiable {
    let issues: [SoundIssue]
    var id: String { issues.map(\.id).joined(separator: ",") + "#\(issues.count)" }
}
