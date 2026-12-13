// Imports the example's public-domain demo photos into
// apps/example/fixtures/pd/, which fixture-server.ts serves as /pd/<slug>.jpg.
//
// For each Wikimedia Commons file in PHOTOS it asks the Commons API for the
// licence and refuses anything but public domain or CC0, so the repo still
// carries no artwork it may not redistribute. It then downloads a 1920 px
// thumbnail, centre-crops it to 1200x800 with `sips` (macOS), strips every
// metadata segment (EXIF can hold GPS and camera serials) and writes
// LICENSES.md with the source, author and licence of each.
//
// The photos are committed; rerun only to change the set.
//
// Usage: bun scripts/import-pd-photos.ts

import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';

const OUT = join(import.meta.dirname, '../apps/example/fixtures/pd');
const API = 'https://commons.wikimedia.org/w/api.php';
// A generic client name: Commons asks automated clients to identify themselves.
const USER_AGENT = 'turbo-image-fixtures/1.0 (generic)';
const ALLOWED_LICENCES = new Set(['Public domain', 'CC0']);
const WIDTH = 1200;
const HEIGHT = 800;
const THUMB_WIDTH = 1920;

// slug -> Commons file name. Chosen for variety: landscapes, wildlife,
// plants, space. No people, logos or text.
const PHOTOS: Record<string, string> = {
  'glacier-sunset': 'Spring Sunset over Glacier National Park (48490364537).jpg',
  'glacier-snow': 'Glacier National Park May snow 5-1-2014 (13904735699).jpg',
  'black-bear': 'Black bear in Glacier National Park (33073655442).jpg',
  'waterton-lakes': 'Waterton Lakes National Park (48490188676).jpg',
  'golden-eagle': 'Golden eagle on Seedskadee National Wildlife Refuge (35018873505).jpg',
  'sage-grouse': 'Greater sage-grouse on Seedskadee National Wildlife Refuge (52800006007).jpg',
  'sage-steppe': 'Sage steppe at sunset on Arapaho National Wildlife Refuge (48190130881).jpg',
  iss: 'STS-135 final flyaround of ISS 1.jpg',
  flower: 'Flower in Penvenan.jpg',
  butterfly: 'Catopsilia pomona 3 by kadavoor.jpg',
};

type FileInfo = { url: string; page: string; licence: string; artist: string };

// Commons rate-limits with 429; wait as long as it asks (or 30 s) and retry,
// up to four attempts. Any other HTTP error fails the run.
async function fetchBytes(url: string, attempt = 1): Promise<Buffer> {
  const response = await fetch(url, {
    headers: { 'User-Agent': USER_AGENT },
    signal: AbortSignal.timeout(60_000),
  });
  if (response.ok) return Buffer.from(await response.arrayBuffer());
  if (response.status !== 429 || attempt === 4) {
    throw new Error(`HTTP ${response.status} ${response.statusText} for ${url}`);
  }
  const retryAfter = response.headers.get('Retry-After');
  await sleep((retryAfter ? Number.parseInt(retryAfter, 10) : 30) * 1000);
  return fetchBytes(url, attempt + 1);
}

// The few entities Commons puts in an Artist field. An unknown one fails the
// run, so a new photo cannot slip a raw `&name;` into LICENSES.md.
// TODO: decode the full HTML5 entity table if a photo ever needs it.
const ENTITIES: Record<string, string> = {
  amp: '&',
  lt: '<',
  gt: '>',
  quot: '"',
  apos: "'",
  nbsp: ' ',
};

function unescapeHtml(text: string): string {
  return text.replace(
    /&(#[0-9]+|#[xX][0-9a-fA-F]+|[A-Za-z][A-Za-z0-9]*);/g,
    (entity, name: string) => {
      if (name.startsWith('#')) {
        const code =
          name[1] === 'x' || name[1] === 'X'
            ? Number.parseInt(name.slice(2), 16)
            : Number(name.slice(1));
        const valid = code > 0 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff);
        return valid ? String.fromCodePoint(code) : '�';
      }
      const decoded = ENTITIES[name];
      if (decoded === undefined)
        throw new Error(`unknown HTML entity ${entity}; add it to ENTITIES`);
      return decoded;
    }
  );
}

// Artist fields are HTML (links, spans); this returns their plain text, not
// yet safe to write anywhere (`cell` escapes it for LICENSES.md). Tags are
// stripped until none is left, since one pass over a tag split around
// another (`<scr<b>ipt>`) can leave a new one.
function plain(markup: string): string {
  let text = markup;
  let previous;
  do {
    previous = text;
    text = text.replace(/<[^>]+>/g, '');
  } while (text !== previous);
  return unescapeHtml(text).replace(/\s+/g, ' ').trim();
}

