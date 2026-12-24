#!/usr/bin/env python3
"""Makes the videos, sounds and pictures for the UI tests. Everything is drawn or synthesized here.

The same media as in tests/device/media.py of the Android version, plus a long and a slow video.

Usage: media.py <output dir>     Needs ffmpeg, numpy, opencv; piper (with a Russian voice) for the speech.
"""
import math, os, subprocess, sys
import cv2
import numpy as np

OUT = sys.argv[1]
os.makedirs(OUT, exist_ok=True)
W, H, FPS = 1280, 720, 30


def ff(*a):
    subprocess.run(["ffmpeg", "-y", "-v", "error", *map(str, a)], check=True)


def video(name, frames, size=(W, H), audio=None, codec=("-c:v", "libx264", "-preset", "veryfast", "-crf", "20", "-g", "30", "-pix_fmt", "yuv420p"), extra=()):
    a = ["-i", audio] if audio else []
    p = subprocess.Popen(["ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{size[0]}x{size[1]}", "-r", str(FPS), "-i", "-", *a,
                          *codec, "-c:a", "aac", "-b:a", "128k", *(["-shortest"] if audio else []), *extra, os.path.join(OUT, name)], stdin=subprocess.PIPE)
    for f in frames:
        p.stdin.write(f.tobytes())
    p.stdin.close()
    assert p.wait() == 0, name


