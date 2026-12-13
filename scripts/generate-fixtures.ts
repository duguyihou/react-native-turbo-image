// Generates the smoke test's image fixtures, and the demo lists' landscapes
// (scenes/), into apps/example/fixtures/.
//
// The fixtures are committed; rerun only to change one. Generated, not
// downloaded, so they carry no third-party artwork. The real photos in pd/
// come from scripts/import-pd-photos.ts, which checks each licence.
//
// Needs `sips` (macOS) for JPEG and `img2webp` (libwebp) for animated WebP.
//
// Usage: bun scripts/generate-fixtures.ts

import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { crc32, deflateSync } from 'node:zlib';

const OUT = join(import.meta.dirname, '../apps/example/fixtures');

// A row of pixels: 8-bit RGB triplets for PNG, palette indices for GIF.
type Rows = Buffer[];
type Color = readonly number[];

function u32be(value: number): Buffer {
  const out = Buffer.alloc(4);
  out.writeUInt32BE(value);
  return out;
}

function u16(value: number, endian: 'BE' | 'LE'): Buffer {
  const out = Buffer.alloc(2);
  if (endian === 'BE') out.writeUInt16BE(value);
  else out.writeUInt16LE(value);
  return out;
}

// --- PNG and APNG -----------------------------------------------------------

function chunk(kind: string, data: Buffer): Buffer {
  const body = Buffer.concat([Buffer.from(kind, 'latin1'), data]);
  return Buffer.concat([u32be(data.length), body, u32be(crc32(body))]);
}

function ihdr(width: number, height: number): Buffer {
  // 8-bit RGB, no interlace.
  return chunk('IHDR', Buffer.concat([u32be(width), u32be(height), Buffer.from([8, 2, 0, 0, 0])]));
}

function scanlines(rows: Rows): Buffer {
  // Filter type 0 (none) on every row: simple, and zlib does the rest.
  // The compressed bytes depend on the runtime's zlib build, not only on the
  // pixels: Bun's matches the zlib the committed PNGs were made with on every
  // fixture but text-600x400.png, which comes out 4 bytes smaller with the
  // same pixels. Rewriting that file on a rerun is harmless.
  return deflateSync(Buffer.concat(rows.flatMap((row) => [Buffer.from([0]), row])), { level: 9 });
}

const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

