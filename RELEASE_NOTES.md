## New

- **A window for writing a title.** "Слои" → "Текст" opens a window with the keyboard; "Готово" puts the text on the video. The text is on the video line by line as it was written: the return key makes a new line, and nothing is broken again when the size or the format of the video changes. Two fingers enlarge it as a whole.
- **Formatting:** a list with dots or numbers that goes on by itself, bold, italic, underlined, alignment, 27 fonts, the size of the letters and their color. A selected word can have its own look; without a selection the whole text changes.
- "Текст" of a selected title, or a tap on it on the video, opens the window again. Everything done in the window is one step of Undo.
- **Titles move by keys**, like stickers and videos on top: three dots → "Движение", with the ready-made motions.

## Fixes

- **A text no longer jumps to a very large or a very small size under two fingers.** When the system broke the gesture off in the middle, the whole pinch was applied once more to the size it had already given. The same is fixed for subtitles, stickers, and videos and photos on top.
- The size shown over a text is written in dark graphite on pink.
- A new title is seen at once. A selected title is shown whole while the video is paused; its appearance is seen when it plays.
- Lanes that are empty ("Нет субтитров", "Нет звука") are hidden while another tab is open, so the panel and the list of layers have more room.
- The slider "Масштаб" ends where the text does not get larger.

## What moved where

- The scale and the color of the whole text are in "Вид". The font, bold, italic and the size of the letters are in the new window.
- Titles of older projects look as before. They get the new kind of lines when their text is changed in the window: the lines they have now are written into it.

## What was tested

- 621 unit tests, and the build of the app. New ones compare the lines of the window with those on the video, look at older titles before and after they are converted, write lists with the return key, break a pinch off in the middle and go on with it, and look at a moving title in the export.
- Tests that go through the screens on simulators of a small and a large iPhone: a title with a list is written, changed, undone and enlarged with two fingers.
- Nothing was tested on a real iPhone. Two fingers of a simulator are steadier than real ones: please tell if a text still jumps.
