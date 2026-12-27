## Fixes

- **A song longer than the video is added whole.** Before, everything after the end of the video was missing on the timeline and could not be reached. Now the timeline goes on to the end of the song; the part outside of the video is darker and says "Не войдёт в видео".
- **The end of a song is no longer tied to the end of the video.** The cause: "repeat to the end of the video" was turned on for every added song, so each piece grew back to the end. Songs now play once. The edge of a piece stays where it is put, and a piece can be moved to another place.
- **Deleting a piece of a song no longer closes the app.** The panel asked for the properties of the piece that had just been deleted.

## What works differently

- Repeating is a switch: "Повтор и звук" → repeat to the end of the video. Songs of older projects keep the setting they have. Pulling the right edge of a repeated song turns repeating off.
- The playhead can go past the end of the video to listen to the rest of the song and to cut it there; the picture is black. Playing from the beginning stops at the end of the video, as the exported file does.
- The exported video is as long as before: it ends with the last part of the video. A fade-out of the sound ends there as well.

## What was tested

- 626 unit tests. New ones cut a long song, shorten the left piece, move the right one from behind the video into it, delete the last piece while the screen is shown, and compare the length of the preview and of the export.
- The reported case is now a test that goes through the screens of a small and a large iPhone: a song of 8 seconds over a video of 4, cut behind the video, the right piece deleted and brought back, the left one shortened and moved.
- Nothing was tested on a real iPhone.