// Escapes plain text for a cell of LICENSES.md's Markdown table. A
// backslash makes any ASCII punctuation literal (CommonMark), so text from
// Commons cannot end the cell (`|`), start HTML or an entity (`<`, `>`,
// `&`), or form a link or emphasis (`[`, `]`, `*`, `_`, backtick). The
// backslash itself is escaped too, or a trailing one would cancel the
// escape after it. Other punctuation, such as `-` and `(`, is left as is so
// the file stays readable.
function cell(text: string): string {
  return text.replace(/[\\`*_[\]<>|&]/g, '\\$&');
}

// A URL as a link target in that table. Percent-encoding leaves the address
// the same, and keeps the characters that would end the link (`(`, `)`,
// `<`, `>`, whitespace) or the cell (`|`) out of the Markdown.
function linkTarget(url: string): string {
  return url.replace(
    /[()<>|\s]/g,
    (char) => `%${char.charCodeAt(0).toString(16).toUpperCase().padStart(2, '0')}`
  );
}

async function fileInfo(name: string): Promise<FileInfo> {
  const query = new URLSearchParams({
    action: 'query',
    format: 'json',
    titles: `File:${name}`,
    prop: 'imageinfo',
    iiprop: 'url|extmetadata',
    iiextmetadatafilter: 'LicenseShortName|Artist',
    // One of the thumbnail widths Commons pre-renders (https://w.wiki/GHai);
    // it asks scripts not to download originals.
    iiurlwidth: String(THUMB_WIDTH),
  });
  const response = JSON.parse((await fetchBytes(`${API}?${query}`)).toString('utf8'));
  // One title asked, so one page back.
  const page = Object.values(response.query.pages)[0] as {
    imageinfo: {
      thumburl: string;
      descriptionurl: string;
      extmetadata: { LicenseShortName: { value: string }; Artist?: { value: string } };
    }[];
  };
  const info = page.imageinfo[0]!;
  const meta = info.extmetadata;
  return {
    url: info.thumburl,
    page: info.descriptionurl,
    licence: meta.LicenseShortName.value,
    artist: plain(meta.Artist?.value ?? ''),
  };
}

// Drops APPn (except APP0/JFIF) and COM segments; keeps the image data.
function stripMetadata(jpeg: Buffer): Buffer {
  if (jpeg[0] !== 0xff || jpeg[1] !== 0xd8) throw new Error('not a JPEG');
  const out = [jpeg.subarray(0, 2)];
  let i = 2;
  while (i < jpeg.length) {
    const marker = jpeg[i + 1]!;
    if (marker === 0xda) {
      // Start of scan: the rest is image data.
      out.push(jpeg.subarray(i));
      break;
    }
    const length = jpeg.readUInt16BE(i + 2);
    if (!((marker >= 0xe1 && marker <= 0xef) || marker === 0xfe)) {
      out.push(jpeg.subarray(i, i + 2 + length));
    }
    i += 2 + length;
  }
  return Buffer.concat(out);
}

// Runs `sips` and returns its stdout; a non-zero exit throws.
function sips(...args: string[]): string {
  return execFileSync('sips', args, { encoding: 'utf8', stdio: 'pipe' });
}

function cropToJpeg(original: Buffer, destination: string): void {
  const work = mkdtempSync(join(tmpdir(), 'import-pd-photos-'));
  try {
    const source = join(work, 'source.jpg');
    writeFileSync(source, original);
    const png = join(work, 'frame.png');
    sips('-s', 'format', 'png', source, '--out', png);
    const sizes = sips('-g', 'pixelWidth', '-g', 'pixelHeight', png);
    const [width, height] = [...sizes.matchAll(/pixel(?:Width|Height): (\d+)/g)].map(([, v]) =>
      Number(v)
    );
    // Scale the short side to fit, then centre-crop the long one.
    if (width! * HEIGHT > height! * WIDTH) {
      sips('--resampleHeight', String(HEIGHT), png);
    } else {
      sips('--resampleWidth', String(WIDTH), png);
    }
    sips('--cropToHeightWidth', String(HEIGHT), String(WIDTH), png);
    const jpeg = join(work, 'out.jpg');
    sips('-s', 'format', 'jpeg', '-s', 'formatOptions', '75', png, '--out', jpeg);
    writeFileSync(destination, stripMetadata(readFileSync(jpeg)));
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

mkdirSync(OUT, { recursive: true });
const rows: string[] = [];
// One photo at a time, on purpose: Commons rate-limits scripts that fan out.
for (const [slug, name] of Object.entries(PHOTOS)) {
  // oxlint-disable-next-line no-await-in-loop
  const info = await fileInfo(name);
  if (!ALLOWED_LICENCES.has(info.licence)) {
    console.error(`${name}: licence is '${info.licence}', not public domain or CC0`);
    process.exit(1);
  }
  const destination = join(OUT, `${slug}.jpg`);
  // oxlint-disable-next-line no-await-in-loop
  cropToJpeg(await fetchBytes(info.url), destination);
  rows.push(
    // The licence is one of ALLOWED_LICENCES, so it needs no escaping.
    `| \`${slug}.jpg\` | [${cell(name)}](${linkTarget(info.page)}) | ${cell(info.artist || 'unknown')} | ${info.licence} |`
  );
  console.log(`${String(statSync(destination).size).padStart(8)}  ${slug}.jpg  (${info.licence})`);
  // oxlint-disable-next-line no-await-in-loop
  await sleep(1000); // Be gentle with the Commons servers.
}

writeFileSync(
  join(OUT, 'LICENSES.md'),
  '# Demo photos\n\n' +
    "Public-domain and CC0 photos from Wikimedia Commons, for the example app's\n" +
    'Gallery and Detail screens. Cropped to 1200×800 with their metadata removed\n' +
    'by `scripts/import-pd-photos.ts`, which also checked each licence below.\n\n' +
    '| File | Source | Author | Licence |\n|---|---|---|---|\n' +
    rows.join('\n') +
    '\n'
);
