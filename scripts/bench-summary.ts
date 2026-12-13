// Summarises bench-{android,ios}.sh runs: Markdown tables and a JSON file.
//
// For each platform, device, preset and cache state, the median and P95 of
// each metric per library across iterations, and for each metric a verdict of
// TurboImage ("turbo") against every other library in the run (`expo`, the
// default expo-image; `expoMem`, with its memory cache on; `rn`):
//
//   turbo better / turbo worse      two-sided exact Mann-Whitney U test with
//                                   p < 0.05 AND medians more than 5% apart
//   no significant difference       otherwise (including too few runs: with 5
//                                   runs each, p < 0.05 needs no overlap at
//                                   all; with 3 each it is impossible)
//
// Metrics are tagged by where they come from: "direct" (measured as is),
// "derived" (computed from direct ones). See
// docs/benchmark/BENCHMARK_METHODOLOGY.md.
//
// This is a port of the former bench-summary.py. Its tables and JSON match
// the Python's byte for byte, so summaries from before and after the port
// still compare; the one exception is the last digits of some p-values in
// the JSON (see `erfc`). That is why the code below keeps Python's number
// semantics where a fresh design would not (`PyNumber`, `fixed`, `dumps`).
//
// Usage: bun scripts/bench-summary.ts <run.jsonl> [more.jsonl ...]
// Writes <first run>.summary.json next to the first input.

import { readFileSync, writeFileSync } from 'node:fs';

// Python's json module keeps `3` and `3.0` apart (int and float) and writes
// each back as it came, while a JavaScript number cannot tell them apart.
// The summary JSON shows the difference (a median of [4, 6] is `5.0`, one of
// [4, 5, 6] is `5`), so every metric value carries Python's type with it.
class PyNumber {
  constructor(
    readonly value: number,
    readonly float: boolean
  ) {}
}

type Field = PyNumber | null | undefined;
type ServerCounts = { count?: Field; aborted?: Field };
type AppMetric =
  | 'firstMs'
  | 'p50Ms'
  | 'p95Ms'
  | 'lastMs'
  | 'latencyP50Ms'
  | 'latencyP95Ms'
  | 'firstScreenMs'
  | 'lastScreenMs'
  | 'failed'
  | 'loaded';

// One line of a run file, as bench-common.sh writes it. Like the Python, the
// script trusts its own producer: a line without these fields fails loudly.
interface Run {
  platform: string;
  preset: string;
  cache: string;
  lib: string;
  device?: { model?: string | null } | null;
  memory?: { peakKb?: Field; endKb?: Field } | null;
  gfx?: { frames?: Field; janky?: Field; p95Ms?: Field } | null;
  serverBefore?: ServerCounts | null;
  serverAfter?: ServerCounts | null;
  app: Partial<Record<AppMetric, Field>> & { timedOut?: boolean };
}

// Smaller than this relative difference of medians is never called a win.
const MIN_EFFECT = 0.05;
const ALPHA = 0.05;

interface Metric {
  name: string;
  read: (run: Run) => PyNumber | null;
  unit: string;
  // Which way is better. Every metric so far is better lower, or has no
  // better side at all (`null`, reported as "turbo lower/higher").
  better: 'lower' | null;
  origin: 'direct' | 'derived';
}

const app =
  (key: AppMetric) =>
  (run: Run): PyNumber | null =>
    run.app[key] ?? null;

