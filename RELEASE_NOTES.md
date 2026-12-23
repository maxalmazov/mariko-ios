## New

- **Simpler Video tab.** The most used actions are visible at once; the rest is under "Ещё" in three groups. The quick 480p check moved into the export window.
- **Masks by touch.** Move, resize and turn a mask with fingers on the video, for parts and windows.
- **Volume points for the video sound.** They stay on their sound when a part is cut, trimmed, moved or sped up.
- **Long exports survive minimizing.** Videos of 20 seconds and longer keep the finished part and offer to continue.
- **Model download continues** from the bytes already received after a lost connection, a cancel or a restart.
- **A short introduction** for new users; it can be opened again from Settings, About.

## Fixes

- A photo split in the middle of a zoom or pan goes on smoothly in both halves.
- Noise reduction starts from the measured background level, so louder noise is caught too.
- Changing the frame format and the overall video volume can be undone.
- Volume points of music and voice tracks stay on their sound after a cut or trim.
- Edits that change nothing no longer add an Undo step.

## Known limits

- iOS gives no GPU in the background, so an export stops when the app is minimized and goes on after returning.
- An interrupted export starts over if the project, the style, the settings or the app version changed.
- Noise reduction needs clear pauses in the recording to measure the noise.

## Not tested on a device

This build passed the automated tests on the iPhone simulator only. Gestures, sound and export on a real iPhone have not been checked yet.
