#!/usr/bin/env python3
"""
Composes the App Store screenshots from the raw captures in
fastlane/screenshots/raw/, in the look Matt's Quick Reviews and Nonogame
listings share:

- One ground for the whole set: near-black navy lit by a glow of the brand
  blue (#0288FF) behind the headline, so the gallery reads as one family.
- A small tracked mono label with a hairline that is a chapter ruler: ticks
  at the demo episode's real chapter starts and coloured chapter flags, the
  app's own material (Quick Reviews uses its score ticks, Nonogame its clues).
- A big uppercase headline in SF Pro Condensed Heavy and one short line.
- The device upright and large, bleeding off the bottom. No lifted chips.

Canvases: iPhone 6.9" (1320x2868), iPad 13" (2064x2752), iPhone Duo inner
display (2007x2853, App Store Connect's APP_IPHONE_DUO slot) and Mac
(2880x1800). Captions are placeholders for Matt to rewrite.

    python3 scripts/compose_screenshots.py [all|iphone|ipad|duo|mac|creative]

Output: fastlane/screenshots/final/<device>/NN_name.png, assembled into
fastlane/screenshots/deliver/{ios,mac}/en-US for the upload lane.
`creative` writes the iOS 27 header (21:9) and search (3:2) images into
fastlane/creative-assets/; no lane uploads those.
"""
import json
import os
import shutil
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

sys.path.insert(0, os.path.expanduser("~/.claude/skills/app-store-assets/scripts"))
import storefront_kit as kit  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "fastlane/screenshots/raw"
FINAL = ROOT / "fastlane/screenshots/final"
CREATIVE = ROOT / "fastlane/creative-assets"
LIBRARY = ROOT / "ChapterPod/ScreenshotDemo/DemoLibrary.json"

SF = "/System/Library/Fonts/SFNS.ttf"
SF_MONO = "/System/Library/Fonts/SFNSMono.ttf"

GROUND = (6, 11, 24)
BLUE = (2, 136, 255)
WHITE = (255, 255, 255)
SECOND = (172, 190, 220)
RULE = (52, 66, 96)
# The timeline's chapter colours, in order.
FLAGS = [(2, 136, 255), (175, 82, 222), (255, 69, 58), (255, 159, 10), (48, 209, 88), (100, 210, 255)]

HEADLINE_WEIGHT = "Condensed Heavy"

SIZES = {"iphone": (1320, 2868), "ipad": (2064, 2752), "duo": (2007, 2853), "mac": (2880, 1800)}


def sf(weight, size):
    f = ImageFont.truetype(SF, size)
    f.set_variation_by_name(weight)
    return f


def mono(weight, size):
    f = ImageFont.truetype(SF_MONO, size)
    f.set_variation_by_name(weight)
    return f


def chapter_marks():
    """Fractions along the episode where the demo episode's chapters start."""
    try:
        doc = json.loads(LIBRARY.read_text())["documents"][0]
        return [c["start"] / doc["duration"] for c in doc["chapters"]]
    except (OSError, KeyError, IndexError):
        return [i / 12 for i in range(12)]


MARKS = chapter_marks()


# ---------------------------------------------------------------- ground

