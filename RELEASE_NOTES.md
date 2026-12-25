The third and last part of the new design: everything that lies over the video has one page, and every object has the same kind of actions. New: photos over the video.

## New

- **Photo over the video.** "Слои" → "Фото" puts a picture from the gallery or from Files over the video at the playhead. It is moved, resized and turned with fingers like a video on top, and has the same tools: shape, size and opacity, chroma key, motion by keys, filters, color correction, mask and crop. Transparent places of a PNG stay transparent. Its edges on the timeline set how long it is seen. It works offline and is saved with the project; older projects open as before.

## What moved where

- **"Слои" is a page of its own**: four tiles (video, photo, text, sticker) and the list of all layers by time with a small picture. A tap on a row opens the layer and puts the playhead on it; the arrow in the title goes back to the list. "Текст" adds a title at once, "Стикер" opens the library.
- **Three dots for every object.** The most used actions stand in the panel, the others are behind the three dots, in groups: for parts of the video, photos, music and voice, videos and photos on top, titles, stickers and subtitles. Actions that make no sense now are dimmed.
- **Sound:** a tap on a track shows its actions. "Обработка", "Точки громкости", "Появление и затухание", "Повтор и звук" and "Тише под речью" each open in the panel.
- **Subtitles:** the tile "Оформление" is gone, the switch at the top of the panel does this. Loading and saving .srt, the highlight shift, "Распознать заново" and "Удалить все" are behind the three dots.
- **"Монтаж по тексту"** (was "Расшифровка") shows the speech in lines, and its button says how many words and seconds go.
- **Found pauses:** "Все" and "Ни одного" switch the whole list.
- **Projects:** rename and delete are buttons of the row. **Export** and **Settings** follow the new look.
- **One word for one thing:** "Коррекция" (was "Цвет"), "Следить за лицом" (was "Авто-кадр 9:16"), "Слова-паразиты", "Точки громкости" (was "Ключи громкости"), "Видео" on the page of layers (was "Видео поверх"), "Тише под речью", "Склеить", "Левее", "Правее". The guide in the app is rewritten to match.

## Fixes

- Stickers in the library have names for VoiceOver.
- A layer that is dragged on the video is selected when the finger is lifted, so the panel no longer changes under a moving object.

## Known limits

- With several layers the timeline is tall, so on a middle-sized iPhone the list of layers is reached by scrolling the panel or by making the timeline lower with its handle.
- Titles have no motion by keys, only an appearance.
- A new title is added where its appearance begins, so nothing is seen until the video is played or moved.

## What was tested

- 594 unit tests, and the build of the app. New ones follow the table of actions of the design for every object, check that the guide names every action, and check a photo over the video: what is drawn in the preview and the export, crop and chroma key on it, old projects, one step of Undo.
- All 33 tests that go through the real screens, on simulators of a small (iPhone SE) and a large iPhone (17 Pro Max); the tests of the look also on iPhone 15. Not all of them passed in one run: one found a crash in "Мои / GIF" of the sticker library that this version had brought in, which is fixed and tested; others failed because the simulator was slow, were corrected and passed later.
- Once, in one of several exports of the same test on a slow simulator, a single frame could not be read. It did not happen again, and the cause is unknown.
- The screenshots of three sizes were looked at and compared with the Android version. They are in `docs/design-screens`.
- Nothing was tested on a real iPhone. The simulator draws without a graphics chip, so it says nothing about smoothness.
