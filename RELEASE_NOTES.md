## Fixes

- **Choosing a file did nothing.** In the panels "Фото из Файлов", "Музыка из файла", "Фото" of "Слои" and "Загрузить .srt" did not open the window of the system; adding a sticker or a font from Files, and saving .srt, went the same way. iOS opened such a window only for the video of the main screen. The app now shows the window itself, the same way for every button.

## New

- **The panel can cover the video and the timeline**, about 80 % of the screen. Swipe its title up, or tap the arrow beside the check mark. After a tile, a row or a button is chosen, it takes its usual height again, so the result is seen. Sliders, switches, colors and small chips leave it large, because they are often used several times. A swipe down, the arrow or a tap above the panel also makes it smaller. It works for every tab and for the tools that open in the panel.

## What was tested

- 595 unit tests, and the build of the app.
- A new test presses the buttons for a photo, a video, music, a photo layer and .srt without prepared files, and waits for the real window of the system. On 1.0.28 it failed for all of them but the video; now all open. It then chooses a sound in that window, and the track is added.
- A new test of the expanded panel: opened with the button and by a swipe, closed by a choice, a swipe and a tap beside it.
- The tests that go through all the screens, on simulators of a small and a large iPhone, those of the look also on iPhone 15. One of them failed in the first run while the simulator was importing its first video; the test was corrected and passed.
- Nothing was tested on a real iPhone. The buttons for stickers and fonts, and saving .srt, use the same window, but were not pressed in a test.
