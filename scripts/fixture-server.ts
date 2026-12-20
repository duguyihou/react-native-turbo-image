// Local HTTP server for the example app: its smoke test
// (apps/example/src/smoke/SmokeTest.tsx) and its demo screens.
//
// Serves the committed fixtures (apps/example/fixtures/) with header-dependent
// responses, chosen Cache-Control, throttled bodies, and per-path request
// counts so the app can tell a cache hit from a fetch.
//
// Routes (<name> is free, so each scenario gets its own URL and cache entry):
//
//   /photo/<name>.jpg            600x400 JPEG
//   /large/<name>.jpg            3000x2000 JPEG
//   /slow/photo/<name>.jpg       the same two, sent slowly (progress events,
//   /slow/large/<name>.jpg         and a load still running when JS reacts)
//   /scene/<name><n>.jpg         600x400 JPEG landscape number n (mod 60), n being
//                                the name's trailing digits: a different picture
//                                per row for the demo lists (perf-u-17.jpg)
//   /pd/<n>.jpg                  public-domain photo n (fixtures/pd/, see its
//                                LICENSES.md), for the Gallery and Detail screens
//   /text.png /logo.svg          Live Text image; SVG
//   /anim.gif /anim.png /anim.webp   animated GIF, APNG, WebP
//   /anim/<name>.gif|.png|.webp  the same three under a free name
//   /anim-large.gif              1500x1000 animated GIF (two frames)
//   /anim-large.png              1000x1000 APNG (ten flat frames, ~160 MB decoded)
//   /accept/png                  200 only if `Accept` allows image/png, else 406
//   /not-an-image/<name>         200 with HTML; the load fails as `decode`
//   /status/<code>/<anything>    an empty reply with that status
//   /ua/<name>.jpg               403 for OkHttp's default User-Agent (as some CDNs)
//   /cookie/set                  200 with Set-Cookie, for the app's `fetch`
//   /cookie/photo/<name>.jpg     200 only if that cookie comes back, else 403
//   /cache/fresh/<name>.jpg      Cache-Control: max-age=3600
//   /cache/nostore/<name>.jpg    Cache-Control: no-store
//   /cache/revalidate/<name>.jpg Cache-Control: no-cache + ETag (304 when matched)
//   /slow/cache/<kind>/<name>.jpg  the same headers on the 3000x2000 JPEG, sent
//                                slowly (~2 s: a load to act on mid-body)
//   /slow/drop-once/<name>.jpg   the slow 3000x2000 JPEG, but the server closes
//                                the first request for the path 40% into the
//                                body, like a dropped connection; later
//                                requests get the whole body
//   /__hits?path=<path>          JSON {"count", "conditional", "aborted"} for that path,
//                                plus "inFlight": slow bodies being sent right now
//                                (server-wide, whatever the path)
//   /__hits?prefix=<prefix>      the same, summed over every path under prefix
//   /__ping                      200, for the smoke scripts' readiness check
//   /__fingerprint               the --fingerprint this server started with
//                                (fixture-server.sh refuses a stale server)
//
// `aborted` counts responses the client closed mid-body (a cancelled load).
// Only slow bodies are still being written when that happens, so it is
// meaningful for /slow/ paths only.
//
// Loopback by default; Android reaches it through `adb reverse`. `--host
// 0.0.0.0` serves the LAN too, for a physical iPhone.
//
// Usage: bun scripts/fixture-server.ts [--port 8765] [--host 127.0.0.1] [--log <file>]
//                                      [--fingerprint <text>]

import { mkdirSync, openSync, readdirSync, readFileSync, writeSync } from 'node:fs';
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import { dirname, join } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { parseArgs } from 'node:util';

const FIXTURES = join(import.meta.dirname, '../apps/example/fixtures');
const ETAG = '"fixture-v1"';
// A session cookie as a login endpoint would set one.
const COOKIE = 'turboimage_smoke=1';

// /slow/ pacing: the large photo takes ~2 s, long enough to cancel mid-flight.
const SLOW_CHUNK = 4096;
const SLOW_PAUSE_MS = 20;

// --- Fixtures, read once at startup ---------------------------------------

type Asset = { body: Buffer; contentType: string };

const fixture = (name: string, contentType: string): Asset => ({
  body: readFileSync(join(FIXTURES, name)),
  contentType,
});
const jpegsIn = (dir: string, keep: (name: string) => boolean) =>
  readdirSync(join(FIXTURES, dir))
    .filter((name) => name.endsWith('.jpg') && keep(name))
    .toSorted()
    .map((name) => [name, fixture(join(dir, name), 'image/jpeg')] as const);

