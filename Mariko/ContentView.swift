import SwiftUI
import AVKit
import PhotosUI

@MainActor
final class EditorViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle, loading, transcribing(Double), burning, done, failed(String)
    }

    @Published var videoURL: URL?
    @Published var player: AVPlayer?
    @Published var cues: [SubtitleCue] = []
    @Published var phase: Phase = .idle
    @Published var resultURL: URL?
    @Published var resultPlayer: AVPlayer?
    @Published var localeID = "ru-RU"

    var isBusy: Bool {
        switch phase {
        case .loading, .transcribing, .burning: return true
        default: return false
        }
    }

    func load(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        phase = .loading
        cues = []
        resultURL = nil
        resultPlayer = nil
        do {
            guard let video = try await item.loadTransferable(type: PickedVideo.self) else {
                throw SubtitleError.noVideoTrack
            }
            videoURL = video.url
            player = AVPlayer(url: video.url)
            phase = .idle
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func transcribe() async {
        guard let videoURL else { return }
        player?.pause()
        phase = .transcribing(0)
        do {
            let words = try await VideoTranscriber.transcribe(
                videoURL: videoURL,
                locale: Locale(identifier: localeID)
            ) { progress in
                Task { @MainActor in
                    if case .transcribing = self.phase { self.phase = .transcribing(progress) }
                }
            }
            guard !words.isEmpty else { throw SubtitleError.nothingRecognized }
            cues = SubtitleBuilder.makeCues(from: words)
            phase = .idle
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func burnAndSave() async {
        guard let videoURL else { return }
        player?.pause()
        phase = .burning
        do {
            let visible = cues.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let output = try await SubtitleBurner.burn(videoURL: videoURL, cues: visible)
            try await PhotoSaver.save(videoAt: output)
            resultURL = output
            resultPlayer = AVPlayer(url: output)
            phase = .done
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}

struct ContentView: View {
    @StateObject private var vm = EditorViewModel()
    @State private var pickerItem: PhotosPickerItem?

    private let languages = [
        ("ru-RU", "Russian"),
        ("en-US", "English"),
        ("uk-UA", "Ukrainian"),
        ("de-DE", "German")
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PhotosPicker(selection: $pickerItem, matching: .videos) {
                        Label(pickTitle, systemImage: "video.badge.plus")
                    }
                    .disabled(vm.isBusy)

                    if let player = vm.player {
                        VideoPlayer(player: player)
                            .frame(height: 240)
                            .listRowInsets(EdgeInsets())
                    }
                }

                if vm.videoURL != nil {
                    Section("Recognition") {
                        Picker("Speech Language", selection: $vm.localeID) {
                            ForEach(languages, id: \.0) { Text(LocalizedStringKey($0.1)).tag($0.0) }
                        }
                        Button {
                            Task { await vm.transcribe() }
                        } label: {
                            Label("Recognize Speech", systemImage: "waveform")
                        }
                        .disabled(vm.isBusy)
                    }
                }

                if !vm.cues.isEmpty {
                    Section {
                        ForEach($vm.cues) { $cue in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(cue.start.timecode) – \(cue.end.timecode)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                TextField("Text", text: $cue.text, axis: .vertical)
                            }
                        }
                        .onDelete { vm.cues.remove(atOffsets: $0) }
                    } header: {
                        Text("Subtitles (\(vm.cues.count)) — edit, or swipe to delete")
                    }

                    Section {
                        Button {
                            Task { await vm.burnAndSave() }
                        } label: {
                            Label("Burn In and Save to Photos", systemImage: "captions.bubble")
                        }
                        .disabled(vm.isBusy)
                    }
                }

                statusSection

                if let url = vm.resultURL, let resultPlayer = vm.resultPlayer {
                    Section("Result") {
                        VideoPlayer(player: resultPlayer)
                            .frame(height: 240)
                            .listRowInsets(EdgeInsets())
                        ShareLink(item: url) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .navigationTitle("Mariko")
            .onChange(of: pickerItem) { _, item in
                Task { await vm.load(item) }
            }
        }
    }

    private var pickTitle: LocalizedStringKey {
        vm.videoURL == nil ? "Choose Video" : "Choose Another Video"
    }

    @ViewBuilder
    private var statusSection: some View {
        switch vm.phase {
        case .idle:
            EmptyView()
        case .loading:
            Section { ProgressView("Loading video…") }
        case .transcribing(let progress):
            Section { ProgressView("Recognizing speech…", value: progress) }
        case .burning:
            Section { ProgressView("Burning in subtitles…") }
        case .done:
            Section {
                Label("Video saved to Photos", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        case .failed(let message):
            Section {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
        }
    }
}
