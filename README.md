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
- `VideoTranscriber.swift` splits the audio into 50-second chunks and recognizes them with Apple's Speech framework (on-device when available), getting a timestamp for every word. `SubtitleBuilder` groups the words into lines: up to 7 words or 3.5 seconds, breaking on pauses and sentence ends.
- `SubtitleBurner.swift` draws the subtitle boxes with AVFoundation and Core Animation, respecting the video orientation, and exports an MP4.
- `ContentView.swift` contains the UI and the view model.
- `ru.lproj/` holds the Russian UI texts and permission prompts.

## Limitations
- Subtitles are burned into the picture and cannot be turned off.
- A word that falls on the boundary between two 50-second chunks may be lost or split.
