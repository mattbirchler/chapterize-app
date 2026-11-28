#!/usr/bin/env python3
"""Builds the MP3 fixtures in ChapterPodTests/Fixtures.

Every fixture is a real or reference ID3 tag in front of one second of a
440 Hz tone, so the corpus stays a few KB per file. Run from the repo root:

    scripts/make_id3_fixtures.py [--apple FILE] [--adobe FILE] [--lame FILE]

The three optional arguments splice the tag of a real-world file (see
Fixtures/README.md for what each one is) onto the tone; the synthetic and
ffmpeg-generated fixtures need nothing but ffmpeg and sips on the PATH.
Personal text in the real tags is replaced by same-length neutral strings so
the byte layout stays exactly what the originating tool produced.
"""
import argparse
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "ChapterPodTests", "Fixtures")


def syncsafe(n):
    return bytes([(n >> 21) & 0x7F, (n >> 14) & 0x7F, (n >> 7) & 0x7F, n & 0x7F])


def unsyncsafe(b):
    return (b[0] << 21) | (b[1] << 14) | (b[2] << 7) | b[3]


def split_tag(path):
    """(tag bytes including header, audio bytes) of an MP3, or (b'', all) without a tag."""
    data = open(path, "rb").read()
    if data[:3] != b"ID3":
        return b"", data
    size = unsyncsafe(data[6:10])
    footer = 10 if (data[3] == 4 and data[5] & 0x10) else 0
    end = 10 + size + footer
    return data[:end], data[end:]


def frame23(fid, body):
    return fid.encode() + struct.pack(">I", len(body)) + b"\x00\x00" + body


def tag23(frames, flags=0):
    body = b"".join(frames)
    return b"ID3\x03\x00" + bytes([flags]) + syncsafe(len(body)) + body


def run(cmd):
    subprocess.run(cmd, check=True)


def make_tone(tmp):
    tone = os.path.join(tmp, "tone.mp3")
    run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i",
         "sine=frequency=440:sample_rate=44100:duration=1", "-ac", "1",
         "-c:a", "libmp3lame", "-b:a", "32k", "-write_id3v2", "0", "-write_xing", "1", tone])
    _, audio = split_tag(tone)
    return audio


def make_art(tmp):
    """A 64px JPEG and PNG of a two-colour square."""
    ppm = os.path.join(tmp, "art.ppm")
    w = h = 64
    pixels = bytearray()
    for y in range(h):
        for x in range(w):
            pixels += bytes([25, 130, 230]) if (x < 32) == (y < 32) else bytes([230, 60, 25])
    open(ppm, "wb").write(b"P6\n%d %d\n255\n" % (w, h) + pixels)
    jpg = os.path.join(tmp, "art.jpg")
    png = os.path.join(tmp, "art.png")
    run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "70", ppm, "--out", jpg])
    run(["sips", "-s", "format", "png", ppm, "--out", png])
    return open(jpg, "rb").read(), open(png, "rb").read()


def write(name, data):
    path = os.path.join(OUT, name)
    open(path, "wb").write(data)
    print(f"{name}: {len(data)} bytes")


def splice_real(name, source, audio, replacements=()):
    tag, _ = split_tag(source)
    if not tag:
        sys.exit(f"{source} has no ID3 tag")
    for old, new in replacements:
        old, new = old.encode("latin-1"), new.encode("latin-1")
        assert len(old) == len(new), (old, new)
        assert old in tag, old
        tag = tag.replace(old, new)
    write(name, tag + audio)


def make_ffmpeg_chapters(tmp, tone_audio, jpg):
    tone = os.path.join(tmp, "tone-only.mp3")
    open(tone, "wb").write(tone_audio)
    art = os.path.join(tmp, "cover.jpg")
    open(art, "wb").write(jpg)
    meta = os.path.join(tmp, "meta.txt")
    open(meta, "w", encoding="utf-8").write(
        ";FFMETADATA1\n"
        "title=Fixture Episode – “ffmpeg”\n"
        "album=Fixture Show\n"
        "artist=Fixture Artist\n"
        "[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=400\ntitle=Opening\n"
        "[CHAPTER]\nTIMEBASE=1/1000\nSTART=400\nEND=1000\ntitle=Ünïcödé — closing\n"
    )
    for version in ("3", "4"):
        out = os.path.join(OUT, f"ffmpeg-chapters-id3v2.{version}.mp3")
        run(["ffmpeg", "-v", "error", "-y", "-i", tone, "-i", art, "-i", meta,
             "-map", "0:a", "-map", "1:v", "-map_metadata", "2", "-c", "copy",
             "-id3v2_version", version, "-metadata:s:v", "title=Album cover",
             "-metadata:s:v", "comment=Cover (front)", "-write_id3v1", "0", out])
        print(f"{os.path.basename(out)}: {os.path.getsize(out)} bytes")