const METRICS: Metric[] = [
  { name: 'firstMs', read: app('firstMs'), unit: 'ms', better: 'lower', origin: 'direct' },
  { name: 'p50Ms', read: app('p50Ms'), unit: 'ms', better: 'lower', origin: 'direct' },
  { name: 'p95Ms', read: app('p95Ms'), unit: 'ms', better: 'lower', origin: 'direct' },
  { name: 'lastMs', read: app('lastMs'), unit: 'ms', better: 'lower', origin: 'direct' },
  {
    name: 'latencyP50Ms',
    read: app('latencyP50Ms'),
    unit: 'ms',
    better: 'lower',
    origin: 'direct',
  },
  {
    name: 'latencyP95Ms',
    read: app('latencyP95Ms'),
    unit: 'ms',
    better: 'lower',
    origin: 'direct',
  },
  {
    name: 'firstScreenMs',
    read: app('firstScreenMs'),
    unit: 'ms',
    better: 'lower',
    origin: 'direct',
  },
  {
    name: 'lastScreenMs',
    read: app('lastScreenMs'),
    unit: 'ms',
    better: 'lower',
    origin: 'direct',
  },
  { name: 'failed', read: app('failed'), unit: '', better: 'lower', origin: 'direct' },
  { name: 'requests', read: (r) => delta(r, 'count'), unit: '', better: 'lower', origin: 'direct' },
  { name: 'aborted', read: (r) => delta(r, 'aborted'), unit: '', better: null, origin: 'direct' },
  {
    name: 'servedWithoutRequestPct',
    read: servedWithoutRequest,
    unit: '%',
    better: null,
    origin: 'derived',
  },
  {
    name: 'peakMemMb',
    read: (r) => kbToMb(r.memory?.peakKb),
    unit: 'MB',
    better: 'lower',
    origin: 'direct',
  },
  {
    name: 'endMemMb',
    read: (r) => kbToMb(r.memory?.endKb),
    unit: 'MB',
    better: 'lower',
    origin: 'direct',
  },
  { name: 'jankyPct', read: jankyPct, unit: '%', better: 'lower', origin: 'derived' },
  {
    name: 'frameP95Ms',
    read: (r) => r.gfx?.p95Ms ?? null,
    unit: 'ms',
    better: 'lower',
    origin: 'direct',
  },
];

// Requests (or aborts) the fixture server saw during the run. An int stays an
// int, as Python's subtraction keeps it.
function delta(run: Run, key: keyof ServerCounts): PyNumber | null {
  const before = run.serverBefore?.[key];
  const after = run.serverAfter?.[key];
  if (before == null || after == null) {
    return null;
  }
  return new PyNumber(after.value - before.value, before.float || after.float);
}

// Share of loaded images that caused no request: memory and disk cache hits
// and coalesced loads together. Derived; meaningless for `cancel`.
function servedWithoutRequest(run: Run): PyNumber | null {
  const loaded = run.app.loaded;
  const requests = delta(run, 'count');
  if (!loaded?.value || requests === null) {
    return null;
  }
  return new PyNumber(Math.max(0, 100 * (1 - requests.value / loaded.value)), true);
}

function jankyPct(run: Run): PyNumber | null {
  const gfx = run.gfx;
  if (!gfx?.frames?.value) {
    return null;
  }
  return new PyNumber((100 * (gfx.janky?.value ?? Number.NaN)) / gfx.frames.value, true);
}

function kbToMb(kb: Field): PyNumber | null {
  return kb == null ? null : new PyNumber(kb.value / 1024, true);
}

const byValue = (a: PyNumber, b: PyNumber) => a.value - b.value;

// `statistics.median`: the middle value as it is, or the mean of the two
// middle ones, which Python's `/` always makes a float.
function median(values: PyNumber[]): PyNumber {
  const sorted = values.toSorted(byValue);
  const half = Math.floor(sorted.length / 2);
  if (sorted.length % 2 === 1) {
    return sorted[half];
  }
  return new PyNumber((sorted[half - 1].value + sorted[half].value) / 2, true);
}

function nearestRank(values: PyNumber[], q: number): PyNumber {
  const sorted = values.toSorted(byValue);
  return sorted[Math.min(sorted.length - 1, Math.max(0, Math.ceil(q * sorted.length) - 1))];
}

