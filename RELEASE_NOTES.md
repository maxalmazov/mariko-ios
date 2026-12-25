The second part of the new design: only what is needed now is on the screen, and the video gets the space. Every function works as before; only its place or look has changed.

## What moved where

- **Large video for moving things ("Расположение").** With a panel open, the button in the corner of the video shows it almost on the whole screen. Tap a title, a subtitle, a sticker or a window to choose it; then one finger moves it and two resize and turn it from any place, so a very small window can be moved without hitting it.
- **The panel folds** with the handle at its top edge: its title and the tabs stay, and the video grows.
- **Tools with sliders open in the panel**, not in a window over the video: color, volume, speed curve, background, stabilization, reframe, chroma key, sound processing. The check mark keeps the change as one step of Undo, the arrow takes it back. While a finger holds a slider, everything else fades. Hold the video to see it without the change.
- **Mask, zoom, frame and the color to remove open on the whole screen**, with a few buttons under the picture. The cross takes everything back, the check mark keeps it.
- **Picking the color of a background:** the window is shown large, a loupe shows the color under the finger, two fingers enlarge the picture up to 8 times, and "Результат" shows what is left.
- **Short choices** (format, speed, transition) rise from the bottom without covering the video; it moves up. The choice is seen at once, and a tap outside closes the window.
- "Допуск" of the chroma key is now "Порог". Zoom points are dragged on the line of time under the picture; they are still shown on the timeline.

## Fixes

- A paused preview could miss the last of several changes that follow each other quickly. It is now drawn again when nothing has changed for a moment.
- Numbers in the color tool have a comma.

## Known limits

- The page of all layers, the new action rows and the new guide pictures are not in this version; they are the next part of the design.
- In "Маска" and "Приближение" two fingers change the object, so the view itself is not enlarged there.
- A new title is added where its appearance begins, so nothing is seen until the video is played or moved.

## What was tested

- 578 unit tests, and the build of the app. New ones measure the video in every mode on three screen sizes with 9:16, 16:9 and 1:1, and check that closing a tool restores the project exactly, that keeping it is one step of Undo, and that nothing moves while a finger is down.
- All 30 tests that go through the real screens, on simulators of a small (iPhone SE) and a large iPhone (17 Pro Max); the tests of the look also on iPhone 15. A few of them failed only because the machine was slow or the test touched a wrong place; they were corrected and passed in a later run on the same app code, not all in one run.
- The screenshots of three sizes were looked at one by one. They are in `docs/design-screens`.
- Once, on a very slow simulator, a part of the paused picture was drawn incomplete. It was not seen again, and the cause is unknown.
- Nothing was tested on a real iPhone. The simulator draws without a graphics chip, so it says nothing about smoothness.
