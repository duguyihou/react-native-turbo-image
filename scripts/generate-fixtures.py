#!/usr/bin/env python3
"""Generates the smoke test's image fixtures, and the demo lists' landscapes
(scenes/), into apps/example/fixtures/.

The fixtures are committed; rerun only to change one. Generated, not
downloaded, so they carry no third-party artwork. The real photos in pd/
come from scripts/import-pd-photos.py, which checks each licence.

Needs `sips` (macOS) for JPEG and `img2webp` (libwebp) for animated WebP.

Usage: python3 scripts/generate-fixtures.py
"""

import math
import pathlib
import random
import struct
import subprocess
import tempfile
import zlib

OUT = pathlib.Path(__file__).resolve().parent.parent / "apps/example/fixtures"

# --- PNG and APNG -----------------------------------------------------------


def chunk(kind: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def ihdr(width: int, height: int) -> bytes:
    # 8-bit RGB, no interlace.
    return chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))


def scanlines(rows: list[bytes]) -> bytes:
    # Filter type 0 (none) on every row: simple, and zlib does the rest.
    return zlib.compress(b"".join(b"\x00" + row for row in rows), 9)


def png(width: int, height: int, rows: list[bytes]) -> bytes:
    return b"\x89PNG\r\n\x1a\n" + ihdr(width, height) + chunk(b"IDAT", scanlines(rows)) + chunk(b"IEND", b"")


def apng(width: int, height: int, frames: list[list[bytes]], delay_ms: int) -> bytes:
    out = b"\x89PNG\r\n\x1a\n" + ihdr(width, height)
    out += chunk(b"acTL", struct.pack(">II", len(frames), 0))  # 0 = loop forever
    sequence = 0
    for index, rows in enumerate(frames):
        # Full-frame, no blending: each frame replaces the previous one.
        out += chunk(b"fcTL", struct.pack(">IIIIIHHBB", sequence, width, height, 0, 0, delay_ms, 1000, 0, 0))
        sequence += 1
        if index == 0:
            # The first frame doubles as the still image for plain PNG readers.
            out += chunk(b"IDAT", scanlines(rows))
        else:
            out += chunk(b"fdAT", struct.pack(">I", sequence) + scanlines(rows))
            sequence += 1
    return out + chunk(b"IEND", b"")


# --- GIF --------------------------------------------------------------------


def lzw(indices: bytes, min_code_size: int) -> bytes:
    """GIF's variable-width LZW, codes packed least significant bit first."""
    clear, end = 1 << min_code_size, (1 << min_code_size) + 1
    out, acc, bits = bytearray(), 0, 0

    def emit(code: int, size: int) -> None:
        nonlocal acc, bits
        acc |= code << bits
        bits += size
        while bits >= 8:
            out.append(acc & 0xFF)
            acc >>= 8
            bits -= 8

    table: dict[tuple[int, int], int] = {}
    next_code, size = end + 1, min_code_size + 1
    emit(clear, size)
    prefix = indices[0]
    for k in indices[1:]:
        if (prefix, k) in table:
            prefix = table[(prefix, k)]
            continue
        emit(prefix, size)
        table[(prefix, k)] = next_code
        next_code += 1
        # Widen once the code just assigned no longer fits (as the decoder does).
        if next_code > (1 << size) and size < 12:
            size += 1
        # Reset well before the 4096-entry limit, so width never hits 12 bits.
        if next_code == 4000:
            emit(clear, size)
            table.clear()
            next_code, size = end + 1, min_code_size + 1
        prefix = k
    emit(prefix, size)
    emit(end, size)
    if bits:
        out.append(acc & 0xFF)
    return bytes(out)


def gif(width: int, height: int, palette: list[tuple[int, int, int]], frames: list[bytes], delay_cs: int) -> bytes:
    bits = max(2, (len(palette) - 1).bit_length())
    table = b"".join(bytes(c) for c in palette) + b"\x00\x00\x00" * ((1 << bits) - len(palette))
    out = b"GIF89a" + struct.pack("<HHBBB", width, height, 0x80 | (bits - 1), 0, 0) + table
    out += b"\x21\xff\x0bNETSCAPE2.0\x03\x01\x00\x00\x00"  # loop forever
    for indices in frames:
        out += b"\x21\xf9\x04\x04" + struct.pack("<H", delay_cs) + b"\x00\x00"  # disposal: keep
        out += b"\x2c" + struct.pack("<HHHHB", 0, 0, width, height, 0) + bytes([bits])
        data = lzw(indices, bits)
        for i in range(0, len(data), 255):
            block = data[i : i + 255]
            out += bytes([len(block)]) + block
        out += b"\x00"
    return out + b"\x3b"


# --- pictures ---------------------------------------------------------------