function png(width: number, height: number, rows: Rows): Buffer {
  return Buffer.concat([
    PNG_SIGNATURE,
    ihdr(width, height),
    chunk('IDAT', scanlines(rows)),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

function apng(width: number, height: number, frames: Rows[], delayMs: number): Buffer {
  const out = [PNG_SIGNATURE, ihdr(width, height)];
  out.push(chunk('acTL', Buffer.concat([u32be(frames.length), u32be(0)]))); // 0 = loop forever
  let sequence = 0;
  frames.forEach((rows, index) => {
    // Full-frame, no blending: each frame replaces the previous one.
    const control = Buffer.concat([
      u32be(sequence),
      u32be(width),
      u32be(height),
      u32be(0),
      u32be(0),
      u16(delayMs, 'BE'),
      u16(1000, 'BE'),
      Buffer.from([0, 0]),
    ]);
    out.push(chunk('fcTL', control));
    sequence += 1;
    if (index === 0) {
      // The first frame doubles as the still image for plain PNG readers.
      out.push(chunk('IDAT', scanlines(rows)));
    } else {
      out.push(chunk('fdAT', Buffer.concat([u32be(sequence), scanlines(rows)])));
      sequence += 1;
    }
  });
  out.push(chunk('IEND', Buffer.alloc(0)));
  return Buffer.concat(out);
}

// --- GIF --------------------------------------------------------------------

// GIF's variable-width LZW, codes packed least significant bit first.
function lzw(indices: Buffer, minCodeSize: number): Buffer {
  const clear = 1 << minCodeSize;
  const end = clear + 1;
  const out: number[] = [];
  let acc = 0;
  let bits = 0;

  const emit = (code: number, size: number) => {
    acc |= code << bits;
    bits += size;
    while (bits >= 8) {
      out.push(acc & 0xff);
      acc >>= 8;
      bits -= 8;
    }
  };

  // Keyed by `prefix * 256 + k`: a palette index always fits in a byte.
  const table = new Map<number, number>();
  let nextCode = end + 1;
  let size = minCodeSize + 1;
  emit(clear, size);
  let prefix = indices[0]!;
  for (const k of indices.subarray(1)) {
    const known = table.get(prefix * 256 + k);
    if (known !== undefined) {
      prefix = known;
      continue;
    }
    emit(prefix, size);
    table.set(prefix * 256 + k, nextCode);
    nextCode += 1;
    // Widen once the code just assigned no longer fits (as the decoder does).
    if (nextCode > 1 << size && size < 12) size += 1;
    // Reset well before the 4096-entry limit, so width never hits 12 bits.
    if (nextCode === 4000) {
      emit(clear, size);
      table.clear();
      nextCode = end + 1;
      size = minCodeSize + 1;
    }
    prefix = k;
  }
  emit(prefix, size);
  emit(end, size);
  if (bits) out.push(acc & 0xff);
  return Buffer.from(out);
}

function gif(
  width: number,
  height: number,
  palette: Color[],
  frames: Buffer[],
  delayCs: number
): Buffer {
  const bits = Math.max(2, (palette.length - 1).toString(2).length);
  const table = Buffer.concat([
    Buffer.from(palette.flat()),
    Buffer.alloc(3 * ((1 << bits) - palette.length)),
  ]);
  const out = [
    Buffer.from('GIF89a', 'latin1'),
    u16(width, 'LE'),
    u16(height, 'LE'),
    Buffer.from([0x80 | (bits - 1), 0, 0]),
    table,
  ];
  out.push(Buffer.from('\x21\xff\x0bNETSCAPE2.0\x03\x01\x00\x00\x00', 'latin1')); // loop forever
  for (const indices of frames) {
    out.push(Buffer.from([0x21, 0xf9, 0x04, 0x04]), u16(delayCs, 'LE'), Buffer.from([0, 0])); // disposal: keep
    out.push(Buffer.from([0x2c]), u16(0, 'LE'), u16(0, 'LE'), u16(width, 'LE'), u16(height, 'LE'));
    out.push(Buffer.from([0, bits]));
    const data = lzw(indices, bits);
    for (let i = 0; i < data.length; i += 255) {
      const block = data.subarray(i, i + 255);
      out.push(Buffer.from([block.length]), block);
    }
    out.push(Buffer.from([0]));
  }
  out.push(Buffer.from([0x3b]));
  return Buffer.concat(out);
}

// --- pictures ---------------------------------------------------------------

// A smooth two-way gradient with soft bands: photo-like for a JPEG.
function photoRows(width: number, height: number): Rows {
  const rows: Rows = [];
  for (let y = 0; y < height; y++) {
    const g = Math.floor((255 * y) / (height - 1));
    const band = Math.floor((y * 16) / height) % 2 ? 24 : 0;
    const row = Buffer.alloc(width * 3);
    for (let x = 0; x < width; x++) {
      row[3 * x] = Math.floor((255 * x) / (width - 1));
      row[3 * x + 1] = g;
      row[3 * x + 2] = 160 - band + Math.floor((x * 8) / width) * 8;
    }
    rows.push(row);
  }
  return rows;
}

// The scenes were first drawn by a Python script seeded through
// `random.Random(index)`. This is CPython's generator, ported so the
// committed scenes still reproduce byte for byte: MT19937 seeded with
// `init_by_array` over the seed's 32-bit words, `random()` built from two
// draws (27 + 26 bits), and `randrange` by rejection over `getrandbits`.
class PythonRandom {
  private readonly state = new Uint32Array(624);
  private index = 624;

  constructor(seed: number) {
    // CPython splits abs(seed) into 32-bit words, least significant first;
    // 0 still yields one word. The scene seeds fit in one.
    const key = [Math.abs(seed) >>> 0];
    const mt = this.state;
    mt[0] = 19650218;
    for (let i = 1; i < 624; i++) {
      mt[i] = Math.imul(1812433253, mt[i - 1]! ^ (mt[i - 1]! >>> 30)) + i;
    }
    let i = 1;
    let j = 0;
    for (let k = Math.max(624, key.length); k; k--) {
      mt[i] = (mt[i]! ^ Math.imul(mt[i - 1]! ^ (mt[i - 1]! >>> 30), 1664525)) + key[j]! + j;
      i++;
      j++;
      if (i >= 624) {
        mt[0] = mt[623]!;
        i = 1;
      }
      if (j >= key.length) j = 0;
    }
    for (let k = 623; k; k--) {
      mt[i] = (mt[i]! ^ Math.imul(mt[i - 1]! ^ (mt[i - 1]! >>> 30), 1566083941)) - i;
      i++;
      if (i >= 624) {
        mt[0] = mt[623]!;
        i = 1;
      }
    }
    mt[0] = 0x80000000;
  }

  private uint32(): number {
    const mt = this.state;
    if (this.index >= 624) {
      for (let k = 0; k < 624; k++) {
        const y = (mt[k]! & 0x80000000) | (mt[(k + 1) % 624]! & 0x7fffffff);
        mt[k] = mt[(k + 397) % 624]! ^ (y >>> 1) ^ (y & 1 ? 0x9908b0df : 0);
      }
      this.index = 0;
    }
    let y = mt[this.index++]!;
    y ^= y >>> 11;
    y ^= (y << 7) & 0x9d2c5680;
    y ^= (y << 15) & 0xefc60000;
    y ^= y >>> 18;
    return y >>> 0;
  }

  random(): number {
    const a = this.uint32() >>> 5;
    const b = this.uint32() >>> 6;
    return (a * 67108864 + b) * (1 / 9007199254740992);
  }

  uniform(a: number, b: number): number {
    return a + (b - a) * this.random();
  }

  // Only for 0 < n < 2^32, which is all the scenes need.
  randrange(n: number): number {
    const k = n.toString(2).length;
    let r = this.uint32() >>> (32 - k);
    while (r >= n) r = this.uint32() >>> (32 - k);
    return r;
  }
}

// Python's `round`: halves go to the even neighbour, unlike `Math.round`.
function roundHalfEven(value: number): number {
  const floor = Math.floor(value);
  const fraction = value - floor;
  if (fraction !== 0.5) return fraction < 0.5 ? floor : floor + 1;
  return floor % 2 === 0 ? floor : floor + 1;
}

// Demo scenes for the example's lists (`/scene/` in fixture-server.ts): one
// landscape per index, so neighbouring rows look different and a recycled row
// showing another row's image is visible. Each scene is drawn from its own
// seed: a time of day picks the sky, then a sun or moon, three ridges that
// fade into the haze, and sometimes a lake that mirrors the sky.
const SCENE_COUNT = 60;

// (sky top, sky at the horizon, sun or moon, nearest ridge) per time of day.
const SKIES: [Color, Color, Color, Color][] = [
  [
    [52, 120, 210],
    [170, 210, 240],
    [255, 250, 220],
    [34, 70, 48],
  ], // noon
  [
    [250, 140, 90],
    [255, 210, 150],
    [255, 240, 190],
    [70, 40, 60],
  ], // dawn
  [
    [70, 40, 110],
    [240, 110, 80],
    [255, 200, 120],
    [40, 24, 40],
  ], // dusk
  [
    [10, 16, 40],
    [40, 60, 110],
    [235, 235, 245],
    [12, 16, 30],
  ], // night
  [
    [120, 160, 190],
    [215, 225, 230],
    [245, 245, 240],
    [60, 80, 90],
  ], // overcast
];

function mix(a: Color, b: Color, t: number): Color {
  return a.map((x, i) => roundHalfEven(x + (b[i]! - x) * t));
}

// A landscape for scene `index`: deterministic, photo-like for a JPEG.
function sceneRows(width: number, height: number, index: number): Rows {
  const rng = new PythonRandom(index);
  const [top, horizonColor, light, near] = SKIES[index % SKIES.length]!;
  const night = index % SKIES.length === 3;
  // The draws below must stay in this order: each scene is its seed's sequence.
  const horizon = Math.trunc(height * rng.uniform(0.55, 0.7));
  const lake = rng.random() < 0.4;
  const sunX = rng.uniform(0.15, 0.85) * width;
  const sunY = rng.uniform(0.15, 0.45) * height;
  const sunR = rng.uniform(0.04, 0.08) * height;

  // Each ridge is a sum of sines; the far ones are higher, paler and smoother.
  const ridges: { heights: number[]; color: Color }[] = [];
  for (let depth = 0; depth < 3; depth++) {
    const base = horizon - (2 - depth) * height * 0.08;
    const waves = Array.from({ length: 3 }, () => {
      const f = rng.uniform(0.5, 3.0) * (depth + 1);
      const p = rng.uniform(0, 6.3);
      const a = rng.uniform(8, 30) / (depth + 1);
      return { f, p, a };
    });
    const heights = Array.from(
      { length: width },
      (_, x) =>
        base -
        waves.reduce(
          (sum, { f, p, a }) => sum + a * Math.sin((f * 2 * Math.PI * x) / width + p),
          0
        ) -
        (2 - depth) * 20
    );
    ridges.push({ heights, color: mix(near, horizonColor, (2 - depth) * 0.35) });
  }
  // Stars are keyed by `y * width + x`; only membership matters.
  const stars = new Set<number>();
  if (night) {
    for (let i = 0; i < 120; i++) {
      const x = rng.randrange(width);
      const y = rng.randrange(horizon);
      stars.add(y * width + x);
    }
  }

  // The scene without the lake: sky, sun or moon, then the ridges.
  const land = (x: number, y: number): Color => {
    let color = mix(top, horizonColor, Math.min(1.0, y / horizon));
    const d = Math.hypot(x - sunX, y - sunY);
    if (d < sunR) {
      color = light;
    } else {
      const glow = Math.max(0.0, 1 - (d - sunR) / (sunR * 4)) ** 2 * 0.6;
      color = stars.has(y * width + x) ? [255, 255, 255] : mix(color, light, glow);
    }
    for (const { heights, color: ridge } of ridges) {
      if (y >= heights[x]!) {
        // Lighter at the crest, as if lit from above.
        color = mix(ridge, [0, 0, 0], Math.min(0.4, (y - heights[x]!) / height));
      }
    }
    return color;
  };

  const rows: Rows = [];
  for (let y = 0; y < height; y++) {
    const row = Buffer.alloc(width * 3);
    for (let x = 0; x < width; x++) {
      let color: Color;
      if (lake && y >= horizon) {
        // Mirror the scene above the waterline, darker, with a ripple.
        const ripple = Math.trunc(2 * Math.sin(y * 0.9 + x * 0.02));
        const mirrorY = Math.max(0, 2 * horizon - y - 1 + ripple);
        color = mix(land(x, mirrorY), [20, 40, 60], 0.35);
      } else {
        color = land(x, y);
      }
      row.set(color, 3 * x);
    }
    rows.push(row);
  }
  return rows;
}

const PALETTE: Color[] = [
  [24, 32, 56],
  [240, 196, 64],
  [230, 57, 70],
  [255, 255, 255],
];

// Palette indices: a ball moving left to right over a striped floor.
function ballFrame(width: number, height: number, step: number, steps: number): Buffer {
  const radius = Math.floor(height / 5);
  const cx = radius + Math.floor(((width - 2 * radius) * step) / (steps - 1));
  const cy = Math.floor(height / 2);
  const out = Buffer.alloc(width * height);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      let index = 0;
      if ((x - cx) ** 2 + (y - cy) ** 2 <= radius * radius) {
        index = x - cx + (y - cy) < 0 ? 2 : 3;
      } else if (y > Math.floor((height * 4) / 5)) {
        index = 1;
      }
      out[y * width + x] = index;
    }
  }
  return out;
}

function rgbRows(width: number, indices: Buffer): Rows {
  const flat = Buffer.from([...indices].flatMap((i) => PALETTE[i]!));
  const rows: Rows = [];
  for (let i = 0; i < flat.length; i += width * 3) rows.push(flat.subarray(i, i + width * 3));
  return rows;
}

const GLYPHS: Record<string, string> = {
  T: '11111 00100 00100 00100 00100 00100 00100',
  U: '10001 10001 10001 10001 10001 10001 01110',
  R: '11110 10001 10001 11110 10100 10010 10001',
  B: '11110 10001 10001 11110 10001 10001 11110',
  O: '01110 10001 10001 10001 10001 10001 01110',
  I: '11111 00100 00100 00100 00100 00100 11111',
  M: '10001 11011 10101 10101 10001 10001 10001',
  A: '01110 10001 10001 11111 10001 10001 10001',
  G: '01111 10000 10000 10111 10001 10001 01111',
  E: '11111 10000 10000 11110 10000 10000 11111',
  L: '10000 10000 10000 10000 10000 10000 11111',
  V: '10001 10001 10001 10001 10001 01010 00100',
  X: '10001 10001 01010 00100 01010 10001 10001',
  ' ': '00000 00000 00000 00000 00000 00000 00000',
};

// Black block capitals on white, for the Live Text scenario to find.
function textRows(width: number, height: number, lines: string[], scale: number): Rows {
  const pixels = Array.from({ length: height }, () => Buffer.alloc(width * 3, 255));
  const lineHeight = 7 * scale + 3 * scale;
  const top = Math.floor((height - lineHeight * lines.length + 3 * scale) / 2);
  lines.forEach((line, row) => {
    const left = Math.floor((width - line.length * 6 * scale + scale) / 2);
    [...line].forEach((char, column) => {
      GLYPHS[char]!.split(' ').forEach((bits, gy) => {
        [...bits].forEach((bit, gx) => {
          if (bit !== '1') return;
          for (let dy = 0; dy < scale; dy++) {
            const y = top + row * lineHeight + gy * scale + dy;
            const x = left + (column * 6 + gx) * scale;
            pixels[y]!.fill(0, 3 * x, 3 * (x + scale));
          }
        });
      });
    });
  });
  return pixels;
}

const SVG = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#182038"/>
  <circle cx="40" cy="40" r="24" fill="#e63946"/>
  <path d="M70 60 L90 20 L110 60 Z" fill="#f0c440"/>
</svg>
`;

// Runs a tool with its stdout silenced; a non-zero exit throws.
function run(command: string, args: string[]): void {
  execFileSync(command, args, { stdio: ['inherit', 'ignore', 'inherit'] });
}

// Runs `body` in a fresh temporary directory and removes it afterwards.
function withTempDir(body: (dir: string) => void): void {
  const dir = mkdtempSync(join(tmpdir(), 'generate-fixtures-'));
  try {
    body(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function toJpeg(pngBytes: Buffer, name: string): void {
  withTempDir((dir) => {
    const source = join(dir, 'source.png');
    writeFileSync(source, pngBytes);
    run('sips', [
      '-s',
      'format',
      'jpeg',
      '-s',
      'formatOptions',
      '85',
      source,
      '--out',
      join(OUT, name),
    ]);
  });
}

mkdirSync(OUT, { recursive: true });

toJpeg(png(600, 400, photoRows(600, 400)), 'photo-600x400.jpg');
toJpeg(png(3000, 2000, photoRows(3000, 2000)), 'photo-3000x2000.jpg');
writeFileSync(
  join(OUT, 'text-600x400.png'),
  png(600, 400, textRows(600, 400, ['TURBOIMAGE', 'LIVE TEXT'], 8))
);
writeFileSync(join(OUT, 'logo.svg'), SVG);

const steps = 8;
const range = (n: number) => Array.from({ length: n }, (_, i) => i);
writeFileSync(
  join(OUT, 'anim-120x120.gif'),
  gif(
    120,
    120,
    PALETTE,
    range(steps).map((s) => ballFrame(120, 120, s, steps)),
    10
  )
);
// Large, for the downscaling scenario; two frames keep it quick and small.
writeFileSync(
  join(OUT, 'anim-1500x1000.gif'),
  gif(
    1500,
    1000,
    PALETTE,
    range(2).map((s) => ballFrame(1500, 1000, s, 2)),
    50
  )
);
writeFileSync(
  join(OUT, 'anim-100x100.png'),
  apng(
    100,
    100,
    range(steps).map((s) => rgbRows(100, ballFrame(100, 100, s, steps))),
    100
  )
);
// Large, for the APNG memory test: decoded, its frames fill ~160 MB.
// One flat red per frame (20, 40, ... 200) keeps the file tiny and lets
// a test read the frame shown from one pixel.
writeFileSync(
  join(OUT, 'anim-1000x1000.png'),
  apng(
    1000,
    1000,
    range(10).map((f) => {
      const row = Buffer.alloc(3000);
      for (let x = 0; x < 1000; x++) row[3 * x] = 20 * (f + 1);
      return Array.from({ length: 1000 }, () => row);
    }),
    100
  )
);

withTempDir((framesDir) => {
  const frames = range(steps).map((s) => {
    const frame = join(framesDir, `${s}.png`);
    writeFileSync(frame, png(160, 120, rgbRows(160, ballFrame(160, 120, s, steps))));
    return frame;
  });
  run('img2webp', [
    '-loop',
    '0',
    '-d',
    '100',
    '-lossless',
    ...frames,
    '-o',
    join(OUT, 'anim-160x120.webp'),
  ]);
});

mkdirSync(join(OUT, 'scenes'), { recursive: true });
for (let index = 0; index < SCENE_COUNT; index++) {
  const name = `scenes/scene-${String(index).padStart(2, '0')}.jpg`;
  toJpeg(png(600, 400, sceneRows(600, 400, index)), name);
}

for (const name of readdirSync(OUT).toSorted()) {
  console.log(`${String(statSync(join(OUT, name)).size).padStart(8)}  ${name}`);
}