def ground(size, centre=(0.5, 0.12), reach=0.95, strength=0.55):
    """The navy ground with the brand-blue glow, plus a faint second glow low
    down so the device does not sit on flat black."""
    W, H = size
    img = Image.new("RGB", size, GROUND)
    small = Image.new("L", (96, 96), 0)
    px = small.load()
    for cx, cy, r, s in ((centre[0], centre[1], reach, strength), (0.5, 1.05, 0.8, 0.28)):
        for y in range(96):
            for x in range(96):
                dx = (x / 96 - cx) * W / max(W, H)
                dy = (y / 96 - cy) * H / max(W, H)
                d = (dx * dx + dy * dy) ** 0.5 / (r * 0.75)
                px[x, y] = max(px[x, y], int(255 * s * max(0.0, 1 - d) ** 1.8))
    mask = small.resize(size, Image.BICUBIC).filter(ImageFilter.GaussianBlur(max(W, H) // 60))
    img.paste(Image.new("RGB", size, BLUE), (0, 0), mask)
    return img.convert("RGBA")


# ---------------------------------------------------------------- type

def tracked(d, xy, text, f, fill, tracking):
    x, y = xy
    for ch in text:
        d.text((x, y), ch, font=f, fill=fill)
        x += d.textlength(ch, font=f) + tracking
    return x - tracking


def eyebrow(img, text, x, y, right, size):
    """Tracked mono label, then a hairline drawn as a chapter ruler: a tick at
    each chapter start and a coloured flag on a few of them."""
    d = ImageDraw.Draw(img)
    end = tracked(d, (x, y), text.upper(), mono("Semibold", size), SECOND, size * 0.14)
    x0, x1 = end + size * 0.9, right
    if x1 - x0 < size * 4:
        return
    cy = y + round(size * 0.62)
    lw = max(2, size // 14)
    d.line([(x0, cy), (x1, cy)], fill=RULE, width=lw)
    for i, m in enumerate(MARKS):
        tx = x0 + (x1 - x0) * m
        d.line([(tx, cy - size * 0.32), (tx, cy + size * 0.32)], fill=RULE, width=lw)
    for i, m in enumerate(MARKS[1:6]):
        tx = x0 + (x1 - x0) * m
        fw, fh = size * 0.42, size * 0.42
        d.polygon([(tx, cy - size * 0.36), (tx + fw, cy - size * 0.36), (tx, cy - size * 0.36 + fh)],
                  fill=FLAGS[i % len(FLAGS)])
    # The playhead, on the chapter the editor is parked in.
    px = x0 + (x1 - x0) * MARKS[min(2, len(MARKS) - 1)] + (x1 - x0) * 0.015
    r = size * 0.24
    d.ellipse([px - r, cy - r, px + r, cy + r], fill=WHITE)


def headline(img, lines, x, y, max_w, size, leading=0.96):
    d = ImageDraw.Draw(img)
    while size > 40:
        f = sf(HEADLINE_WEIGHT, size)
        if max(d.textlength(line, font=f) for line in lines) <= max_w:
            break
        size -= 4
    for line in lines:
        d.text((x - round(size * 0.03), y), line, font=f, fill=WHITE)
        y += round(size * leading)
    return y + round(size * 0.2)


def sub(img, text, x, y, size, max_w, fill=SECOND):
    d = ImageDraw.Draw(img)
    f = sf("Medium", size)
    words, lines, line = text.split(), [], ""
    for w in words:
        cand = (line + " " + w).strip()
        if d.textlength(cand, font=f) <= max_w or not line:
            line = cand
        else:
            lines.append(line)
            line = w
    lines.append(line)
    for line in lines:
        d.text((x, y), line, font=f, fill=fill)
        y += round(size * 1.25)
    return y


def header(img, spec, margin, top, size, sub_size, eyebrow_size, one_line=False):
    W = img.size[0]
    eyebrow(img, spec["eyebrow"], margin, top, W - margin, eyebrow_size)
    lines = [" ".join(spec["lines"])] if one_line else spec["lines"]
    y = headline(img, lines, margin, top + round(eyebrow_size * 2.2), W - 2 * margin, size)
    return sub(img, spec["sub"], margin, y, sub_size, W - 2 * margin)


# ---------------------------------------------------------------- devices

def rounded(im, radius):
    im = im.convert("RGBA")
    m = Image.new("L", im.size, 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, im.size[0] - 1, im.size[1] - 1], radius=radius, fill=255)
    im.putalpha(m)
    return im


def duo_frame(path, bezel=58, radius=96):
    """Apple Frames has no Duo bezel: a plain rounded frame in the Deep Blue
    of the iPhones."""
    scr = rounded(Image.open(path), radius)
    w, h = scr.size
    W, H = w + 2 * bezel, h + 2 * bezel
    dev = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(dev)
    d.rounded_rectangle([0, 0, W - 1, H - 1], radius=radius + bezel, fill=(52, 64, 92, 255))
    d.rounded_rectangle([8, 8, W - 9, H - 9], radius=radius + bezel - 8, fill=(8, 10, 14, 255))
    dev.alpha_composite(scr, (bezel, bezel))
    return dev


def mac_window(path):
    """The Mac capture is the window itself with transparent corners; give it
    a hairline edge so it holds against the dark ground."""
    win = Image.open(path).convert("RGBA")
    edge = Image.new("RGBA", win.size, (0, 0, 0, 0))
    ImageDraw.Draw(edge).rounded_rectangle([0, 0, win.size[0] - 1, win.size[1] - 1], radius=30,
                                           outline=(255, 255, 255, 60), width=2)
    win.alpha_composite(edge)
    return win


# ---------------------------------------------------------------- the story
# One spec per image; each device picks the ones it shows, in order.

STORY = {
    "chapters": dict(shot="chapters", mac_focus=0.0, eyebrow="Titles · Art · Links",
                     lines=["CHAPTERS", "IN MINUTES."], sub="Every chapter, right where it belongs."),
    "transcript": dict(shot="transcript", mac_focus=0.55, eyebrow="On-device transcript",
                       lines=["TAP A LINE.", "NEW CHAPTER."], sub="Find the moment, mark it, move on."),
    "magic": dict(shot="magic", mac_focus=1.0, eyebrow="Apple Intelligence",
                  lines=["CHAPTERS,", "DRAFTED."], sub="Your transcript in, a chapter list out."),
    "enhance": dict(shot="enhance", mac_focus=1.0, eyebrow="Noise · Leveling · −16 LUFS",
                    lines=["CLEAN", "AUDIO."], sub="Noise reduction and loudness, in one click."),
    "shows": dict(shot="shows", mac_focus=0.0, eyebrow="Feeds · Ratings · Links",
                  lines=["YOUR SHOWS,", "AT A GLANCE."], sub="Every episode and every link, from your feed."),
    "export": dict(shot="export", mac_focus=0.85, eyebrow="ID3 · Chapters · Art",
                   lines=["ONE MP3.", "EVERY APP."], sub="Chapters, artwork and links, ready to publish."),
    "import": dict(shot="import", mac_focus=0.5, eyebrow="From your show notes",
                   lines=["PASTE IT.", "DONE."], sub="Timestamps in, chapters out."),
}

ORDER = {
    "iphone": ["chapters", "transcript", "magic", "shows", "export", "import"],
    "ipad": ["chapters", "transcript", "magic", "shows", "export"],
    "duo": ["chapters", "transcript", "magic", "shows"],
    "mac": ["chapters", "transcript", "magic", "enhance", "shows", "export"],
}


def raw(device, shot):
    return RAW / f"{device}_{shot}.png"


def compose(device, key, out):
    spec = STORY[key]
    size = SIZES[device]
    img = ground(size)
    path = raw(device, spec["shot"])
    if device == "iphone":
        y = header(img, spec, margin=96, top=150, size=250, sub_size=64, eyebrow_size=36)
        kit.device(img, str(path), kit.IPHONE_17_PRO_MAX, width=1120, pos=(100, y + 110), colour="Deep Blue")
    elif device == "ipad":
        y = header(img, spec, margin=150, top=170, size=230, sub_size=76, eyebrow_size=42, one_line=True)
        kit.device(img, str(path), kit.IPAD_PRO_13, width=1820, pos=(122, y + 120), ipad_corner=True)
    elif device == "duo":
        # The inner display captures on its side (2853x2007), so the device
        # is set large and runs off the right edge: the sidebar stays in
        # view, the vertical toolbar is what gets cut.
        y = header(img, spec, margin=140, top=170, size=300, sub_size=80, eyebrow_size=44)
        dev = duo_frame(path)
        width = 2520 if dev.size[0] > dev.size[1] else 1720
        h = round(dev.size[1] * width / dev.size[0])
        x = 140 if dev.size[0] > dev.size[1] else (size[0] - width) // 2
        kit.place(img, dev.resize((width, h), Image.LANCZOS), (x, y + 110), shadow_alpha=120)
    else:  # mac
        y = header(img, spec, margin=170, top=130, size=190, sub_size=64, eyebrow_size=36, one_line=True)
        # Larger than the canvas and panned toward what the slide is about
        # (0 shows the window's left edge, 1 its right edge).
        win = mac_window(path)
        width = 3150
        h = round(win.size[1] * width / win.size[0])
        margin = 170
        x = round(margin - spec.get("mac_focus", 0.5) * (width - (size[0] - 2 * margin)))
        kit.place(img, win.resize((width, h), Image.LANCZOS), (x, y + 70), shadow_alpha=140)
    kit.save(img, str(out))


def compose_device(device):
    out_dir = FINAL / device
    shutil.rmtree(out_dir, ignore_errors=True)
    out_dir.mkdir(parents=True)
    for i, key in enumerate(ORDER[device], 1):
        if not raw(device, STORY[key]["shot"]).exists():
            print(f"skip {device} {key}: no capture")
            continue
        compose(device, key, out_dir / f"{i:02}_{key}.png")


# ---------------------------------------------------------------- creative

def compose_creative():
    """Search results (3:2) says what the app is: headline beside the phone.
    The header (21:9) is wordless, because the store draws the icon, name and
    subtitle beside it: the Mac window over the glow, cropped wide."""
    CREATIVE.mkdir(parents=True, exist_ok=True)
    for old in CREATIVE.glob("*.png"):
        old.unlink()

    img = ground(kit.SEARCH_3x2, centre=(0.3, 0.35), reach=0.9, strength=0.5)
    m = 260
    eyebrow(img, "Chapters · Transcripts", m, 700, 2120, 62)
    y = headline(img, ["PODCAST", "CHAPTERS,", "DONE."], m, 840, 1700, 420)
    sub(img, "Chapters, transcripts and show notes for every episode.", m, y + 10, 104, 1620, fill=WHITE)
    kit.device(img, str(raw("iphone", "chapters")), kit.IPHONE_17_PRO_MAX, width=1360, pos=(2240, 330),
               colour="Deep Blue")
    kit.save(img, str(CREATIVE / "search-3x2.png"))

    img = ground(kit.HEADER_21x9, centre=(0.5, 0.0), reach=0.8, strength=0.55)
    win = mac_window(raw("mac", "chapters"))
    width = 3000
    h = round(win.size[1] * width / win.size[0])
    kit.place(img, win.resize((width, h), Image.LANCZOS), ((kit.HEADER_21x9[0] - width) // 2, 230), shadow_alpha=150)
    kit.device(img, str(raw("iphone", "transcript")), kit.IPHONE_17_PRO_MAX, width=760, pos=(2900, 330),
               colour="Deep Blue")
    kit.save(img, str(CREATIVE / "header-21x9.png"))


# ---------------------------------------------------------------- deliver

def assemble_deliver():
    """The upload lane's layout: one folder per App Store platform with an
    en-US folder inside, named <device>_NN_name.png so each display type
    keeps the story's order."""
    root = ROOT / "fastlane/screenshots/deliver"
    for platform, devices in (("ios", ("iphone", "ipad", "duo")), ("mac", ("mac",))):
        locale = root / platform / "en-US"
        shutil.rmtree(locale, ignore_errors=True)
        locale.mkdir(parents=True)
        for device in devices:
            for f in sorted((FINAL / device).glob("*.png")):
                shutil.copy(f, locale / f"{device}_{f.name}")


def main():
    what = sys.argv[1] if len(sys.argv) > 1 else "all"
    if what == "creative":
        compose_creative()
        return
    for device in ("iphone", "ipad", "duo", "mac"):
        if what in ("all", device):
            compose_device(device)
    assemble_deliver()
    print(f"==> Done: {FINAL}")


if __name__ == "__main__":
    main()
