#!/usr/bin/env python3
"""
Builds the screenshot demo library (ChapterPod/ScreenshotDemo/) from Matt's
real shows, Comfort Zone and A Better Computer, so the App Store screenshots
show the app editing real episodes.

    python3 scripts/make_demo_library.py [cache_dir]

Everything comes from public sources: the two RSS feeds, the iTunes lookup
API (track ids, Apple Podcasts links), the Apple Podcasts web page (star
rating), and the episodes' own MP3s. Chapters, chapter art and links are read
from each MP3's ID3 tag (they were exported with Chapterize). The audio is
re-encoded to 8 kbps mono with `lame` so durations and the Mac waveform are
real but the files stay small. Release builds never bundle any of it
(EXCLUDED_SOURCE_FILE_NAMES matches Demo*).

The transcript for the episode being edited is made on device by
scripts/demo_transcribe.swift (SpeechTranscriber, the same engine the app
uses) over the first 15 minutes, then host names are corrected. Compile it
once with `swiftc -O -o <cache>/transcribe scripts/demo_transcribe.swift`;
this script runs it if the transcript is not cached yet.

Needs: curl-free (urllib only), Pillow, lame and ffmpeg on PATH.
"""
import html
import io
import json
import os
import re
import struct
import subprocess
import sys
import urllib.request
import xml.etree.ElementTree as ET
from email.utils import parsedate_to_datetime
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "ChapterPod" / "ScreenshotDemo"
CACHE = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "build" / "demo-library-cache"
UA = {"User-Agent": "Mozilla/5.0 (Macintosh) Chapterize-demo-builder"}
NS = {"itunes": "http://www.itunes.com/dtds/podcast-1.0.dtd",
      "podcast": "https://podcastindex.org/namespace/1.0"}

SHOWS = [
    dict(key="comfortzone", itunes_id=1749879483, feed="https://anchor.fm/s/116714af0/podcast/rss"),
    dict(key="abettercomputer", itunes_id=1879814844, feed="https://feeds.simplecast.com/kULRmujj"),
]

# The episodes in the library, first one is the one being edited. Matched by
# title in the show's feed.
DOCUMENTS = [
    dict(key="rebooted", show="comfortzone", title="We Just Rebooted the Show and I Already Quit", transcript=True),
    dict(key="french", show="comfortzone", title="The French Version Has No Holes"),
    dict(key="parakeet", show="abettercomputer", title="I made Parakeet 3x faster"),
]

# Speech recognition's spellings of the hosts, corrected.
NAME_FIXES = {
    r"\bChristopher Lally\b": "Christopher Lawley",
    r"\bLally\b": "Lawley",
    r"\bBercheler\b": "Birchler",
    r"\bBirchl[ae]r\b": "Birchler",
    r"\b(?:Neelian|Nelian|Nileane|Nilean|Nilian|Neelean)\b": "Niléane",
}


def get(url, headers=None):
    req = urllib.request.Request(url, headers={**UA, **(headers or {})})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()


def cached(name, url):
    path = CACHE / name
    if not path.exists():
        print(f"  fetching {name}")
        path.write_bytes(get(url))
    return path


# ---------------------------------------------------------------- ID3 chapters

def _syncsafe(b):
    return ((b[0] & 127) << 21) | ((b[1] & 127) << 14) | ((b[2] & 127) << 7) | (b[3] & 127)


def _frames(data, version):
    i, out = 0, []
    while i + 10 <= len(data) and data[i] != 0:
        fid = data[i:i + 4].decode("latin-1")
        size = _syncsafe(data[i + 4:i + 8]) if version == 4 else struct.unpack(">I", data[i + 4:i + 8])[0]
        out.append((fid, data[i + 10:i + 10 + size]))
        i += 10 + size
    return out


