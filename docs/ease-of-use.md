# Ease of use — what this stage changed and why

## Video tab layout (same on iOS and Android)

The layout is data in `PartActions.swift` (`PartActionLayout`). Android should use the same order and groups.

| Place | Video part | Photo part |
|---|---|---|
| Always visible | Split, Speed, Volume, Frame, Filters, Duplicate, Delete, three dots | Split, Frame, Filters, Duplicate, Delete, three dots, then the photo settings (length, fit, motion) |
| Three dots → Picture | Zoom, Adjust, Mask, Stabilize, Auto reframe 9:16 | Adjust, Mask |
| Three dots → Speech | Cut pauses, Remove filler words, Edit by text, Check the sound | — |
| Three dots → Order | Move left, Move right, Freeze frame, Transition | Move left, Move right, Transition |

The three dots have no text; VoiceOver reads "Другие действия" (other actions).

The 480p check is in the export window and uses the format and subtitle choice made there.

## Volume points of the video sound

A part keeps its points in seconds of its **source file** (`Clip.volumeKeys`, `ClipVolume.swift`). A cut copies them
to both halves, so the curve stays the same on both sides; a trim only hides them; moving, copying and changing the
speed need nothing. Android keeps points on the timeline and moves them when something is cut out; the audible
result of a cut is the same. Points of music and voice tracks now move with their sound on a cut and a trim too.

## Noise reduction

The gate starts from a measured level (`NoiseFloor.swift`). A quarter of a second without a loud moment counts as a
pause; the level is the quietest tenth of such blocks plus 9 dB. Nothing is measured when loud and quiet blocks differ
by less than 12 dB or the quiet ones are above -30 dBFS, so uninterrupted speech and music are never noise. This is
stricter than Android 4.9.20, which looks at single 20 ms windows. Long recordings are sampled (2 minutes in 24 pieces).

## Model download

`ResumableDownload.swift` keeps the bytes and the identity of the server's file (strong ETag, else Last-Modified) next
to each other. The rest is requested with `Range` and `If-Range`; the answer is accepted only for the same file, the
same size and the exact position. Everything else starts over.

## Export in segments

`SegmentedExport.swift`, for videos of 20 seconds and longer:

1. The sound of the whole video is mixed once into an uncompressed file.
2. The picture is rendered in segments of 10 seconds. A segment is a range of whole frame numbers.
3. The compressed frames are copied into the final file with times counted in frames; sound is encoded to AAC and the
   subtitle track is written then.

The experiment is `SegmentedExportTests`: the joined file is compared with an export in one go.

- Frames are not reordered inside segments (no B-frames), which costs a little efficiency at the same bitrate.
- Leaving the app cancels the segment being rendered; a segment finished while the app is in the background is thrown
  away, because the GPU is not available there and frames could be empty.
- The export continues only when the hash of project, style, settings and app version is the same.
- If joining fails on some system, the video is exported in one go, as before.
- `BGContinuedProcessingTask` is not used. `BackgroundGPU.isSupported` reads `supportedResources` and is only logged.
