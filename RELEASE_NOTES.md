## Fixes

- **The size of a text follows the fingers and the slider at once.** The preview keeps the pictures of texts it has drawn. It looked them up by a number made from only the beginning of their data, where the zoom is not: a text of 137 % was shown with the picture of 125 %, and leapt when the number got one digit more or less. The export looks pictures up in the same way, so a text could have a wrong size in the video too. Every size now has its own picture.
- **The slider is lighter.** It drew the text anew and saved the project on every step. Now one picture is stretched while the slider or the fingers are held, and the size is saved when they are lifted, as one step of Undo. The same for subtitles.
- **Two fingers work anywhere on the video.** Before, both had to come down on the text itself; a small text has no room for them. Now they change the selected object: a text, a sticker, a video, a photo or the subtitles. Fingers that start close together no longer make it leap.
- **A text no longer gets endlessly large.** The largest size is one and a half times the frame. Equal ways of the slider now change the size equally, so small sizes are not squeezed into its first millimetre. Larger texts of older projects keep their size.
- A small turn of the fingers while they open no longer tilts the object.

## What was tested

- All unit tests. New ones look at the screen while a text is being resized: it changes under the finger, nothing leaps when the finger is lifted, and nothing is saved before that.
- UI tests on a small and a large iPhone in the simulator.
- Nothing was tested on a real iPhone.
