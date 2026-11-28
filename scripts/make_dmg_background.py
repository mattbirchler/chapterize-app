#!/usr/bin/env python3
"""Draws the background of the direct-download DMG window.

    python3 scripts/make_dmg_background.py

Writes fastlane/dmg/background.tiff (1x and 2x in one file, which is what
Finder wants for a Retina window background). `fastlane mac_direct` lays the
window out over it: 660x420 points of content (the window is 452 tall with its title bar), the app icon centred on (170, 205) and the
Applications link on (490, 205). Keep the constants below and the lane's
create-dmg arguments in step.

The ground is the brand blue rather than the navy of the App Store images on
purpose: Finder draws icon labels black in light mode and white in dark mode
whatever is behind them, and #0288FF is the one brand colour both stay
readable on.
"""
import json
import subprocess
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "fastlane/dmg/background.tiff"
LIBRARY = ROOT / "ChapterPod/ScreenshotDemo/DemoLibrary.json"

W, H = 660, 420                      # window content size, points
APP = (170, 205)                     # icon centres, points
APPLICATIONS = (490, 205)
ICON = 128

SF = "/System/Library/Fonts/SFNS.ttf"
SF_MONO = "/System/Library/Fonts/SFNSMono.ttf"
BLUE = (2, 136, 255)
DEEP = (0, 92, 214)
LIGHT = (72, 172, 255)
WHITE = (255, 255, 255)
NAVY = (6, 11, 24)
# The timeline's chapter colours that hold up on blue.
FLAGS = [(255, 255, 255), (255, 214, 10), (255, 255, 255), (255, 159, 10), (255, 255, 255)]


def font(path, weight, size):
    f = ImageFont.truetype(path, size)
    f.set_variation_by_name(weight)
    return f


def chapter_marks():
    """Fractions along the demo episode where its chapters start."""
    try:
        doc = json.loads(LIBRARY.read_text())["documents"][0]
        return [c["start"] / doc["duration"] for c in doc["chapters"]]
    except (OSError, KeyError, IndexError):
        return [i / 12 for i in range(12)]


def render(scale):
    s = scale
    size = (W * s, H * s)

    # Brand blue, lighter toward the top left and deeper toward the bottom.
    img = Image.new("RGB", size, BLUE)
    for colour, (cx, cy), reach, strength in ((LIGHT, (0.2, -0.1), 0.9, 0.85), (DEEP, (0.8, 1.2), 0.9, 0.9)):
        small = Image.new("L", (96, 96), 0)
        px = small.load()
        for y in range(96):
            for x in range(96):
                dx, dy = x / 96 - cx, (y / 96 - cy) * H / W
                d = (dx * dx + dy * dy) ** 0.5 / reach
                px[x, y] = int(255 * strength * max(0.0, 1 - d) ** 1.6)
        mask = small.resize(size, Image.BICUBIC).filter(ImageFilter.GaussianBlur(12 * s))
        img.paste(Image.new("RGB", size, colour), (0, 0), mask)
    img = img.convert("RGBA")
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)

    # Tracked mono label, top left, like the App Store images.
    label = font(SF_MONO, "Semibold", 11 * s)
    x, y = 28 * s, 26 * s
    for ch in "CHAPTERIZE":
        d.text((x, y), ch, font=label, fill=WHITE + (215,))
        x += d.textlength(ch, font=label) + 1.6 * s

    # The arrow between the two icons is a chapter timeline: a hairline with a
    # tick at each chapter start, flags on a few, ending in an arrowhead.
    x0 = (APP[0] + ICON // 2 + 22) * s
    x1 = (APPLICATIONS[0] - ICON // 2 - 22) * s
    cy = (APP[1] - 6) * s
    lw = max(2, round(1.5 * s))
    d.line([(x0, cy), (x1 - 6 * s, cy)], fill=WHITE + (235,), width=lw)
    head = 9 * s
    d.polygon([(x1, cy), (x1 - head, cy - head * 0.62), (x1 - head, cy + head * 0.62)], fill=WHITE + (245,))
    span = x1 - head - 10 * s - x0
    marks = [m for m in chapter_marks() if 0.02 < m < 0.98]
    for i, m in enumerate(marks):
        tx = x0 + span * m
        d.line([(tx, cy - 5 * s), (tx, cy + 5 * s)], fill=WHITE + (150,), width=lw)
    for i, m in enumerate(marks[1::3][:5]):
        tx = x0 + span * m
        d.line([(tx, cy - 15 * s), (tx, cy + 5 * s)], fill=WHITE + (235,), width=lw)
        d.polygon([(tx, cy - 15 * s), (tx + 8 * s, cy - 15 * s), (tx, cy - 7 * s)], fill=FLAGS[i % len(FLAGS)] + (255,))

    # One line of instruction under the icons and their Finder labels.
    line = "Drag Chapterize to Applications"
    body = font(SF, "Medium", 14 * s)
    tw = d.textlength(line, font=body)
    d.text(((W * s - tw) / 2, 340 * s), line, font=body, fill=WHITE + (235,))

    return Image.alpha_composite(img, layer).convert("RGB")


def main():
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        one, two = Path(tmp) / "bg.png", Path(tmp) / "bg@2x.png"
        render(1).save(one, dpi=(72, 72))
        render(2).save(two, dpi=(144, 144))
        subprocess.run(["tiffutil", "-cathidpicheck", str(one), str(two), "-out", str(OUT)], check=True)
    print(f"wrote {OUT}")


if __name__ == "__main__":
    main()