def make_legacy_chapterize(audio, png):
    """The shape Chapterize exported before September 2026: ID3v2.3 with UTF-8
    (encoding byte 3, which v2.3 does not define) in every text frame and PNG
    bytes inside APIC frames labelled image/jpeg."""
    def text(fid, s):
        return frame23(fid, b"\x03" + s.encode("utf-8"))

    def apic(kind):
        return frame23("APIC", b"\x00" + b"image/jpeg\x00" + bytes([kind]) + b"\x00" + png)

    def chap(element, start, end, title, with_art):
        sub = text("TIT2", title) + (apic(0) if with_art else b"")
        body = element.encode() + b"\x00" + struct.pack(">IIII", start, end, 0xFFFFFFFF, 0xFFFFFFFF) + sub
        return frame23("CHAP", body)

    ctoc = frame23("CTOC", b"toc\x00\x03\x02chp0\x00chp1\x00")
    frames = [
        frame23("TSSE", b"\x00Lavf60.3.100"),
        apic(3),
        text("TIT2", "Legacy “Chapterize” export"),
        text("TALB", "Legacy Show"),
        ctoc,
        chap("chp0", 0, 500, "Intro — with art", True),
        chap("chp1", 500, 1000, "Outro", False),
    ]
    write("legacy-chapterize-id3v2.3.mp3", tag23(frames) + audio)


def make_unsynchronised(audio, jpg):
    """A v2.3 tag with the unsynchronisation flag set and an extended header,
    the two header features most parsers (including the app's old library)
    ignore. The JPEG guarantees 0xFF bytes that need unsynchronising."""
    extended = struct.pack(">I", 6) + b"\x00\x00\x00\x00\x00\x00"
    frames = (
        frame23("TIT2", b"\x00Unsynchronised fixture")
        + frame23("COMM", b"\x00eng" + b"iTunSMPB\x00" + b" 00000000 00000210 000007BF 0000000009F2")
        + frame23("APIC", b"\x00image/jpeg\x00\x03\x00" + jpg)
    )
    body = extended + frames
    unsynced = bytearray()
    for b in body:
        unsynced.append(b)
        if b == 0xFF:
            unsynced.append(0x00)
    tag = b"ID3\x03\x00" + bytes([0x80 | 0x40]) + syncsafe(len(unsynced)) + bytes(unsynced)
    write("unsynchronised-extended-header-id3v2.3.mp3", tag + audio)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--apple", help="an MP3 exported by Final Cut Pro / iTunes (ID3v2.2 with iTunSMPB)")
    parser.add_argument("--adobe", help="an MP3 with an ID3v2.4 tag carrying an XMP PRIV frame")
    parser.add_argument("--lame", help="an MP3 with an ID3v2.3 tag carrying only a lame_params TSSE frame")
    args = parser.parse_args()

    os.makedirs(OUT, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        audio = make_tone(tmp)
        jpg, png = make_art(tmp)
        make_ffmpeg_chapters(tmp, audio, jpg)
        make_legacy_chapterize(audio, png)
        make_unsynchronised(audio, jpg)
        if args.apple:
            splice_real("apple-final-cut-id3v2.2.mp3", args.apple, audio, [
                ("Christopher Lawley", "Fixture Composer  "),
                ("This video is about CF EP 113", "This video is about Fixture 1"),
                ("CF EP 113", "Fixture 1"),
            ])
        if args.adobe:
            # The XMP packet carries document/instance ids and a content
            # credentials manifest id; zero them, keeping the byte layout.
            tag, _ = split_tag(args.adobe)
            import re
            ids = sorted(set(re.findall(rb"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", tag)))
            splice_real("adobe-xmp-id3v2.4.mp3", args.adobe, audio,
                        [(i.decode(), "00000000-0000-0000-0000-000000000000") for i in ids])
        if args.lame:
            splice_real("lame-params-id3v2.3.mp3", args.lame, audio)


if __name__ == "__main__":
    main()