const PHOTO = fixture('photo-600x400.jpg', 'image/jpeg');
// Demo pictures; the smoke suite keeps using PHOTO and LARGE, whose bytes it
// was written against.
const SCENES = jpegsIn('scenes', (name) => name.startsWith('scene-')).map(([, asset]) => asset);
const PD_PHOTOS = new Map(jpegsIn('pd', () => true));
const LARGE = fixture('photo-3000x2000.jpg', 'image/jpeg');
const EXACT = new Map<string, Asset>([
  ['/text.png', fixture('text-600x400.png', 'image/png')],
  ['/logo.svg', fixture('logo.svg', 'image/svg+xml')],
  ['/anim.gif', fixture('anim-120x120.gif', 'image/gif')],
  ['/anim-large.gif', fixture('anim-1500x1000.gif', 'image/gif')],
  ['/anim.png', fixture('anim-100x100.png', 'image/png')],
  ['/anim-large.png', fixture('anim-1000x1000.png', 'image/png')],
  ['/anim.webp', fixture('anim-160x120.webp', 'image/webp')],
]);
const CACHE_HEADERS: [prefix: string, headers: Record<string, string>][] = [
  ['/cache/fresh/', { 'Cache-Control': 'max-age=3600' }],
  ['/cache/nostore/', { 'Cache-Control': 'no-store' }],
  ['/cache/revalidate/', { 'Cache-Control': 'no-cache', ETag: ETAG }],
];

const NOT_AN_IMAGE = Buffer.from(
  '<!doctype html><title>Not found</title><p>This page is not an image.</p>\n'
);
const EMPTY = Buffer.alloc(0);

// --- Request counts --------------------------------------------------------

// count: requests seen; conditional: of those, with If-None-Match;
// aborted: of those, closed by the client before the body was sent.
type Hits = { count: number; conditional: number; aborted: number };
const hits = new Map<string, Hits>();
const emptyHits = (): Hits => ({ count: 0, conditional: 0, aborted: 0 });
// Slow bodies being written now. A client that closes its connection is only
// noticed before the next chunk, so "aborted" lags the close; a reader that
// wants final counts waits for this to reach zero.
let slowInFlight = 0;

// Python's `json.dumps` spacing, which the replies have always used.
const hitsJson = (counts: Hits & { inFlight: number }) =>
  `{${Object.entries(counts)
    .map(([key, value]) => `"${key}": ${value}`)
    .join(', ')}}`;

// --- Routing ---------------------------------------------------------------

// What to send. With `cutAt`, a slow body stops after the chunk that crosses
// that many bytes and the connection closes, though Content-Length promised
// the whole body. A null `contentType` sends no Content-Type (a 304).
type Reply = {
  status: number;
  body: Buffer;
  contentType: string | null;
  headers?: Record<string, string>;
  slow?: boolean;
  cutAt?: number;
};

const empty = (status: number): Reply => ({ status, body: EMPTY, contentType: 'text/plain' });
const asset = (status: number, { body, contentType }: Asset, more?: Partial<Reply>): Reply => ({
  status,
  body,
  contentType,
  ...more,
});

// Whether an Accept header allows image/png (no q-value arithmetic).
function acceptsPng(accept: string | undefined): boolean {
  const types = (accept || '*/*').split(',').map((part) => part.split(';')[0]!.trim());
  return types.some((type) => ['image/png', 'image/*', '*/*'].includes(type));
}

// The query as Python's `parse_qs` reads it: a blank value counts as absent,
// so `/__hits?prefix=` reports the empty path rather than every path.
const queryValue = (query: URLSearchParams, key: string) =>
  query.getAll(key).find((value) => value !== '');

function hitsReply(query: URLSearchParams): Reply {
  const prefix = queryValue(query, 'prefix');
  const matching =
    prefix === undefined
      ? [hits.get(queryValue(query, 'path') ?? '') ?? emptyHits()]
      : [...hits].filter(([path]) => path.startsWith(prefix)).map(([, counts]) => counts);
  const counts = emptyHits();
  for (const entry of matching) {
    counts.count += entry.count;
    counts.conditional += entry.conditional;
    counts.aborted += entry.aborted;
  }
  const body = Buffer.from(hitsJson({ ...counts, inFlight: slowInFlight }));
  return { status: 200, body, contentType: 'application/json' };
}

