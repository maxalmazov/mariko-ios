## New

- **Keywords in subtitles.** Tap a word of a line to mark it: it gets its own color, an optional larger size and an emoji, and stays marked while the line is shown. It works with every way of highlighting the spoken word.
- **Find keywords.** Marks at most one word per line, offline: numbers, names and long words that are rare in the video. Words marked by hand are kept; everything can be changed or undone in one step.
- **Emoji suggestions** for the marked word in any of its forms. Adding them automatically is a switch, off by default.
- Marks stay on their words when lines are edited, joined, split or cut, and after speech is recognized again.

## Fixes

- Stabilization and auto reframe work correctly on cropped parts, also when the crop is changed later.
- Stabilization no longer cuts off strong corrections: it zooms in enough for them, and beyond the largest zoom the correction weakens smoothly.
- A freeze frame keeps the color correction, the mask, and the stabilized or face-following picture of its moment.
- The button for more actions in the Video tab shows only three dots.

## Known limits

- Keywords are found by simple rules made for Russian; check the result.
- Emoji and marks are only drawn on the video. SRT files and the separate subtitle track contain plain text.
- Parts stabilized earlier may be zoomed in slightly more than before.
- For auto reframe results saved in earlier versions, a face outside the crop at that time may still have been chosen: tap "Find faces again".

## Not tested on a device

This build passed the automated tests on the iPhone simulator only. The new features have not been checked on a real iPhone yet.