def scene(w, h, seed):
    """A busy still picture: soft noise and shapes, so that a shift is easy to measure."""
    r = np.random.default_rng(seed)
    img = np.zeros((h, w, 3), np.float32) + 110
    for cell, amp in ((160, 60), (48, 45), (16, 25)):
        n = r.normal(0, 1, (h // cell + 2, w // cell + 2, 3)).astype(np.float32)
        img += amp * cv2.resize(n, (w, h), interpolation=cv2.INTER_CUBIC) * 0.6
    img = np.clip(img, 0, 255).astype(np.uint8)
    for _ in range(60):
        c = tuple(int(v) for v in r.integers(30, 230, 3))
        x, y, s = int(r.integers(0, w)), int(r.integers(0, h)), int(r.integers(15, 60))
        if r.random() < 0.5: cv2.circle(img, (x, y), s, c, -1, cv2.LINE_AA)
        else: cv2.rectangle(img, (x, y), (x + 2 * s, y + s), c, -1, cv2.LINE_AA)
    return cv2.GaussianBlur(img, (0, 0), 1.2)


def coded(n, seed=1, w=W):
    """Every frame carries its number: white and black cells, then ten bits, the highest first."""
    bg = scene(W, H, seed)
    for i in range(n):
        f = bg.copy()
        cv2.rectangle(f, (20, 300), (1260, 420), (128, 128, 128), -1)
        bits = [1, 0] + [(i >> (9 - b)) & 1 for b in range(10)]
        for k, b in enumerate(bits):
            cv2.rectangle(f, (40 + 100 * k, 320), (120 + 100 * k, 400), (240,) * 3 if b else (16,) * 3, -1)
        cv2.circle(f, (int(100 + (i * 6) % 1080), 600), 40, (40, 40, 230), -1, cv2.LINE_AA)
        yield f


def speech():
    parts = [("Привет, это проверка видеоредактора.", 0.4), ("Сегодня хорошая погода, и мы идём гулять в парк.", 2.2),
             ("Ну вот, эээ, потом мы вернёмся домой.", 0.4), ("Спасибо за внимание, до свидания.", 0.8)]
    voice = os.environ.get("PIPER_VOICE")
    lst = []
    for i, (t, gap) in enumerate(parts):
        raw, wav = f"{OUT}/raw{i}.wav", f"{OUT}/s{i}.wav"
        if voice: subprocess.run(["piper", "-m", voice, "-f", raw], input=t.encode(), check=True, stdout=subprocess.DEVNULL)
        else: subprocess.run(["espeak-ng", "-v", "ru", "-s", "135", "-w", raw, t], check=True)
        ff("-i", raw, "-af", f"aresample=44100,apad=pad_dur={gap}", "-ac", 2, wav)
        lst.append(wav)
    ff(*sum((["-i", w] for w in lst), []), "-filter_complex", f"concat=n={len(lst)}:v=0:a=1", f"{OUT}/speech.wav")
    for f in os.listdir(OUT):
        if f.startswith("raw") or f.startswith("s0") or f in ("s1.wav", "s2.wav", "s3.wav"): os.remove(f"{OUT}/{f}")


def shake(i):
    t = i / FPS
    return 16 * math.sin(2 * math.pi * 1.7 * t) + 6 * t, 12 * math.cos(2 * math.pi * 1.9 * t)


def shaky(n):
    big = scene(W + 240, H + 160, 7)
    for i in range(n):
        dx, dy = shake(i)
        yield cv2.warpAffine(big, np.float32([[1, 0, dx - 120], [0, 1, dy - 80]]), (W, H), flags=cv2.INTER_LINEAR)


def face(n):
    """A drawn grey face that walks from the left to the right. Nobody real."""
    s = 300
    y, x = np.mgrid[0:s, 0:s].astype(np.float32)
    u, v = (x - s / 2) / (s / 2), (y - s / 2) / (s / 2)
    f = np.full((s, s), 205, np.float32) - 45 * np.abs(u) ** 2.2
    blob = lambda cx, cy, rx, ry, a: a * np.exp(-(((u - cx) / rx) ** 2 + ((v - cy) / ry) ** 2))
    for q in (-1, 1):
        f -= blob(q * .33, -.18, .20, .10, 75)       # eye sockets
        f -= blob(q * .33, -.17, .075, .055, 95)     # pupils
        f -= blob(q * .34, -.36, .22, .045, 85)      # brows
        f -= blob(q * .10, .22, .05, .035, 60)       # nostrils
        f += blob(q * .42, .18, .16, .16, 18)        # cheeks
    f += blob(0, .02, .06, .24, 22)
    f -= blob(0, .30, .15, .03, 25)
    f -= blob(0, .48, .24, .05, 80)                  # mouth
    f -= blob(0, .62, .16, .04, 22)
    f -= blob(0, -.98, .9, .26, 150)                 # hair
    f = cv2.GaussianBlur(np.clip(f, 10, 250), (0, 0), 2)
    a = cv2.GaussianBlur((((u / .74) ** 2 + (v / .97) ** 2) < 1).astype(np.float32), (0, 0), 2)[..., None]
    tint = np.dstack([f * .82, f * .9, f])
    bg = cv2.GaussianBlur(scene(W, H, 11), (0, 0), 14)
    cv2.imwrite(f"{OUT}/face.png", (tint * a + 120 * (1 - a)).astype(np.uint8))
    for i in range(n):
        t = i / FPS
        cx = 330 if t < 1.5 else 330 + 600 * min(1, (t - 1.5) / 3)
        img, x0, y0 = bg.copy(), int(cx - s / 2), 190
        cv2.rectangle(img, (x0 + 60, y0 + 260), (x0 + 240, H), (90, 60, 50), -1)
        r = img[y0:y0 + s, x0:x0 + s]
        img[y0:y0 + s, x0:x0 + s] = (tint * a + r * (1 - a)).astype(np.uint8)
        yield img


def green(n):
    for i in range(n):
        f = np.zeros((360, 640, 3), np.uint8)
        f[:] = (40, 200, 20)
        cv2.circle(f, (320, 180), 90 + int(20 * math.sin(i / 8)), (30, 30, 220), -1, cv2.LINE_AA)
        yield f


def main():
    speech()
    dur = float(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", f"{OUT}/speech.wav"]))
    video("speech.mp4", coded(int(dur * FPS)), audio=f"{OUT}/speech.wav")
    ff("-f", "lavfi", "-i", "sine=440:duration=8", "-ac", 2, f"{OUT}/tone.wav")
    video("shaky.mp4", shaky(240), audio=f"{OUT}/tone.wav")
    video("face.mp4", face(210), audio=f"{OUT}/tone.wav")
    video("green.mp4", green(150), size=(640, 360), audio=f"{OUT}/tone.wav")
    ff("-f", "lavfi", "-i", "sine=330:duration=90", "-ac", 2, f"{OUT}/tone2.wav")
    video("long.mp4", coded(90 * FPS, seed=5), audio=f"{OUT}/tone2.wav", extra=("-vf", "scale=640:360"))
    video("second.mp4", coded(120, seed=9), audio=f"{OUT}/tone.wav")
    ff("-i", f"{OUT}/speech.mp4", "-t", 3, "-vf", "scale=640:360", "-c:v", "prores_ks", "-c:a", "pcm_s16le", f"{OUT}/prores.mov")
    ff("-i", f"{OUT}/green.mp4", "-t", 3, "-c:v", "libx265", "-x265-params", "log-level=error", "-tag:v", "hvc1", "-c:a", "copy", f"{OUT}/h.mp4")
    ff("-display_rotation", 90, "-i", f"{OUT}/h.mp4", "-c", "copy", f"{OUT}/turned_hevc.mp4")
    # music: 120 beats a minute
    sr = 44100
    t = np.arange(8 * sr) / sr
    m = 0.12 * sum(np.sin(2 * np.pi * f * t) for f in (220, 277.18, 329.63)) / 1.5
    for b in range(16):
        k = int(b * sr / 2)
        q = np.arange(int(.12 * sr)) / sr
        m[k:k + len(q)] += .7 * np.sin(2 * np.pi * (60 + 90 * np.exp(-q * 40)) * q) * np.exp(-q * 28)
    ff_in = f"{OUT}/m.raw"
    (np.clip(m, -1, 1) * 32000).astype("<i2").tofile(ff_in)
    ff("-f", "s16le", "-ar", sr, "-ac", 1, "-i", ff_in, "-ac", 2, "-c:a", "aac", "-b:a", "160k", f"{OUT}/music.m4a")
    # photo: four colours; EXIF says "turn clockwise", so red is top left only when the phone turns it
    up = np.zeros((1200, 800, 3), np.uint8)
    up[:600, :400], up[:600, 400:], up[600:, :400], up[600:, 400:] = (30, 30, 220), (30, 200, 30), (220, 60, 30), (30, 220, 230)
    from PIL import Image
    im = Image.fromarray(cv2.cvtColor(cv2.rotate(up, cv2.ROTATE_90_COUNTERCLOCKWISE), cv2.COLOR_BGR2RGB))
    ex = Image.Exif()
    ex[0x0112] = 6
    im.save(f"{OUT}/photo.jpg", quality=92, exif=ex)
    g = [Image.new("RGB", (120, 120), (255 * (i % 2), 80, 255 - 30 * i)) for i in range(8)]
    g[0].save(f"{OUT}/anim.gif", save_all=True, append_images=g[1:], duration=100, loop=0)
    with open(f"{OUT}/subs.srt", "w", encoding="utf-8") as f:
        f.write("1\n00:00:00,500 --> 00:00:02,000\nМы заработали 100 рублей\n\n2\n00:00:02,500 --> 00:00:04,000\nВторая строка субтитров\n\n3\n00:00:04,500 --> 00:00:06,500\nЭто был настоящий праздник\n")
    for f in ("tone.wav", "tone2.wav", "m.raw", "h.mp4", "speech.wav"): os.remove(f"{OUT}/{f}")


main()
