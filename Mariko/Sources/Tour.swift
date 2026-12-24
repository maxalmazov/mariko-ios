import SwiftUI

/// The short introduction for new users: the way from a video to a saved result in five steps.
enum Tour {
    struct Step: Equatable {
        let icon: String
        let title: String
        let text: String
    }

    static var steps: [Step] {
        [
            Step(icon: "ic_add", title: localized("Add a video"),
                 text: localized("Press the pink button on the empty screen, or \"Video\" → \"Add video\". Photos and rare formats work too.")),
            Step(icon: "ic_text", title: localized("Create subtitles"),
                 text: localized("\"Subtitles\" → \"Create subtitles from speech\". The words are recognized right on the phone; tap a line to correct it.")),
            Step(icon: "ic_cut", title: localized("Cut the pauses"),
                 text: localized("\"Video\" → three dots → \"Cut pauses\". You see every place and choose what goes; everything can be undone.")),
            Step(icon: "ic_style", title: localized("Choose a style"),
                 text: localized("\"Subtitles\" → \"Style\": a template sets the font, the colors and the highlighted word at once.")),
            Step(icon: "ic_download", title: localized("Save the video"),
                 text: localized("The pink arrow at the top right. Before saving you can make a quick check in 480p.")),
        ]
    }

    /// Only for people who start from nothing: never over an open project, never for those who already have some.
    static func isOffered(seen: Bool, savedProjects: Int, projectIsEmpty: Bool) -> Bool {
        !seen && savedProjects == 0 && projectIsEmpty
    }
}

extension Editor {
    func offerTourIfNew() {
        guard !prefs.tourSeen else { return }
        if Tour.isOffered(seen: prefs.tourSeen, savedProjects: ProjectStore.list().count, projectIsEmpty: project.clips.isEmpty) {
            tourStep = 0
        } else {
            // Somebody who already works with the app is not a beginner later either.
            prefs.tourSeen = true
        }
    }

    /// Asked for in the settings: shown once their window is gone.
    func startRequestedTour() {
        guard tourRequested else { return }
        tourRequested = false
        pause()
        tourStep = 0
    }

    func nextTourStep() {
        guard let s = tourStep else { return }
        if s + 1 < Tour.steps.count { tourStep = s + 1 } else { endTour() }
    }

    func endTour() {
        tourStep = nil
        prefs.tourSeen = true
    }
}

struct TourCard: View {
    @ObservedObject var ed: Editor
    let index: Int

    var body: some View {
        let steps = Tour.steps
        let step = steps[min(index, steps.count - 1)]
        let last = index >= steps.count - 1
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 14) {
                MIcon(name: step.icon, size: 34, tint: Theme.onAccent)
                    .frame(width: 68, height: 68)
                    .background(Circle().fill(Theme.brandGradient))
                    .accessibilityHidden(true)
                VStack(spacing: 8) {
                    MText(step.title, size: 20, bold: true)
                        .accessibilityAddTraits(.isHeader)
                    MText(step.text, size: 15, color: Theme.text2)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    ForEach(steps.indices, id: \.self) { i in
                        Capsule().fill(i == index ? Theme.accent : Theme.surface2).frame(width: i == index ? 20 : 8, height: 8)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel(localized("Step %d of %d", index + 1, steps.count))
                PrimaryButton(label: last ? localized("Start editing") : localized("Next"), fullWidth: true) { ed.nextTourStep() }
                    .accessibilityIdentifier("tour.next")
                if !last {
                    Button { ed.endTour() } label: {
                        MText(localized("Skip"), size: 15, color: Theme.text2)
                            .frame(maxWidth: .infinity, minHeight: Metrics.touch)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityIdentifier("tour.skip")
                }
            }
            .padding(24)
            .frame(maxWidth: 360)
            .background(RoundedRectangle(cornerRadius: Metrics.radiusLarge).fill(Theme.surface))
            .padding(24)
        }
        .accessibilityAddTraits(.isModal)
        .animation(.easeInOut(duration: 0.2), value: index)
    }
}
