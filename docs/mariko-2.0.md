# Mariko 2.0 — audit, parity matrix and progress (iOS)

This file tracks the Mariko 2.0 work on iOS: what existed before, what each increment adds,
and where iOS and Android differ. Only the iOS repository is changed; Android is read for parity.
The ease-of-use stage is described in [ease-of-use.md](ease-of-use.md).

## 1. Audit of the starting point (iOS v1.0.9, Android 4.9.5)

Project model (`Models.swift`): `Project` with `clips` (video and photo parts, each with its own cues,
crop, filter, transition, speed, photo motion keys and 9:16 reframe path), `audios` (music and voice
tracks with fx preset, loop, ducking), `overlays` (video windows with motion keys), `stickers`,
`titles`, style and export settings. Every new field is decoded with a default (`decodeIfPresent`),
so old projects keep opening; this rule stays.

Editor state (`Editor.swift`): one `@MainActor` `Editor` object, `panel` decides the bottom panel,
selection per object kind (`selectedClipIndex` from the playhead, `selectedAudio`, `selectedOverlay`,
`selectedSticker`, `selectedTitle`). Undo/redo: `EditHistory<EditableContent>` (linear, 40 steps),
`pushUndo()` before every change.

Timeline (`TimelineView.swift`): one `Canvas` with a fixed playhead in the middle; lanes for video
(film strip frames), subtitles, windows, stickers, titles, audio. Pinch zoom, scrub, trim handles,
long-press reorder, move/trim of lanes.

Rendering/export (`Composition.swift`): `CompositionBuilder` builds an `AVMutableComposition`, audio mix
(volume ramps, ducking) and a custom `MarikoCompositor` (crop, filters, transitions, photos, reframe,
overlays, stickers, titles, burned subtitles). The same composition feeds the player and the
reader/writer export, so preview and export match.

Background work: `WorkCoordinator` (one job per editor, cancellation, progress, lifecycle) and
bounded caches (`FilmStrip`, `PhotoCache`, `TitleImages`, `StickerStore`, GIFs), purged on memory warnings.

## 2. Feature parity matrix

| Feature | iOS | Android | Note |
|---|---|---|---|
| Speech recognition (GigaAM, word timings) | yes | yes | same model |
| Subtitles: styles, word highlight, SRT | yes | yes | |
| Subtitles as separate MP4 track | yes | no | Android MediaMuxer has no tx3g writer; parity possible with an MP4 box writer |
| HEVC export | yes | decode only | Android encoder support varies by device |
| Undo / redo | yes | yes | |
| Split, trim, reorder, speed (constant) | yes | yes | |
| Crop, filters, transitions | yes | yes | |
| Overlays (windows), stickers | yes | yes | |
| Smart cut: pauses, filler words | yes | yes | |
| Audio fx presets (noise, loudness, voice) | yes | yes | |
| Music ducking under speech | yes (by words) | partial (original sound) | |
| Photos as timeline parts | yes | no | |
| Text titles (separate from subtitles) | yes | no | |
| Auto reframe 9:16 (faces) | yes | no | needs ML Kit on Android |
| **2.0** contextual action bar per selected object | yes | no | Android: same actions exist in its panels |
| **2.0** persistent tool tabs with active state | yes | no | |
| **2.0** compact / normal / expanded timeline | yes | no | |
| **2.0** waveforms (video sound, music, voice) | yes | no | Android can reuse its AudioDecoder |
| **2.0** speech, pause, filler marks; foldable lanes | yes | no | data model is the same (cues with word starts) |
| **2.0** snapping (edges, subtitles, playhead, beats) | yes | no | |
| **2.0** beat detection and markers | yes | no | algorithm is plain DSP, portable |
| **2.0** track fades, volume keys, part volume | yes | no | |
| **2.0** EQ and adaptive noise reduction | yes | partial (EQ presets) | |
| **2.0** ducking presets and sensitivity | yes | no | |
| **2.0** speed curves, keep-pitch option | yes | no | Android needs TimeStretch per segment |
| **2.0** color correction | yes | no | |
| **2.0** chroma key (windows) | yes | no | |
| **2.0** masks (parts and windows) | yes | no | |
| **2.0** stabilization | yes | no | needs an image registration library on Android |
| **2.0** reviewable pause/filler cuts with preview | yes | partial (confirm dialog) | |
| **2.0** transcript-based editing | yes | no | |
| **2.0** sound check with suggestions | yes | no | |

The table is updated with each increment (see section 4).

## 3. Plan

P0 (core UX), in increments, each built and tested in CI:

1. Waveforms (multiresolution, async, disk + bounded memory cache) for video sound, music, voice;
   speech, pause and filler markers on the timeline with a visibility menu; collapsible lanes; clearer
   track colors and selection.
