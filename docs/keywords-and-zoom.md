# Keywords, emoji, framing and zoom — reference for the Android port

The cases in `MarikoTests/Cases/keywords.json` and `MarikoTests/Cases/zoom.json` are run by the iOS tests; Android can
run the same files.

## Data

| Field | Where | Default | Meaning |
|---|---|---|---|
| `marks` | subtitle line (`Cue`) | empty | Key words of the line, in the order of the text |
| `marks[].word` | | — | Index of the word; words are separated by whitespace |
| `marks[].emoji` | | none | Drawn after the word; never part of the text |
| `marks[].isAutomatic` | | false | Set by the search, so another search may replace it |
| `keywordColor` | subtitle style | `0xFF69F0AE` | ARGB |
| `keywordPct` | subtitle style | 100 | 100...160, size in % of the other words |
| `autoEmoji` | app settings | false | The search also adds an emoji |
| `zoomKeys` | video part (`Clip`) | empty | Zoom points, sorted by time |
| `zoomKeys[].t` | | — | Seconds of the **source file**, so split, trim, move and speed change nothing |
| `zoomKeys[].zoom` | | 1 | 1...2 |
| `zoomKeys[].cx`, `cy` | | 0.5 | Middle of the visible place, fractions of the picture after crop, stabilization and reframe |
| `zoomKeys[].travel` | | none | Source seconds the movement to this point takes; none: all the way from the previous point; 0: at once |
| `zoomKeys[].isAutomatic` | | false | Set by auto zoom, so another run may replace it |
| `chroma.color` | window | none | Removed color `0xRRGGBB`; none: the hue of earlier versions |
| `chroma.spill` | window | 0.8 | 0...1 |
| `faces` | video part (`Clip`) | empty | Faces found in the part: source time and rectangles, fractions of the whole frame |

Marks and faces belong to the project and to Undo. The style is part of Undo too. `autoEmoji` is an app setting, like
the recognition engine, so it is not undone.

## Which word is the key word

`KeywordFinder.swift`, word lists in `Mariko/Resources/keywords_ru.json`. At most one word per line; a line with a mark
set by hand is left alone.

A **key** is the word in lower case, with the letter io replaced by ye, without punctuation around it. The **root** is the key
without its longest ending from `endings`, up to five letters, leaving at least three.

For each word that is not in `functionWords`:

1. **Number**: contains a digit, or matches `numbers`.
2. **Name**: has a capital letter after its first letter (abbreviations, product names), or starts with a capital letter
   and its root is somewhere in this video capitalized *not* at the start of a sentence. The first word of a line and a
   word after `.`, `!`, `?` or an ellipsis start a sentence. A line of two or more words all in capitals has no names.
3. **Long rare word**: seven letters or more, only letters and hyphens, and its root occurs at most twice in the video.
   A rarer word wins, then a longer one.

The lower number wins; of equal words the first one stays. If the system can tell names in Russian text
(`NLTagger.availableTagSchemes`, checked at run time), a capitalized word it calls a name counts as rule 2 as well.
Nothing depends on that, and the shared cases run without it.

**Patterns** in `numbers` and `emoji`: a stem that may be followed by one of `endings`, or an exact word after `=`.
Emoji are suggested in the order of the list; the automatic one is the first.

## Marks when the text changes

- **Edited text:** the longest common sequence of equal keys keeps its marks. Between equal words, a word goes on as the
  same one when at most half of its letters changed (edit distance × 2 ≤ length of the longer word); the closest word
  wins, then the first.
- **Merged lines:** marks of the second line move by the number of words of the first.
- **Split lines and cuts:** each word takes its mark along; removed words lose it.
- **New recognition:** the same key said within 2 seconds of the old time gets the mark, the nearest one first.

## Drawing

The key word has its color and size for as long as the line is shown. When the spoken word is the key word:

| Highlight mode | Spoken key word | Other time |
|---|---|---|
| None | — | keyword color |
| Color | highlight color | keyword color |
| Box | text color of the box, box behind the word | keyword color |
| Pop | highlight color, the larger of 122 % and the keyword size | keyword color |
| Accumulate | highlight color | keyword color, also after it was said |
| Focus | keyword color | keyword color, not dimmed |
| Underline | keyword color, underlined | keyword color |
| Word by word | keyword color | not shown |

- The size and the emoji stay in every mode. The box and the underline cover the word without its emoji.
- Line breaks are computed with the size of key words and their emoji, never with the highlight.
- In "Pop", a line with key words keeps room for a popped word in every row, so the block does not change its height.
- The emoji is joined to its word by a no-break space, drawn in the color emoji font, and left out of the outline pass.
- SRT files and the subtitle track use the text only.