// Two-sided exact permutation p-value of the U statistic (mid-ranks for
// ties). Normal approximation above 200k permutations.
function mannWhitneyP(x: number[], y: number[]): number | null {
  const n1 = x.length;
  const n2 = y.length;
  if (n1 < 2 || n2 < 2) {
    return null;
  }
  const pooled = [...x, ...y];
  const order = pooled.map((_, i) => i).toSorted((a, b) => pooled[a] - pooled[b]);
  const ranks = Array.from(pooled, () => 0);
  for (let i = 0; i < order.length;) {
    let j = i;
    while (j + 1 < order.length && pooled[order[j + 1]] === pooled[order[i]]) {
      j += 1;
    }
    for (let k = i; k <= j; k += 1) {
      ranks[order[k]] = (i + j) / 2 + 1;
    }
    i = j + 1;
  }
  const meanU = (n1 * n2) / 2;
  const uOf = (indices: number[]) =>
    indices.reduce((sum, k) => sum + ranks[k], 0) - (n1 * (n1 + 1)) / 2;

  const observed = Math.abs(uOf(Array.from({ length: n1 }, (_, i) => i)) - meanU);
  if (binomialAtMost(n1 + n2, n1, 200_000)) {
    let total = 0;
    let extreme = 0;
    for (const combo of combinations(n1 + n2, n1)) {
      total += 1;
      if (Math.abs(uOf(combo) - meanU) >= observed - 1e-9) {
        extreme += 1;
      }
    }
    return extreme / total;
  }
  const sd = Math.sqrt((n1 * n2 * (n1 + n2 + 1)) / 12);
  return sd ? erfc(observed / sd / Math.SQRT2) : 1;
}

// Whether C(n, k) <= cap, without computing a binomial too big for a double:
// the running product is C(n - k + i, i), which only grows.
function binomialAtMost(n: number, k: number, cap: number): boolean {
  let product = 1;
  for (let i = 1; i <= k; i += 1) {
    product = (product * (n - k + i)) / i;
    if (product > cap) {
      return false;
    }
  }
  return true;
}

// `itertools.combinations(range(n), k)`: every k-subset of 0..n-1, as sorted
// index arrays. The p-value only counts them, so the order does not matter.
function* combinations(n: number, k: number): Generator<number[]> {
  const indices = Array.from({ length: k }, (_, i) => i);
  while (true) {
    yield indices;
    let i = k - 1;
    while (i >= 0 && indices[i] === i + n - k) {
      i -= 1;
    }
    if (i < 0) {
      return;
    }
    indices[i] += 1;
    for (let j = i + 1; j < k; j += 1) {
      indices[j] = indices[j - 1] + 1;
    }
  }
}

// erfc(x) for x >= 0, ported from fdlibm's s_erf.c (JavaScript has none).
// Python's `math.erfc` calls the C library's, and macOS's is not fdlibm: the
// two agree to within a few units in the last place, which is far below the
// three decimals of the tables, but a p-value from the normal approximation
// (more than 10 runs a side) can differ in its last digits in the JSON.
// prettier-ignore
const ERFC = {
  erx: 8.45062911510467529297e-1,
  pp: [1.28379167095512558561e-1, -3.25042107247001499370e-1, -2.84817495755985104766e-2,
    -5.77027029648944159157e-3, -2.37630166566501626084e-5],
  qq: [1, 3.97917223959155352819e-1, 6.50222499887672944485e-2, 5.08130628187576562776e-3,
    1.32494738004321644526e-4, -3.96022827877536812320e-6],
  pa: [-2.36211856075265944077e-3, 4.14856118683748331666e-1, -3.72207876035701323847e-1,
    3.18346619901161753674e-1, -1.10894694282396677476e-1, 3.54783043256182359371e-2,
    -2.16637559486879084300e-3],
  qa: [1, 1.06420880400844228286e-1, 5.40397917702171048937e-1, 7.18286544141962662868e-2,
    1.26171219808761642112e-1, 1.36370839120290507362e-2, 1.19844998467991074170e-2],
  ra: [-9.86494403484714822705e-3, -6.93858572707181764372e-1, -1.05586262253232909814e1,
    -6.23753324503260060396e1, -1.62396669462573470355e2, -1.84605092906711035994e2,
    -8.12874355063065934246e1, -9.81432934416914548592],
  sa: [1, 1.96512716674392571292e1, 1.37657754143519042600e2, 4.34565877475229228821e2,
    6.45387271733267880336e2, 4.29008140027567833386e2, 1.08635005541779435134e2,
    6.57024977031928170135, -6.04244152148580987438e-2],
  rb: [-9.86494292470009928597e-3, -7.99283237680523006574e-1, -1.77579549177547519889e1,
    -1.60636384855821916062e2, -6.37566443368389627722e2, -1.02509513161107724954e3,
    -4.83519191608651397019e2],
  sb: [1, 3.03380607434824582924e1, 3.25792512996573918826e2, 1.53672958608443695994e3,
    3.19985821950859553908e3, 2.55305040643316442583e3, 4.74528541206955367215e2,
    -2.24409524465858183362e1],
};