2. Workspace: compact / normal / expanded timeline with a drag handle; persistent tool tabs with a
   visible active state; contextual action bar for the selected object.
3. Timeline interactions: snapping (playhead, part edges, subtitles, later beats) with haptics and a
   snap guide, larger trim targets, clearer drag feedback.

P1 next: beat markers and snapping, volume keyframes and fades, EQ and voice enhancement, ducking presets
and sensitivity, speed curves. P2 and P3 follow after P1 is stable.

## 4. Progress log

### P0 — core UX
- Waveforms: `Waveform.swift`. Peaks every 5 ms decoded at 8 kHz mono off the main thread, levels halved down
  to ≤64 values, disk cache (`Caches/waveforms`, removed with unused media) and a 24 MB memory budget,
  one job at a time, failures not retried, purged on memory warnings.
- Speech marks (`SpeechMarks`): speech strip, pauses (threshold in the view menu), filler marks; cached by a
  hash of the subtitles. Marks only show; nothing is changed by them.
- Timeline view menu (`TimelineOptionsSheet`): layers, pause threshold, snapping, lane folding, size.
- Workspace: compact (secondary lanes folded, bigger panel), normal, expanded (taller lanes); grabber over the
  timeline (drag or tap, VoiceOver adjustable). The playhead and selection are kept (state is not rebuilt).
- Tool tabs stay visible; the open one has a tinted pill, bold label and an underline bar, plus the
  VoiceOver "selected" trait. Tapping it again closes the panel.
- Context bars (`Context.swift`) for video parts, photos, windows, music/voice tracks, stickers, titles and
  subtitles. New actions: duplicate (part, track, window, sticker), freeze frame, split track, join subtitles.
- Snapping (`Snapper`): moved and trimmed edges stick within 10 pt to part edges, subtitle lines, other
  items, the playhead (while it stays put) and beats; light haptic, dashed guide and a time label.

### P1 — editing
- Beats (`BeatDetector`, `BeatStore`): spectral flux, tempo by autocorrelation (60–180 BPM), grid aligned
  to onsets; cached on disk; ticks on music lanes; part ends and items snap to them.
- `AudioEnvelope`: track volume × keys × fades × ducking as one set of mix ramps, used by preview and export.
- Part volume (0–100 % of the video sound), EQ (low shelf 150 Hz, peak 1.2 kHz, high shelf 6 kHz, ±12 dB)
  with presets, adaptive noise gate, for tracks and the video sound.
- Ducking presets (Subtle, Balanced = old defaults, Strong voice priority) and speech sensitivity.
- Speed curves (`SpeedCurve.swift`): relative speeds at 5 points; parts keep `speed` as their average so
  lengths stay consistent; `TimeMap` maps timeline↔source everywhere (film strip, waveforms, freeze frame,
  recognition, pause search, reframe, export). Export inserts 8–48 stretched pieces. Keep-pitch option is
  shared by player and export.

### P2 — picture
- Color correction (exposure, contrast, saturation, temperature, tint, highlights, shadows), masks
  (rectangle, ellipse, linear; feather, rotation, invert) for parts and windows; chroma key for windows
  (color cube, cached); stabilization (Vision translational registration at 10 Hz, smoothed path,
  correction with automatic zoom ≤ 1.35, strength). All drawn by the compositor, so preview = export.

### P3 — speech tools
- Pause and filler cuts open a review list: each cut can be switched off, listened to as it will sound
  (jump over it), pause threshold adjustable; only the words inside chosen cuts leave the subtitles.
- Transcript: words with filler highlighting and long pauses as tokens; select a span, play it or remove it
  (goes through the same review list; undo restores everything).
- Sound check: noise (speech-to-floor), quiet speech, clipping, uneven loudness between parts; each with a
  suggestion that is applied only on tap (and can be undone).

## 5. Known limitations
- Speed curves: trimming a curved part from the left stretches the curve over the new range; split parts
  keep a finely resampled piece of the curve (the editor shows 5 points again). Audio of a curved part is
  stretched per piece; at very low speeds it can sound grainy.
- Keyframes: volume keys are new; position/scale/rotation keys of stickers and windows keep their existing
  editors; titles have appear/disappear animations but no keyframe path yet.
- Stabilization corrects translation only (no rotation); Vision may be unavailable on the simulator, so its
  quality is checked on device; tests use an injected registration.
- Chroma key is for windows only (not for the main track).
- Beat detection finds a steady grid; music with changing tempo gets the dominant tempo.
- Noise reduction is a gate (it lowers sound between words), not spectral denoising.

