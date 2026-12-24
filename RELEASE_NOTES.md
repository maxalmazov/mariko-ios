## New

- **Background.** When the picture does not fill the frame, the bars can be black, the same picture enlarged and blurred, or any color. Three dots in the Video tab, "Фон". The strength of the blur can be set. One choice for the project; a single part can have its own. It works for videos, photos and freeze frames, and is also seen where a mask cuts the picture away. Projects start with black, and old ones look as before.
- **New transition "Наплыв" (dissolve).** The next part appears through the previous one. The length of the video, the subtitles and the music do not move: the transition uses the rest of the source files around the cut, and where there is none, the edge frame stands still. The sound of the hidden rest is never heard.

## Fixes

- The paused preview should redraw after every edit. On the simulator a filter, a background or a deleted part was sometimes not shown until the playhead moved; the change has not been confirmed on the screen yet.
- A file whose sound is slightly longer than its picture (every converted video) no longer ends with black frames. Parts that are already in a project stay as they are.
- On a small iPhone the tool tabs were below the screen while a panel was open.
- Opening the keyboard for a title no longer adds an empty Undo step, and closing it no longer brings back a text that was undone.
- A title that has not appeared yet no longer catches the finger meant for a sticker under it.

## Known limits

- Very short parts make the dissolve shorter: a part gives at most half of its length to it.
- With "Наплыв" the preview reads two videos at once around the cut.
- There is no dissolve before the first part.
- During one screen test the app was closed once right after pauses were cut. The cause is not known yet; the same test had passed before. The project is saved as you work.

## What was tested

- On the iPhone simulator, automatically: the unit tests, which also render the background and the dissolve frame by frame and compare an export in segments with an export in one go.
- The tests that go through the real screens were run on the small simulator and stopped before the end. They showed the export in every mode, the conversion of a ProRes file, the mask and the zoom with fingers, speech recognition, stabilization, faces in 9:16, projects and restart working. The background and the dissolve were checked by rendering, not through the screens. Typing, the speed list, the freeze frame, the chroma key and minimizing during an export were not confirmed. The screens on a large iPhone were not checked.
- Nothing was tested on a real iPhone. Please look at the smoothness of the preview with a blurred background and in a dissolve.