const polynomial = (coefficients: number[], s: number) =>
  coefficients.reduceRight((sum, coefficient) => coefficient + s * sum, 0);

function erfc(x: number): number {
  if (x < 0.84375) {
    const z = x * x;
    const y = polynomial(ERFC.pp, z) / polynomial(ERFC.qq, z);
    return x < 0.25 ? 1 - (x + x * y) : 0.5 - (x * y + (x - 0.5));
  }
  if (x < 1.25) {
    const s = x - 1;
    return 1 - ERFC.erx - polynomial(ERFC.pa, s) / polynomial(ERFC.qa, s);
  }
  if (x >= 28) {
    return 0;
  }
  const s = 1 / (x * x);
  const [r, q] =
    x < 1 / 0.35
      ? [polynomial(ERFC.ra, s), polynomial(ERFC.sa, s)]
      : [polynomial(ERFC.rb, s), polynomial(ERFC.sb, s)];
  // fdlibm splits x into z, x with the low 32 bits of the mantissa cleared,
  // and x - z, so that exp(-x*x) loses no precision to rounding x*x.
  const bits = new DataView(new ArrayBuffer(8));
  bits.setFloat64(0, x);
  bits.setUint32(4, 0);
  const z = bits.getFloat64(0);
  return (Math.exp(-z * z - 0.5625) * Math.exp((z - x) * (z + x) + r / q)) / x;
}

type Verdict = { verdict: string; p: number | null };

// TurboImage compared with another library on one metric.
function verdict(turbo: PyNumber[], other: PyNumber[], better: 'lower' | null): Verdict {
  if (turbo.length < 2 || other.length < 2) {
    return { verdict: 'too few runs', p: null };
  }
  const p = mannWhitneyP(
    turbo.map((v) => v.value),
    other.map((v) => v.value)
  );
  const mt = median(turbo).value;
  const me = median(other).value;
  const scale = Math.max(Math.abs(mt), Math.abs(me));
  const effect = scale ? Math.abs(mt - me) / scale : 0;
  if (p === null || p >= ALPHA || effect <= MIN_EFFECT) {
    return { verdict: 'no significant difference', p };
  }
  const turboLower = mt < me;
  if (better === null) {
    return { verdict: turboLower ? 'turbo lower' : 'turbo higher', p };
  }
  return { verdict: turboLower ? 'turbo better' : 'turbo worse', p };
}

// Python's `f"{x:.Nf}"`. Both it and `toFixed` round the exact binary value,
// but on an exact tie (100.25 MB is one: kilobytes / 1024 is exact) Python
// rounds half to even and `toFixed` away from zero. `toFixed(100)` prints
// every digit of a double this script meets, which exposes the tie.
function fixed(x: number, digits: number): string {
  // oxlint-disable-next-line number-arg-out-of-range -- ES2018 raised the limit from 20 to 100.
  const tie = new RegExp(`^(-?\\d+\\.\\d{${digits}})50*$`).exec(x.toFixed(100));
  if (tie && Number(tie[1].at(-1)) % 2 === 0) {
    return tie[1];
  }
  return x.toFixed(digits);
}

function fmt(value: PyNumber | null, unit = ''): string {
  if (value === null) {
    return '–';
  }
  if (!Number.isInteger(value.value)) {
    return `${fixed(value.value, 1)}${unit}`;
  }
  // `BigInt` prints every digit, as Python's `int(value)` does from 1e21 on.
  return `${BigInt(value.value)}${unit}`;
}