def photo_rows(width: int, height: int) -> list[bytes]:
    """A smooth two-way gradient with soft bands: photo-like for a JPEG."""
    rows = []
    for y in range(height):
        g = 255 * y // (height - 1)
        band = 24 if (y * 16 // height) % 2 else 0
        rows.append(bytes(v for x in range(width) for v in (255 * x // (width - 1), g, 160 - band + (x * 8 // width) * 8)))
    return rows


# Demo scenes for the example's lists (`/scene/` in fixture-server.py): one
# landscape per index, so neighbouring rows look different and a recycled row
# showing another row's image is visible. Each scene is drawn from its own
# seed: a time of day picks the sky, then a sun or moon, three ridges that
# fade into the haze, and sometimes a lake that mirrors the sky.
SCENE_COUNT = 60

# (sky top, sky at the horizon, sun or moon, nearest ridge) per time of day.
SKIES = [
    ((52, 120, 210), (170, 210, 240), (255, 250, 220), (34, 70, 48)),  # noon
    ((250, 140, 90), (255, 210, 150), (255, 240, 190), (70, 40, 60)),  # dawn
    ((70, 40, 110), (240, 110, 80), (255, 200, 120), (40, 24, 40)),  # dusk
    ((10, 16, 40), (40, 60, 110), (235, 235, 245), (12, 16, 30)),  # night
    ((120, 160, 190), (215, 225, 230), (245, 245, 240), (60, 80, 90)),  # overcast
]


def mix(a: tuple[int, ...], b: tuple[int, ...], t: float) -> tuple[int, ...]:
    return tuple(round(x + (y - x) * t) for x, y in zip(a, b))


def scene_rows(width: int, height: int, index: int) -> list[bytes]:
    """A landscape for scene `index`: deterministic, photo-like for a JPEG."""
    rng = random.Random(index)
    top, horizon_color, light, near = SKIES[index % len(SKIES)]
    night = index % len(SKIES) == 3
    horizon = int(height * rng.uniform(0.55, 0.7))
    lake = rng.random() < 0.4
    sun_x, sun_y = rng.uniform(0.15, 0.85) * width, rng.uniform(0.15, 0.45) * height
    sun_r = rng.uniform(0.04, 0.08) * height

    # Each ridge is a sum of sines; the far ones are higher, paler and smoother.
    ridges = []
    for depth in range(3):
        base = horizon - (2 - depth) * height * 0.08
        waves = [(rng.uniform(0.5, 3.0) * (depth + 1), rng.uniform(0, 6.3), rng.uniform(8, 30) / (depth + 1))
                 for _ in range(3)]
        heights = [base - sum(a * math.sin(f * 2 * math.pi * x / width + p) for f, p, a in waves) - (2 - depth) * 20
                   for x in range(width)]
        color = mix(near, horizon_color, (2 - depth) * 0.35)
        ridges.append((heights, color))
    stars = {(rng.randrange(width), rng.randrange(horizon)) for _ in range(120)} if night else set()

    def land(x: int, y: int) -> tuple[int, ...]:
        """The scene without the lake: sky, sun or moon, then the ridges."""
        color = mix(top, horizon_color, min(1.0, y / horizon))
        d = math.hypot(x - sun_x, y - sun_y)
        if d < sun_r:
            color = light
        else:
            glow = max(0.0, 1 - (d - sun_r) / (sun_r * 4)) ** 2 * 0.6
            color = (255, 255, 255) if (x, y) in stars else mix(color, light, glow)
        for heights, ridge in ridges:
            if y >= heights[x]:
                # Lighter at the crest, as if lit from above.
                color = mix(ridge, (0, 0, 0), min(0.4, (y - heights[x]) / height))
        return color

    rows = []
    for y in range(height):
        row = bytearray()
        for x in range(width):
            if lake and y >= horizon:
                # Mirror the scene above the waterline, darker, with a ripple.
                mirror_y = max(0, 2 * horizon - y - 1 + int(2 * math.sin(y * 0.9 + x * 0.02)))
                row += bytes(mix(land(x, mirror_y), (20, 40, 60), 0.35))
            else:
                row += bytes(land(x, y))
        rows.append(bytes(row))
    return rows


PALETTE = [(24, 32, 56), (240, 196, 64), (230, 57, 70), (255, 255, 255)]


def ball_frame(width: int, height: int, step: int, steps: int) -> bytes:
    """Palette indices: a ball moving left to right over a striped floor."""
    radius = height // 5
    cx = radius + (width - 2 * radius) * step // (steps - 1)
    cy = height // 2
    out = bytearray()
    for y in range(height):
        for x in range(width):
            if (x - cx) ** 2 + (y - cy) ** 2 <= radius * radius:
                out.append(2 if (x - cx) + (y - cy) < 0 else 3)
            elif y > height * 4 // 5:
                out.append(1)
            else:
                out.append(0)
    return bytes(out)


def rgb_rows(width: int, indices: bytes) -> list[bytes]:
    flat = b"".join(bytes(PALETTE[i]) for i in indices)
    return [flat[i : i + width * 3] for i in range(0, len(flat), width * 3)]


GLYPHS = {
    "T": "11111 00100 00100 00100 00100 00100 00100",
    "U": "10001 10001 10001 10001 10001 10001 01110",
    "R": "11110 10001 10001 11110 10100 10010 10001",
    "B": "11110 10001 10001 11110 10001 10001 11110",
    "O": "01110 10001 10001 10001 10001 10001 01110",
    "I": "11111 00100 00100 00100 00100 00100 11111",
    "M": "10001 11011 10101 10101 10001 10001 10001",
    "A": "01110 10001 10001 11111 10001 10001 10001",
    "G": "01111 10000 10000 10111 10001 10001 01111",
    "E": "11111 10000 10000 11110 10000 10000 11111",
    "L": "10000 10000 10000 10000 10000 10000 11111",
    "V": "10001 10001 10001 10001 10001 01010 00100",
    "X": "10001 10001 01010 00100 01010 10001 10001",
    " ": "00000 00000 00000 00000 00000 00000 00000",
}


def text_rows(width: int, height: int, lines: list[str], scale: int) -> list[bytes]:
    """Black block capitals on white, for the Live Text scenario to find."""
    pixels = [[255] * width for _ in range(height)]
    line_height = 7 * scale + 3 * scale
    top = (height - line_height * len(lines) + 3 * scale) // 2
    for row, line in enumerate(lines):
        left = (width - len(line) * 6 * scale + scale) // 2
        for column, char in enumerate(line):
            for gy, bits in enumerate(GLYPHS[char].split()):
                for gx, bit in enumerate(bits):
                    if bit == "1":
                        for dy in range(scale):
                            y = top + row * line_height + gy * scale + dy
                            x = left + (column * 6 + gx) * scale
                            pixels[y][x : x + scale] = [0] * scale
    return [bytes(v for p in row for v in (p, p, p)) for row in pixels]


SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#182038"/>
  <circle cx="40" cy="40" r="24" fill="#e63946"/>
  <path d="M70 60 L90 20 L110 60 Z" fill="#f0c440"/>
</svg>
"""


def to_jpeg(png_bytes: bytes, name: str) -> None:
    with tempfile.NamedTemporaryFile(suffix=".png") as source:
        source.write(png_bytes)
        source.flush()
        subprocess.run(
            ["sips", "-s", "format", "jpeg", "-s", "formatOptions", "85", source.name, "--out", str(OUT / name)],
            check=True, stdout=subprocess.DEVNULL)


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)

    to_jpeg(png(600, 400, photo_rows(600, 400)), "photo-600x400.jpg")
    to_jpeg(png(3000, 2000, photo_rows(3000, 2000)), "photo-3000x2000.jpg")
    (OUT / "text-600x400.png").write_bytes(png(600, 400, text_rows(600, 400, ["TURBOIMAGE", "LIVE TEXT"], 8)))
    (OUT / "logo.svg").write_text(SVG)

    steps = 8
    (OUT / "anim-120x120.gif").write_bytes(
        gif(120, 120, PALETTE, [ball_frame(120, 120, s, steps) for s in range(steps)], delay_cs=10))
    # Large, for the downscaling scenario; two frames keep it quick and small.
    (OUT / "anim-1500x1000.gif").write_bytes(
        gif(1500, 1000, PALETTE, [ball_frame(1500, 1000, s, 2) for s in range(2)], delay_cs=50))
    (OUT / "anim-100x100.png").write_bytes(
        apng(100, 100, [rgb_rows(100, ball_frame(100, 100, s, steps)) for s in range(steps)], delay_ms=100))
    # Large, for the APNG memory test: decoded, its frames fill ~160 MB.
    # One flat red per frame (20, 40, ... 200) keeps the file tiny and lets
    # a test read the frame shown from one pixel.
    (OUT / "anim-1000x1000.png").write_bytes(
        apng(1000, 1000, [[bytes((20 * (f + 1), 0, 0)) * 1000] * 1000 for f in range(10)], delay_ms=100))

    with tempfile.TemporaryDirectory() as frames_dir:
        frames = []
        for s in range(steps):
            frame = pathlib.Path(frames_dir) / f"{s}.png"
            frame.write_bytes(png(160, 120, rgb_rows(160, ball_frame(160, 120, s, steps))))
            frames.append(str(frame))
        subprocess.run(
            ["img2webp", "-loop", "0", "-d", "100", "-lossless", *frames, "-o", str(OUT / "anim-160x120.webp")],
            check=True, stdout=subprocess.DEVNULL)

    scenes = OUT / "scenes"
    scenes.mkdir(exist_ok=True)
    for index in range(SCENE_COUNT):
        to_jpeg(png(600, 400, scene_rows(600, 400, index)), f"scenes/scene-{index:02}.jpg")

    for path in sorted(OUT.iterdir()):
        print(f"{path.stat().st_size:>8}  {path.name}")


if __name__ == "__main__":
    main()