def _after_terminator(enc, b):
    """Bytes after the first encoded null (a description) in a frame body."""
    if enc in (1, 2):
        k = 0
        while b[k:k + 2] != b"\x00\x00" or k % 2:
            k += 1
        return b[k + 2:]
    return b[b.index(0) + 1:]


def _text(body):
    enc, b = body[0], body[1:]
    codec = {0: "latin-1", 1: "utf-16", 2: "utf-16-be", 3: "utf-8"}[enc]
    return b.decode(codec, "ignore").rstrip("\x00").strip()


def read_chapters(url):
    head = get(url, {"Range": "bytes=0-9"})
    if head[:3] != b"ID3":
        return []
    size, version = _syncsafe(head[6:10]), head[3]
    tag = get(url, {"Range": f"bytes=10-{size + 9}"})
    chapters = []
    for fid, body in _frames(tag, version):
        if fid != "CHAP":
            continue
        z = body.index(0)
        chapter = dict(start=struct.unpack(">I", body[z + 1:z + 5])[0] / 1000, title="", link=None, image=None)
        for sid, sb in _frames(body[z + 17:], version):
            if sid == "TIT2":
                chapter["title"] = _text(sb)
            elif sid == "WXXX":
                chapter["link"] = _after_terminator(sb[0], sb[1:]).decode("latin-1").rstrip("\x00")
            elif sid == "APIC":
                mime_end = sb.index(0, 1)
                chapter["image"] = _after_terminator(sb[0], sb[mime_end + 2:])
        chapters.append(chapter)
    return sorted(chapters, key=lambda c: c["start"])


# ---------------------------------------------------------------- helpers

def jpeg(data, max_px, path):
    im = Image.open(io.BytesIO(data)).convert("RGB")
    im.thumbnail((max_px, max_px), Image.LANCZOS)
    im.save(path, "JPEG", quality=88)


def plain(text):
    text = re.sub(r"<br\s*/?>|</p>|</li>", "\n", text or "")
    text = html.unescape(re.sub(r"<[^>]+>", "", text))
    return re.sub(r"\n{3,}", "\n\n", text).strip()


def rating(itunes_id):
    page = get(f"https://podcasts.apple.com/us/podcast/id{itunes_id}").decode("utf-8", "ignore")
    block = re.search(r'"aggregateRating":\{[^}]*\}', page)
    value = block and re.search(r'"ratingValue":\s*"?([\d.]+)', block.group(0))
    count = block and re.search(r'"(?:ratingCount|reviewCount)":\s*"?(\d+)', block.group(0))
    if value and count:
        return float(value.group(1)), int(count.group(1))
    return None, None


def duration_seconds(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)],
                         capture_output=True, text=True, check=True)
    return float(out.stdout.strip())


def transcript(doc_key, mp3):
    raw = CACHE / f"{doc_key}-transcript-raw.json"
    if not raw.exists():
        wav = CACHE / f"{doc_key}-15min.wav"
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(mp3), "-t", "900", "-ac", "1", "-ar", "16000", str(wav)],
                       check=True)
        tool = CACHE / "transcribe"
        if not tool.exists():
            subprocess.run(["swiftc", "-O", "-o", str(tool), str(ROOT / "scripts" / "demo_transcribe.swift")], check=True)
        subprocess.run([str(tool), str(wav), str(raw)], check=True)
    rows = json.load(open(raw))
    out = []
    for i, row in enumerate(rows):
        text = row["text"]
        for pattern, fix in NAME_FIXES.items():
            text = re.sub(pattern, fix, text)
        # The engine's end times cover only the first word; a line lasts
        # until the next one starts.
        end = rows[i + 1]["start"] if i + 1 < len(rows) else row["start"] + 4
        out.append(dict(start=round(row["start"], 2), end=round(max(end, row["start"] + 0.5), 2), text=text))
    return out


# ---------------------------------------------------------------- build