// Python's `repr(float)`: the same shortest round-trip digits as JavaScript,
// but in exponent form below 1e-4 and from 1e16, with a two-digit exponent,
// and with `.0` on whole numbers.
function floatRepr(x: number): string {
  if (Number.isNaN(x)) {
    return 'NaN';
  }
  if (!Number.isFinite(x)) {
    return x > 0 ? 'Infinity' : '-Infinity';
  }
  if (x === 0) {
    return Object.is(x, -0) ? '-0.0' : '0.0';
  }
  const [mantissa, exponentText] = x.toExponential().split('e');
  const exponent = Number(exponentText);
  if (exponent < -4 || exponent >= 16) {
    const sign = exponent < 0 ? '-' : '+';
    return `${mantissa}e${sign}${String(Math.abs(exponent)).padStart(2, '0')}`;
  }
  return Number.isInteger(x) ? `${x}.0` : String(x);
}

type PyJson = null | boolean | string | number | PyNumber | PyJson[] | { [key: string]: PyJson };

// `json.dumps(value, indent=2)`: plain numbers are counts (ints), and strings
// are ASCII-only, as Python escapes everything past `~` by default.
function dumps(value: PyJson, indent = ''): string {
  const inner = `${indent}  `;
  if (value === null || typeof value === 'boolean') {
    return String(value);
  }
  if (typeof value === 'number') {
    return String(value);
  }
  if (typeof value === 'string') {
    return JSON.stringify(value).replace(
      /[\u007f-￿]/g,
      (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, '0')}`
    );
  }
  if (value instanceof PyNumber) {
    return value.float ? floatRepr(value.value) : String(value.value);
  }
  const entries = Array.isArray(value)
    ? value.map((item) => dumps(item, inner))
    : Object.entries(value).map(([key, item]) => `${dumps(key)}: ${dumps(item, inner)}`);
  const [open, close] = Array.isArray(value) ? ['[', ']'] : ['{', '}'];
  if (entries.length === 0) {
    return `${open}${close}`;
  }
  return `${open}\n${inner}${entries.join(`,\n${inner}`)}\n${indent}${close}`;
}

// `pathlib.Path(path).with_suffix(".summary.json")`, printed as pathlib
// prints it: without `.` segments or repeated slashes.
function summaryPath(path: string): string {
  const parts = path.split('/').filter((part, i) => part !== '.' && (part !== '' || i === 0));
  const name = parts.at(-1) ?? '';
  const dot = name.lastIndexOf('.');
  const stem = dot > 0 && dot < name.length - 1 ? name.slice(0, dot) : name;
  return [...parts.slice(0, -1), `${stem}.summary.json`].join('/');
}

// Python sorts strings by code point. `<` sorts by UTF-16 unit, which differs
// only for characters past U+FFFF, and unlike `localeCompare` ignores locale.
const compare = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);

// Numbers become `PyNumber`s as they are parsed, while their source text
// still says whether Python would read an int or a float.
// TODO: Python also reads `NaN` and `Infinity`; no producer writes them, so
// a line holding one fails here instead.
function readRuns(path: string): Run[] {
  return readFileSync(path, 'utf8')
    .split(/\r\n?|\n/)
    .filter((line) => line.trim())
    .map(
      (line) =>
        JSON.parse(line, (_key, value: unknown, context?: { source?: string }) =>
          typeof value === 'number'
            ? new PyNumber(value, /[.eE]/.test(context?.source ?? ''))
            : value
        ) as Run
    );
}

function main(paths: string[]): void {
  const runs = paths.flatMap(readRuns);

  // Runs grouped by platform, device, preset and cache state, then by library
  // in the order the libraries first appear (the JSON's `runs` keeps it).
  type GroupKey = [platform: string, model: string, preset: string, cache: string];
  const groups = new Map<string, { key: GroupKey; byLib: Map<string, Run[]> }>();
  for (const run of runs) {
    // A `null` model prints as "?" too. The Python printed "None", or failed
    // to sort it against a named device in the same file.
    const key: GroupKey = [run.platform, run.device?.model ?? '?', run.preset, run.cache];
    const id = JSON.stringify(key);
    const group = groups.get(id) ?? { key, byLib: new Map<string, Run[]>() };
    groups.set(id, group);
    group.byLib.set(run.lib, [...(group.byLib.get(run.lib) ?? []), run]);
  }
  const sortedGroups = [...groups.values()].toSorted(
    (a, b) => a.key.map((part, i) => compare(part, b.key[i])).find((order) => order !== 0) ?? 0
  );

  const summary: PyJson[] = [];
  for (const { key, byLib } of sortedGroups) {
    const [platform, model, preset, cache] = key;
    console.log(`\n### ${platform} · ${model} · ${preset} · ${cache}\n`);
    const libs = [...byLib.keys()].toSorted(compare);
    const present = METRICS.filter((m) =>
      [...byLib.values()].some((libRuns) => libRuns.some((r) => m.read(r) !== null))
    );
    const rivals = byLib.has('turbo') ? libs.filter((lib) => lib !== 'turbo') : [];
    console.log(
      '| metric | origin | ' +
        libs.map((lib) => `${lib} median (P95)`).join(' | ') +
        rivals.map((lib) => ` | turbo vs ${lib} (p)`).join('') +
        ' |'
    );
    console.log('|' + '---|'.repeat(libs.length + 2 + rivals.length));

    const runCounts = Object.fromEntries([...byLib].map(([lib, libRuns]) => [lib, libRuns.length]));
    const timedOut = Object.fromEntries(
      [...byLib].map(([lib, libRuns]) => [lib, libRuns.filter((r) => r.app.timedOut).length])
    );
    const metrics: { [name: string]: PyJson } = {};
    for (const { name, read, unit, better, origin } of present) {
      const values = new Map(
        [...byLib].map(([lib, libRuns]) => [
          lib,
          libRuns.map(read).filter((v): v is PyNumber => v !== null),
        ])
      );
      const cells: string[] = [];
      const stats: { [lib: string]: PyJson } = {};
      for (const lib of libs) {
        const vs = values.get(lib) ?? [];
        if (vs.length > 0) {
          const med = median(vs);
          const p95 = nearestRank(vs, 0.95);
          stats[lib] = { median: med, p95, n: vs.length, values: vs };
          cells.push(`${fmt(med, unit)} (${fmt(p95, unit)})`);
        } else {
          cells.push('–');
        }
      }
      const verdicts: { [lib: string]: PyJson } = {};
      for (const lib of rivals) {
        const turbo = values.get('turbo') ?? [];
        const other = values.get(lib) ?? [];
        const { verdict: result, p } =
          turbo.length > 0 && other.length > 0
            ? verdict(turbo, other, better)
            : { verdict: '–', p: null };
        verdicts[lib] = { verdict: result, p: p === null ? null : new PyNumber(p, true) };
        cells.push(`${result} (${p === null ? '–' : fixed(p, 3)})`);
      }
      metrics[name] = { unit, origin, better, stats, vsTurbo: verdicts };
      console.log(`| ${name} | ${origin} | ` + cells.join(' | ') + ' |');
    }

    // Python prints the timed-out counts as a dict: `{'turbo': 1}`.
    const timedOutLibs = Object.entries(timedOut).filter(([, n]) => n > 0);
    const timedOutText = `{${timedOutLibs.map(([lib, n]) => `'${lib}': ${n}`).join(', ')}}`;
    const runsText = Object.entries(runCounts)
      .toSorted(([a], [b]) => compare(a, b))
      .map(([lib, n]) => `${lib} ${n}`)
      .join(', ');
    console.log(
      `\nRuns: ${runsText}.` + (timedOutLibs.length > 0 ? ` Timed out: ${timedOutText}.` : '')
    );
    summary.push({
      platform,
      device: model,
      preset,
      cache,
      runs: runCounts,
      timedOut,
      metrics,
    });
  }

  const out = summaryPath(paths[0]);
  writeFileSync(out, dumps(summary) + '\n');
  console.log(`\nsummary written to ${out}`);
}

const paths = process.argv.slice(2);
if (paths.length === 0) {
  console.error('Usage: bun scripts/bench-summary.ts <run.jsonl> [more.jsonl ...]');
  process.exit(1);
}
main(paths);