function route(path: string, query: URLSearchParams, req: IncomingMessage): Reply {
  if (path === '/__ping') {
    return { status: 200, body: Buffer.from('ok'), contentType: 'text/plain' };
  }
  if (path === '/__fingerprint') {
    return { status: 200, body: Buffer.from(args.fingerprint ?? ''), contentType: 'text/plain' };
  }
  if (path === '/__hits') {
    return hitsReply(query);
  }

  const validator = req.headers['if-none-match'];
  const entry = hits.get(path) ?? emptyHits();
  hits.set(path, entry);
  entry.count += 1;
  entry.conditional += validator === undefined ? 0 : 1;
  const seen = entry.count;

  const exact = EXACT.get(path);
  if (exact !== undefined) {
    return asset(200, exact);
  }
  if (path.startsWith('/anim/')) {
    // Counted under its own path, unlike the shared /anim.gif. Like Python's
    // `path[path.rfind("."):]`, a path with no dot keeps its last character,
    // which matches no fixture.
    const fixed = EXACT.get(`/anim${path.slice(path.lastIndexOf('.'))}`);
    if (fixed !== undefined) {
      return asset(200, fixed);
    }
  }
  if (path.startsWith('/not-an-image/')) {
    return { status: 200, body: NOT_AN_IMAGE, contentType: 'text/html; charset=utf-8' };
  }
  if (path === '/accept/png') {
    return acceptsPng(req.headers.accept) ? asset(200, EXACT.get('/text.png')!) : empty(406);
  }
  if (path.startsWith('/status/')) {
    // /status/<code>/<anything>: an empty reply with that status. A code that
    // is no status throws, and the connection closes without a reply.
    const code = path.split('/')[2]!;
    if (!/^\d+$/.test(code) || Number(code) < 100 || Number(code) > 999) {
      throw new Error(`/status/: not a status code: ${JSON.stringify(code)}`);
    }
    return empty(Number(code));
  }
  if (path.startsWith('/ua/')) {
    return (req.headers['user-agent'] ?? '').startsWith('okhttp/') ? empty(403) : asset(200, PHOTO);
  }
  if (path === '/cookie/set') {
    return {
      status: 200,
      body: Buffer.from('ok'),
      contentType: 'text/plain',
      headers: { 'Set-Cookie': `${COOKIE}; Path=/cookie` },
    };
  }
  if (path.startsWith('/cookie/photo/')) {
    const sent = (req.headers.cookie ?? '').split(';').map((cookie) => cookie.trim());
    return sent.includes(COOKIE) ? asset(200, PHOTO) : empty(403);
  }
  if (path.startsWith('/slow/drop-once/')) {
    const cutAt = seen === 1 ? Math.floor(LARGE.body.length * 0.4) : undefined;
    return asset(200, LARGE, { slow: true, cutAt });
  }
  const slow = path.startsWith('/slow/');
  const kind = slow ? path.slice('/slow'.length) : path;
  for (const [prefix, headers] of CACHE_HEADERS) {
    if (kind.startsWith(prefix)) {
      if ('ETag' in headers && validator === ETAG) {
        return { status: 304, body: EMPTY, contentType: null, headers };
      }
      return asset(200, slow ? LARGE : PHOTO, { headers, slow });
    }
  }
  if (path.startsWith('/scene/')) {
    // BigInt, so a long digit run picks the same scene as Python's exact ints.
    // The lookbehind starts a match only at the first digit of a run; without
    // it a long run of digits not followed by `.jpg` is retried from every
    // digit, quadratic in the path's length.
    const number = /(?<!\d)(\d+)\.jpg$/.exec(path)?.[1];
    if (number !== undefined && SCENES.length > 0) {
      return asset(200, SCENES[Number(BigInt(number) % BigInt(SCENES.length))]!);
    }
    return empty(404);
  }
  const pd = path.startsWith('/pd/') ? PD_PHOTOS.get(path.slice('/pd/'.length)) : undefined;
  if (pd !== undefined) {
    return asset(200, pd);
  }
  if (kind.startsWith('/photo/')) {
    return asset(200, PHOTO, { slow });
  }
  if (kind.startsWith('/large/')) {
    return asset(200, LARGE, { slow });
  }
  return empty(404);
}

// --- Sending ---------------------------------------------------------------

