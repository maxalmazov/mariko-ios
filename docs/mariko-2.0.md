# Mariko 2.0 — audit, parity matrix and progress (iOS)

This file tracks the Mariko 2.0 work on iOS: what existed before, what each increment adds,
and where iOS and Android differ. Only the iOS repository is changed; Android is read for parity.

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
| **2.0** contextual toolbar | in progress | no | |
| **2.0** adjustable timeline workspace | in progress | no | |
| **2.0** waveforms | in progress | no | |
| **2.0** speech/pause/filler markers on timeline | in progress | no | |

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

(filled per increment)