def main():
    CACHE.mkdir(parents=True, exist_ok=True)
    for old in OUT.glob("Demo*"):
        old.unlink()

    library = dict(shows=[], documents=[])
    items_by_show = {}
    for show in SHOWS:
        print(f"Show {show['key']}")
        feed = ET.parse(cached(f"{show['key']}.xml", show["feed"])).getroot().find("channel")
        lookup = json.loads(cached(f"{show['key']}-lookup.json",
                                   f"https://itunes.apple.com/lookup?id={show['itunes_id']}&entity=podcastEpisode&limit=60").read_bytes())["results"]
        collection, tracks = lookup[0], {r["trackName"]: r["trackId"] for r in lookup[1:]}
        art_name = f"DemoArtwork-{show['key']}.jpg"
        art_url = feed.find("itunes:image", NS).get("href")
        jpeg(cached(f"{show['key']}-art", art_url).read_bytes(), 1400, OUT / art_name)
        items = feed.findall("item")
        items_by_show[show["key"]] = items
        value, count = rating(show["itunes_id"])
        episodes = []
        for item in items[:12]:
            title = item.findtext("title").strip()
            hms = [int(p) for p in (item.findtext("itunes:duration", namespaces=NS) or "0").split(":")]
            seconds = sum(v * 60 ** i for i, v in enumerate(reversed(hms)))
            rss = item.findtext("description") or ""
            episodes.append(dict(
                guid=item.findtext("guid"), trackId=tracks.get(title, 0), title=title,
                description=plain(rss)[:600], rssDescription=rss,
                releaseDate=parsedate_to_datetime(item.findtext("pubDate")).isoformat(),
                durationMillis=seconds * 1000, episodeURL=item.find("enclosure").get("url")))
        library["shows"].append(dict(
            key=show["key"], podcastId=str(show["itunes_id"]), title=feed.findtext("title").strip(),
            artistName=collection["artistName"], feedURL=show["feed"], artwork=art_name, artworkURL=art_url,
            description=plain(feed.findtext("description"))[:800], genre=collection.get("primaryGenreName", "Technology"),
            applePodcastsURL=collection["collectionViewUrl"].split("?")[0],
            ratingAverage=value, ratingCount=count, episodes=episodes))
        print(f"  {len(episodes)} episodes, rating {value} ({count})")

    for doc in DOCUMENTS:
        print(f"Episode {doc['key']}")
        item = next(i for i in items_by_show[doc["show"]] if i.findtext("title").strip().startswith(doc["title"]))
        url = item.find("enclosure").get("url")
        chapters = read_chapters(url)
        full = cached(f"{doc['key']}.mp3", url)
        audio_name = f"DemoEpisode-{doc['key']}.mp3"
        subprocess.run(["lame", "--silent", "-m", "m", "-b", "8", "--resample", "8", str(full), str(OUT / audio_name)],
                       check=True)
        out_chapters = []
        for n, chapter in enumerate(chapters):
            image = None
            if chapter["image"]:
                image = f"DemoChapter-{doc['key']}-{n:02}.jpg"
                jpeg(chapter["image"], 512, OUT / image)
            out_chapters.append(dict(start=chapter["start"], title=chapter["title"], link=chapter["link"], image=image))
        entry = dict(key=doc["key"], show=doc["show"], title=item.findtext("title").strip(), audio=audio_name,
                     duration=round(duration_seconds(OUT / audio_name), 1), chapters=out_chapters)
        if doc.get("transcript"):
            entry["subtitles"] = transcript(doc["key"], full)
        library["documents"].append(entry)
        print(f"  {len(out_chapters)} chapters, {sum(1 for c in out_chapters if c['image'])} with art,"
              f" {len(entry.get('subtitles', []))} transcript lines")

    (OUT / "DemoLibrary.json").write_text(json.dumps(library, indent=1, ensure_ascii=False))
    print(f"Wrote {OUT / 'DemoLibrary.json'}")


if __name__ == "__main__":
    main()