async function send(req: IncomingMessage, res: ServerResponse, path: string, reply: Reply) {
  const { status, body, contentType, slow = false, cutAt } = reply;
  res.statusCode = status;
  for (const [name, value] of Object.entries(reply.headers ?? {})) {
    res.setHeader(name, value);
  }
  if (contentType !== null) {
    res.setHeader('Content-Type', contentType);
  }
  res.setHeader('Content-Length', body.length);
  logRequest(req, status);
  if (!slow) {
    // A client already gone is not an error; the write is simply dropped.
    res.end(body);
    return;
  }

  // Watch the connection, not the response: under Bun a response whose
  // client has gone emits no 'close'. `wake` ends a wait for 'drain' when
  // the connection closes instead.
  const socket = res.socket;
  let closed = false;
  let wake: (() => void) | undefined;
  const onClose = () => {
    closed = true;
    wake?.();
  };
  const onDrain = () => wake?.();
  socket?.once('close', onClose);
  res.on('drain', onDrain);
  slowInFlight += 1;
  try {
    for (let start = 0; start < body.length; start += SLOW_CHUNK) {
      if (cutAt !== undefined && start >= cutAt) {
        // Ending the socket, not the response, sends what was written and
        // then closes: the client sees a body shorter than promised.
        socket?.end();
        return;
      }
      if (closed) {
        // A cancelled load closed the connection; expected, not an error.
        hits.get(path)!.aborted += 1;
        return;
      }
      // A client that stops reading stalls the loop once the kernel buffer
      // is full, as Python's blocking write did, so the body is never
      // buffered whole in this process and a later abort is still counted.
      // (Bun calls a write's callback before the data leaves, so the wait
      // is for 'drain'.)
      // The awaits in this loop are its point: one chunk at a time.
      if (!res.write(body.subarray(start, start + SLOW_CHUNK))) {
        // oxlint-disable-next-line no-await-in-loop
        await new Promise<void>((resolve) => {
          wake = resolve;
        });
      }
      // oxlint-disable-next-line no-await-in-loop
      await sleep(SLOW_PAUSE_MS);
    }
    res.end();
  } finally {
    // A keep-alive socket carries many responses; drop this one's listener.
    socket?.off('close', onClose);
    res.off('drain', onDrain);
    slowInFlight -= 1;
  }
}

// Only GET is served. Anything else gets the 501 Python's http.server sent;
// the body is a plain line instead of its HTML error page.
function unsupported(req: IncomingMessage, res: ServerResponse) {
  const message = `Unsupported method ('${req.method}')`;
  log(req, `code 501, message ${message}`);
  const body = Buffer.from(`${message}\n`);
  res.writeHead(501, {
    Connection: 'close',
    'Content-Type': 'text/html;charset=utf-8',
    'Content-Length': body.length,
  });
  logRequest(req, 501);
  res.end(body);
}

// --- Log -------------------------------------------------------------------

// One line per reply, in http.server's format plus the validator the request
// carried, so a smoke failure can be matched to the requests behind it.
let logFd: number | undefined;

function log(req: IncomingMessage, message: string) {
  if (logFd === undefined) {
    return;
  }
  const time = new Date().toTimeString().slice(0, 8);
  const validator = req.headers['if-none-match'] ?? 'None';
  writeSync(logFd, `${time} ${message} If-None-Match=${validator}\n`);
}

const logRequest = (req: IncomingMessage, status: number) =>
  log(req, `"${req.method} ${req.url} HTTP/${req.httpVersion}" ${status} -`);

// --- Server ----------------------------------------------------------------

const { values: args } = parseArgs({
  options: {
    port: { type: 'string', default: '8765' },
    host: { type: 'string', default: '127.0.0.1' },
    log: { type: 'string' },
    fingerprint: { type: 'string' },
  },
});
if (args.log !== undefined) {
  mkdirSync(dirname(args.log), { recursive: true });
  logFd = openSync(args.log, 'w');
}

const server = createServer((req, res) => {
  if (req.method !== 'GET') {
    unsupported(req, res);
    return;
  }
  // The raw path, neither decoded nor normalised, as the hit counts key on it.
  const [path = '', query = ''] = (req.url ?? '').split('#')[0]!.split(/\?(.*)/s);
  Promise.resolve()
    .then(() => send(req, res, path, route(path, new URLSearchParams(query), req)))
    .catch((error: unknown) => {
      // A fault in this script: report it and drop the connection, as
      // socketserver did, rather than end the server.
      console.error(error);
      res.destroy();
    });
});
// Keep idle keep-alive connections open as long as the client wants, like a
// real image host and like http.server, so a reused connection never races a
// server-side close.
server.keepAliveTimeout = 0;
server.listen(Number(args.port), args.host);
