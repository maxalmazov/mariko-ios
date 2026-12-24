# Keywords, emoji and framing — reference for the Android port

Part A (this version) covers keywords, emoji and the order of framing steps. Zoom on phrases is part B and will be
added here. The cases in `MarikoTests/Cases/keywords.json` are run by the iOS tests; Android can run the same file.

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

Order: crop, stabilization, reframe (zoom will follow), then color, filter and mask. Each step takes a rectangle inside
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