## Framing (`PictureWindow.swift`)

Order: crop, stabilization, reframe, zoom, then color, filter and mask. Each step takes a rectangle inside
the previous one. Shake and faces are measured on the whole frame and converted to the cropped picture when used.

- Correction in the picture: `d = dWhole / cropSize` for each axis. `m` is the largest one in the part.
- Zoom: `min(1.35, 1 / (1 - 2m) + 0.01)`. A picture zoomed `z` times can move by `(1 - 1/z) / 2`.
- When `m` is more than 1.35 allows, each moment gets the share `room / max(room, d)`, then the smallest share within
  0.5 s, then the average of those within 0.5 s.
- Faces whose middle is outside the crop are ignored. Projects saved before 1.0.23 have a finished path and no faces:
  their path is converted by `(cx - cropLeft) / cropWidth`; a path that is 0.5 everywhere (no faces) stays in the middle.
- A freeze frame takes the visible rectangle of its moment as its crop, and the color correction, filter and mask.

Known difference from Android: with both stabilization and reframe on, Android also moves the window by the
stabilization zoom around the middle; iOS does not, so parts without a crop look as in earlier versions.

## Zoom points (`ZoomPoints.swift`)

A point stands for a window in the picture: size `1 / zoom`, left edge `cx - size / 2`, top edge `cy - size / 2`, both
clamped to `0...(1 - size)`.

- Before the first point its window is held, after the last one too.
- Between points `a` and `b` the movement starts at `max(a.t, b.t - travel)`; until then `a` is held. With
  `f = (t - start) / (b.t - start)` and `s = f² (3 - 2f)`, left edge, top edge and size each move by the share `s`. A mix
  of two windows inside the picture is inside it too, so no edge can show.
- Pinch: `size' = 1 / clamp(zoom × magnification)`, `x' = x + anchor × (size - size')`: what is under the fingers stays
  there. Below 1.03 the zoom snaps to 1. Drag: `x' = x - translation × size`.
- A new point closer than 0.1 s of the timeline to another one changes that one. A changed automatic point becomes the
  user's.
- Photo parts keep their own motion and ignore zoom points. A freeze frame takes the zoomed window as its crop.

## Auto zoom (`AutoZoom.swift`)

Settings: strength 1.1, 1.2 or 1.3; smooth or at once; spacing 1.5, 4 or 7 s ("often", "normally", "rarely").

1. **Words** in timeline order from the subtitles that are shown. A word ends at the start of the next one, at the end of
   its line, or `0.12 + 0.075 × letters` seconds after its start, whichever is first. Words of a line outside the line's
   own time (a line cut in two) are not said here.
2. **Phrases** start with a line, and with a word at least 0.3 s after the end of the previous word.
3. The first phrase stays at normal size. Each next phrase start changes the state (normal, closer, normal, ...) if:
   - the change starts at least `spacing` after the end of the previous one, counted from the start of the video;
   - the change ends inside its part and at least 1.5 s before the end of the video (or of the part, when only one part
     is chosen).
4. **Moment of the change.** At once: the start of the phrase. Smooth: 0.4 s, from `max(end of the previous word,
   phrase start - 0.4)`. If the phrase starts less than 0.4 s after a cut between parts and no word lasts over the cut,
   the picture changes exactly at the cut.
5. The state goes on over cuts. A photo resets it. In a part with points set by hand, changes come only after the last of
   them (spaced from it too), and no point is added at its start.
6. **Points:** if a part starts closer or has changes, one at its start (`travel` 0) with the state there; then one at the
   end of each change with `travel` equal to its length. Normal size is zoom 1.
7. **Middle:** the most noticeable face (as in reframe) from 0.35 s before to 1.2 s after the point, in fractions of the
   picture the part shows there without zoom; without a face `(0.5, 0.45)`. The stored middle is the clamped one.

Another run removes the automatic points of the chosen parts and keeps the others.

## Chroma key (`ChromaKey` in `Effects.swift`)

With `color` set, the formulas of `Keying.java`: distance `d` in the CbCr plane, `sim = 0.4 × tolerance`,
`smooth = 0.3 × softness + 0.005`, opacity `smoothstep(sim, sim + smooth, d)`, spill
`(1 - smoothstep(sim, sim + smooth + 0.15, d)) × chroma.spill` as the share by which the color moves to its own grey
(`0.299 r + 0.587 g + 0.114 b`). Android has the share fixed at 0.8. Defaults when a color is chosen: 0.4, 0.1, 0.8.

The color is picked from the window's own frame, before any effect: the average of 7 × 7 pixels under the finger.
Android chooses it from a palette, so the finger is new there.

Projects with only a `hue` use the formula of version 1.0.23 and look the same until a color is chosen.
