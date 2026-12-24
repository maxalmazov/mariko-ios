# Background and dissolve

How the features work, for porting them to Android. Code: `Backdrop.swift`, `Dissolve.swift`, `Composition.swift`.
Shared test cases: `MarikoTests/Cases/dissolve.json`. (The one-tap video and templates will be described here when they exist.)

## Background

What is seen where the picture of a part does not fill the frame.

### Data

| Field | Where | Default | Meaning |
| --- | --- | --- | --- |
| `backdrop` | project | black | the background of all parts |
| `backdrop` | part | absent | the background of this part only; absent: the one of the project |
| `stillCrop` | part | absent | freeze frames of a zoomed part: `[left, top, right, bottom]` of the crop without the zoom |

A background is `{ "kind": "black" | "blur" | "color", "strength": 0...1, "color": 0xAARRGGBB }`; defaults: `black`, `0.5`,
white. An unknown kind is black. Old projects have none of the fields and look the same. The project field belongs to the undo
state, and both fields to the hash of an unfinished export. Splitting, duplicating and freezing a part copy its background; a new crop
removes `stillCrop`.

### Drawing

1. Draw the part as before: crop, stabilization, reframe, zoom (photos: motion), scale to the frame, color correction, filter, mask.
2. The background is needed when the part has a mask or its picture is more than one pixel narrower or lower than the frame. Otherwise skip
   it: it costs nothing then.
3. `color`: fill the frame. `black`: nothing changes.
4. `blur`: take the source frame with crop, stabilization and reframe, but without zoom, photo motion and mask (a freeze frame uses `stillCrop`
   when it has one). Scale it down to cover a small frame of the same shape whose shorter side is 96 px, centered, with a good
   downscaling filter. Apply the color correction and the filter of the part to the small copy. Blur it with a Gaussian of
   `96 * (0.02 + 0.1 * strength)` px, repeating the edge pixels outside. Enlarge it to the frame.
5. Put the picture over the background. Transitions (slide, zoom, fade, flash) then move or cover both together; with a black background they are
   drawn as before.

The radius belongs to the small copy, so the preview and a 4K export look the same, and the cost does not grow with the size of the video.

**Behind a mask** the chosen background is seen: a masked part on a blurred copy of itself is what people expect from this setting. Old projects
have a black background, so they stay black there.

## Dissolve

`trans = 5` of a part: it appears through the part before it. `transDur` is the length, with the same choices as the other transitions.

### Rules

- Nothing moves on the timeline: the lengths of the parts, the subtitles, the music and the sound stay where they are.
- `half = min(transDur, length of the previous part, length of the next part) / 2`. Both parts are seen from `cut - half` to `cut + half`. A part gives at most
  its half, so the dissolves at its two ends never meet.
- Before the cut the next part shows the material of its file just before its start; after the cut the previous part goes on with what follows its end.
  Both run at the speed the part has at that edge (with a speed curve: base speed times the first or the last value of the curve).
- Where the file ends sooner, the first or the last frame stands still for the rest of the time. Hidden material shorter than 1/60 s is not used.
  Use the times of the **video track**: the sound of a file is often a little longer than its picture.
- Share of the next part at time `t`: `x = (t - (cut - half)) / (2 * half)`, `x * x * (3 - 2 * x)`. iOS mixes in linear light, like its other
  transitions.
- Only the picture overlaps. The sound of the hidden material is never added.
- Before the first part there is nothing to dissolve from: it is not offered there, and a part that was moved to the front starts without a transition.
- Every other setting of a part goes on outside it: crop, color, filter, mask and background as they are, zoom and reframe as they are at the edge,
  stabilization with its own points for that time of the file. Photos stand still or keep the motion of their edge.

### Building

The hidden pieces of all dissolves lie on **one** second picture track: the pieces of neighbouring cuts cannot overlap because of the `half` rule.
A still is a piece of 1/600 s, taken 1/600 s inside the edge and stretched. A project without a dissolve gets no second track and is built
exactly as before. Changing a dissolve needs a new composition; every other transition only redraws.

An export segment that ends inside a transition draws the frames from the same composition, so its result does not depend on the borders of the segments.
