The first part of the new design, shared with Mariko for Android. Every function works as before; only its place or look has changed.

## What moved where

- **Five tabs of equal width:** "Видео", "Субтитры", "Звук", "Слои", "Фильтры". Nothing has to be scrolled to be found.
- **"Наложение", "Текст" and "Стикеры" are now in "Слои".** Its three buttons ("Видео поверх", "Текст", "Стикер") open the same panels as before, and the arrow in the header goes back. A list of all layers comes in a later part.
- **Short messages are at the top of the video.** They no longer cover the buttons of the open panel.
- **The format of the frame** is a short button under the video that shows the chosen format.
- **Names:** "Наложение" is now "Видео поверх", "Биты" are "Доли музыки", the sizes of the timeline are "Компактный", "Обычный" and "Крупный".

## New look

- The same buttons, sliders, switches, lists and windows on all screens, in all six themes. The text on the accent color is readable in every theme.
- On a small iPhone the video gets more space: with a panel open, the lanes that are not in use are folded until it is closed.
- The names of actions are never broken inside a word: there are three columns instead of four when a word does not fit.

## Fixes

- **A paused preview could stop following the edits.** A filter, a background, a mask or a deleted part was not shown until the playhead moved. The player sometimes never reported the end of a move, and the app waited for it forever. This was known in 1.0.25.
- After a pinch without a turn, the new size of a mask could stay unsaved; the same change protects titles and subtitles.
- A second window of a chain (the length of a transition, the speed curve) could fail to open on a slow phone.
- Two hints were drawn over each other in the empty subtitle lane.
- Numbers with a decimal point in some windows now have a comma.
- Cut titles and buttons in the windows of pauses, transcript, subtitle timing and finished video.

## Known limits

- The adjust mode, the focus mode and the new action rows are not in this version; they are the next parts of the design.
- A new title is added where its appearance begins, so nothing is seen until the video is played or moved.

## What was tested

- 557 unit tests, and the build of the app.
- All 28 tests that go through the real screens, on simulators of a small (iPhone SE) and a large iPhone (17 Pro Max): import, editing with fingers, typing, recognition, export in every mode checked frame by frame, minimizing during an export, conversion, projects. The tests of the look also ran on iPhone 15.
- The screenshots of three sizes were looked at one by one: nothing is cut or broken inside a word. They are in `docs/design-screens`.
- A test that went on after cutting pauses did not close the app again (see 1.0.25); the cause of that one time is still unknown.
- Nothing was tested on a real iPhone. The simulator draws without a graphics chip, so it says nothing about smoothness.
