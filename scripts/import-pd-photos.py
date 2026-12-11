#!/usr/bin/env python3
"""Imports the example's public-domain demo photos into
apps/example/fixtures/pd/, which fixture-server.py serves as /pd/<slug>.jpg.

For each Wikimedia Commons file in PHOTOS it asks the Commons API for the
licence and refuses anything but public domain or CC0, so the repo still
carries no artwork it may not redistribute. It then downloads a 1920 px
thumbnail, centre-crops it to 1200x800 with `sips` (macOS), strips every
metadata segment (EXIF can hold GPS and camera serials) and writes
LICENSES.md with the source, author and licence of each.

The photos are committed; rerun only to change the set.

Usage: python3 scripts/import-pd-photos.py
"""

import html
import json
import pathlib
import re
import subprocess
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

OUT = pathlib.Path(__file__).resolve().parent.parent / "apps/example/fixtures/pd"
API = "https://commons.wikimedia.org/w/api.php"
# A generic client name: Commons asks automated clients to identify themselves.
USER_AGENT = "turbo-image-fixtures/1.0 (generic)"
ALLOWED_LICENCES = {"Public domain", "CC0"}
WIDTH, HEIGHT = 1200, 800
THUMB_WIDTH = 1920

# slug -> Commons file name. Chosen for variety: landscapes, wildlife,
# plants, space. No people, logos or text.
PHOTOS = {
    "glacier-sunset": "Spring Sunset over Glacier National Park (48490364537).jpg",
    "glacier-snow": "Glacier National Park May snow 5-1-2014 (13904735699).jpg",
    "black-bear": "Black bear in Glacier National Park (33073655442).jpg",
    "waterton-lakes": "Waterton Lakes National Park (48490188676).jpg",
    "golden-eagle": "Golden eagle on Seedskadee National Wildlife Refuge (35018873505).jpg",
    "sage-grouse": "Greater sage-grouse on Seedskadee National Wildlife Refuge (52800006007).jpg",
    "sage-steppe": "Sage steppe at sunset on Arapaho National Wildlife Refuge (48190130881).jpg",
    "iss": "STS-135 final flyaround of ISS 1.jpg",
    "flower": "Flower in Penvenan.jpg",
    "butterfly": "Catopsilia pomona 3 by kadavoor.jpg",
}


def fetch(url: str) -> bytes:
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                return response.read()
        except urllib.error.HTTPError as error:
            if error.code != 429 or attempt == 3:
                raise
            time.sleep(int(error.headers.get("Retry-After") or 30))
    raise AssertionError("unreachable")


def plain(markup: str) -> str:
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", "", markup or ""))).strip()


def file_info(name: str) -> dict:
    query = urllib.parse.urlencode({
        "action": "query", "format": "json", "titles": f"File:{name}", "prop": "imageinfo",
        "iiprop": "url|extmetadata", "iiextmetadatafilter": "LicenseShortName|Artist",
        # One of the thumbnail widths Commons pre-renders (https://w.wiki/GHai);
        # it asks scripts not to download originals.
        "iiurlwidth": THUMB_WIDTH,
    })
    pages = json.loads(fetch(f"{API}?{query}"))["query"]["pages"]
    info = next(iter(pages.values()))["imageinfo"][0]
    meta = info["extmetadata"]
    return {
        "url": info["thumburl"],
        "page": info["descriptionurl"],
        "licence": meta["LicenseShortName"]["value"],
        "artist": plain(meta.get("Artist", {}).get("value", "")),
    }


def strip_metadata(jpeg: bytes) -> bytes:
    """Drops APPn (except APP0/JFIF) and COM segments; keeps the image data."""
    assert jpeg[:2] == b"\xff\xd8", "not a JPEG"
    out, i = bytearray(jpeg[:2]), 2
    while i < len(jpeg):
        marker = jpeg[i + 1]
        if marker == 0xDA:  # start of scan: the rest is image data
            out += jpeg[i:]
            break
        length = int.from_bytes(jpeg[i + 2 : i + 4], "big")
        if not (0xE1 <= marker <= 0xEF or marker == 0xFE):
            out += jpeg[i : i + 2 + length]
        i += 2 + length
    return bytes(out)


def crop_to_jpeg(original: bytes, destination: pathlib.Path) -> None:
    with tempfile.TemporaryDirectory() as work:
        source = pathlib.Path(work) / "source.jpg"
        source.write_bytes(original)
        png = pathlib.Path(work) / "frame.png"
        run = lambda *args: subprocess.run(["sips", *args], check=True, capture_output=True, text=True)
        run("-s", "format", "png", str(source), "--out", str(png))
        sizes = run("-g", "pixelWidth", "-g", "pixelHeight", str(png)).stdout
        width, height = (int(v) for v in re.findall(r"pixel(?:Width|Height): (\d+)", sizes))
        # Scale the short side to fit, then centre-crop the long one.
        if width * HEIGHT > height * WIDTH:
            run("--resampleHeight", str(HEIGHT), str(png))
        else:
            run("--resampleWidth", str(WIDTH), str(png))
        run("--cropToHeightWidth", str(HEIGHT), str(WIDTH), str(png))
        jpeg = pathlib.Path(work) / "out.jpg"
        run("-s", "format", "jpeg", "-s", "formatOptions", "75", str(png), "--out", str(jpeg))
        destination.write_bytes(strip_metadata(jpeg.read_bytes()))


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    rows = []
    for slug, name in PHOTOS.items():
        info = file_info(name)
        if info["licence"] not in ALLOWED_LICENCES:
            raise SystemExit(f"{name}: licence is {info['licence']!r}, not public domain or CC0")
        crop_to_jpeg(fetch(info["url"]), OUT / f"{slug}.jpg")
        rows.append(f"| `{slug}.jpg` | [{name}]({info['page']}) | {info['artist'] or 'unknown'} | {info['licence']} |")
        print(f"{(OUT / f'{slug}.jpg').stat().st_size:>8}  {slug}.jpg  ({info['licence']})")
        time.sleep(1)  # Be gentle with the Commons servers.

    (OUT / "LICENSES.md").write_text(
        "# Demo photos\n\n"
        "Public-domain and CC0 photos from Wikimedia Commons, for the example app's\n"
        "Gallery and Detail screens. Cropped to 1200×800 with their metadata removed\n"
        "by `scripts/import-pd-photos.py`, which also checked each licence below.\n\n"
        "| File | Source | Author | Licence |\n|---|---|---|---|\n" + "\n".join(rows) + "\n")


if __name__ == "__main__":
    main()
