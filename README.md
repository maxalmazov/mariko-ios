# Mariko

<img src="Mariko/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="96" align="right" alt="Mariko icon">

Voice-driven subtitles for iPhone videos. Pick a video from Photos, Mariko recognizes the speech, you fix the text if needed, and the subtitles are burned into the video and saved back to Photos.

The app UI is in Russian. Code and UI string keys are in English; the Russian texts live in `Mariko/ru.lproj/`, which is the only localization, so the app shows Russian regardless of the device language.

## Requirements
- iPhone with iOS 18 or later
- To build locally: a Mac with Xcode 16 or later

## Download a build (no Mac needed)
Every push to `main` builds the app on a macOS runner (`.github/workflows/build.yml`) and publishes it as a release. The Xcode project is generated from `project.yml` with XcodeGen and built without code signing.

1. Open the [latest release](../../releases/latest) on your iPhone and download `Mariko-<version>.ipa`.
2. Install it with AltStore or Sideloadly. They sign the app with your Apple ID.

Every build on `main` gets the next patch version (`v1.0.0`, `v1.0.1`, …): a new tag, a release with that name, and the version in the app and in the .ipa file name. `MAJOR.MINOR` comes from the `VERSION` file; change it there to start a new minor or major line.

The app is also built by [Codemagic](https://codemagic.io) (`codemagic.yaml`, Apple Silicon machines). Its .ipa gets the same version as the GitHub build of that commit and is available in the Codemagic build artifacts; tags and releases are created by GitHub Actions only.

The same file is also attached to every Actions run as an artifact. GitHub wraps artifacts in a .zip, so unzip it first: AltStore cannot open the .zip itself.

With a free Apple ID, the installed app works for 7 days and then has to be re-installed.

## Build locally
```sh
brew install xcodegen
xcodegen generate
open Mariko.xcodeproj
```
Select your team under **Signing & Capabilities**, connect your iPhone and press Run. On first launch, trust the developer in Settings → General → VPN & Device Management (and enable Developer Mode if asked).

## How it works
Mariko for iOS is a port of the Android app (`maxalmazov/mariko`) with the same design, fonts and behavior.

- `SegmentedExport.swift`, `ExportJob.swift`: long exports in segments that survive minimizing the app. See `docs/ease-of-use.md` for this, the Video tab layout, volume points, noise reduction and the model download.
- `Recognizer.swift`: speech recognition. The default engine is GigaAM v3 (Russian, with punctuation) through sherpa-onnx, the same as on Android: the model (about 225 MB) is downloaded once inside the app, then recognition works offline. Silero VAD finds speech, long pieces are cut at their quietest point, and subword tokens are joined into timed words. Apple's built-in recognizer is the fallback and is used for other languages.
- `Packages/SherpaOnnxKit`: a local Swift package with the prebuilt sherpa-onnx and onnxruntime iOS xcframeworks and the sherpa-onnx Swift API (Apache-2.0).
- `Composition.swift`: the timeline as an AVFoundation composition with a custom compositor that fits clips into the output frame and draws subtitles with word highlight; audio tracks, volume and ducking through an audio mix.
- `AudioFx.swift`: real-time sound processing (gain, clean voice, loudness leveling, bass, brightness) through audio taps, heard in the preview and in the export.
- `WordMarks.swift`, `KeywordFinder.swift`, `KeywordPanel.swift`: key words with emoji in subtitles. `PictureWindow.swift`: which part of the frame is visible (crop, stabilization, reframe, zoom). `Modes.swift`, `ModeComponents.swift`: the two modes of the editor beside the usual one. In adjust mode the controls of a tool stand in the panel, in focus mode the picture takes the screen; both keep or take back the whole change. `Arrange.swift`, `FrameEditor.swift`, `FocusBottom.swift` are the focus tools. `ZoomPoints.swift`, `AutoZoom.swift`, `ZoomPanel.swift`: zoom points of the main video and zoom on phrases. `ChromaPanel.swift`: chroma key with a color picked from the video. See `docs/keywords-and-zoom.md`.
- `Backdrop.swift`, `BackdropPanel.swift`: what is behind a picture that does not fill the frame (black, the blurred picture, a color). `Dissolve.swift`: the transition where the next part appears through the previous one. See `docs/background-dissolve-and-one-tap.md`.
- `SubtitleRenderer.swift`: draws subtitles exactly the same way for the preview and the export.
- `Stickers.swift`, `StickersPanel.swift`: stickers drawn in code (die-cut style), emoji, captions, 18 animated stickers, own pictures and GIFs; keyframe motion and ready-made motions; rendered by the compositor in the export.
- `Importer.swift`: checks every picked video with AVFoundation (with a timeout). Formats iOS cannot play (AVI, WMV, FLV, MKV, WebM, ProRes variants…) are converted to H.264/AAC MP4 with FFmpegKit (`maitrungduc1410/ffmpeg-kit-spm-min`, LGPL 3.0), with progress. A failed import opens a window with the reason, file details, the step log and a copy button. HDR and Dolby Vision are tone-mapped to SDR BT.709.
- Long videos: sound is read in 5-minute blocks for recognition and as a stream for pause detection, so memory stays small.
- `Settings.swift`: settings by section (recognition, export, appearance, subtitle style, memory, about, license) and the user guide (`Resources/guide_ru.json`).
- `Editor.swift`, `EditorView.swift`, `TimelineView.swift`, `Panels.swift`, `SoundPanel.swift`, `Screens.swift`: state and UI.
- `Actions.swift`: what can be done with every object (a part, a photo, a track, a video or photo on top, a sticker, a title, a subtitle), which actions stand in the panel and which behind the three dots. `LayersPanel.swift`: the page "Слои" with the list of everything over the video; `WindowPanel.swift`, `StickersPanel.swift` and `Titles.swift` are the pages of one layer. `TitleEditor.swift` is the window where a title is written, `RichText.swift` its text with the look of every piece, lists and drawing. `Photos.swift`: photos as parts of the video and as layers over it.
- `ru.lproj/`: the Russian UI texts and permission prompts. `tools/check_strings.py` fails the build if a UI key has no translation.

## Editing features
- Timeline: hold a part and drag it to reorder; hold a subtitle line and drag it to move it whole; drag the edges of the selected part, window or audio track to trim them (audio tracks have an in-point in the file).
- Windows over the video: speed (0.25x-4x), crop, rotation, keyframe motion and ready-made motions (fly in, float up, zoom, blink).
- Own subtitle fonts: TTF/OTF files are copied into the app and registered at every launch.
- Export through AVAssetWriter with three compression levels (bitrate per pixel), a file size estimate and a free space check; the screen stays on during export and conversion. After export the video is in Photos and can be shared or saved to Files.

## Resource limits
- GigaAM is unloaded after each recognition (about 250 MB).
- GIF stickers keep at most 90 frames of at most 320 px, two GIFs and 64 MB at a time.
- FFmpeg logs go to `Caches/ffmpeg-logs` and are deleted after a day; FFmpegKit's in-memory session history is cleared after every run.
- Importing, converting and exporting check free space first (plus a 200 MB reserve).

## Tests
`MarikoTests` (Swift Testing) covers the model and editing logic: cues and word timing, clip split/speed/trim/crop, window trimming, sticker keyframes, animations and drawing, smart cuts (fillers, pauses), SRT and subtitle line building, output sizes and time formats, filters, the composition signature (which edits need a new composition), compatibility with older saved projects, recognized-word assembly, the importer (timeouts, reports, empty files) and the Russian localization. GitHub Actions runs them on the newest iPhone simulator before building the .ipa; a failing test stops the build.

```sh
xcodegen generate
xcodebuild test -project Mariko.xcodeproj -scheme Mariko -destination 'platform=iOS Simulator,name=iPhone 16'
```

`MarikoUITests` (XCUITest) runs the app through its real screens: import, editing with fingers, typing, export, minimizing, conversion, projects. The workflow "UI tests" is started by hand and uses a small and a large iPhone simulator; the videos are generated (`MarikoUITests/media.py`) and carry the frame number, so finished files are checked frame by frame. Small copies of the screenshots are printed into the log. The files get in through launch arguments (`DebugMedia.swift`) that exist only in Debug builds. Visual problems found on the way are in `docs/design-notes.md`.

The design is described in `docs/design.md`, with screenshots in `docs/design-screens`. Buttons, tiles, sliders, windows and text sizes live in `Components.swift` and `Theme.swift`; `tools/check_design.py` fails the build when another file draws its own.

## Code style
Code follows the [Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/): clarity at the point of use, argument labels that read as phrases (`cue.split(afterWord:at:)`, `cue.shifted(by:)`, `SmartCut.removeWords(from:at:count:)`), mutating/non-mutating pairs (`shift(by:)` / `shifted(by:)`), lowerCamelCase functions (`localized(_:)`) and documentation comments on non-obvious APIs.

## License
"Do what I want" license, see [LICENSE](LICENSE). Third-party components keep their own licenses (listed there and in the app under Settings → About → License).

## Limitations
- Subtitles are burned into the picture.
- Not ported yet: the interactive tour and hints, the hidden performance diagnostics, choosing model files by hand and resuming the model download.
