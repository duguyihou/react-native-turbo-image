# Benchmark methodology: TurboImage vs expo-image

How `apps/bench` and `scripts/bench-{android,ios}.sh` compare
react-native-turbo-image with expo-image, and what their numbers can and
cannot support. The results are in [RESULTS.md](RESULTS.md).

## What is compared

| | TurboImage | expo-image |
|---|---|---|
| Package | `react-native-turbo-image` 2.0.0-alpha.0 (this workspace) | `expo-image` 58.0.18, with `expo` 58.0.26, `expo-modules-core` 58.1.0 |
| iOS engine | Nuke 14.0.0, vendored `Nuke.xcframework`, built from source | SDWebImage 5.21.6, with SDWebImageAVIFCoder 0.12.0, SDWebImageSVGCoder 1.8.0, SDWebImageWebPCoder and libavif, **precompiled** (see [Known asymmetries](#known-asymmetries)) |
| Android engine | Coil 3.6.3 (`coil-core`, `coil-network-okhttp`, `coil-network-cache-control`, `coil-gif`, `coil-svg`) | Glide 5.0.5 with its OkHttp 3 integration, androidsvg 1.4, APNG/WebP via penfeizhou glide-plugin 3.0.5, AVIF integration |
| Shared | React Native 0.88.1, New Architecture, Hermes, React 19.3.0, FlashList 2.3.2 | same |

Versions are read from the installed packages (`node_modules/*/package.json`,
`expo-image/android/build.gradle`, `expo-image/spm.config.json`,
`apps/bench/ios/Podfile.lock`, `scripts/native-versions.env`). One app
(one APK, one iOS app) links both libraries, but **only one renders per
launch**. The deep link picks it, and the other is never touched. Each
launch is a fresh process.

## The app (`apps/bench`)

`adapters.tsx` gives each library the same props: a square of `CELL`
points (a third of the screen width), `cover`; `recyclingKey` set to the
image's index (both support it; FlashList recycles views); and the "load
began" (`onStart` / `onLoadStart`), "loaded" (`onSuccess` / `onLoad`, fired
when decoded, before it is drawn) and error events. **Every other prop is
at its default**, including caching, downscaling, priority and transitions,
so a default that differs is part of the result (see
[Known asymmetries](#known-asymmetries)).

expo-image runs twice, so there are three "libraries": `turbo`, `expo`
(expo-image's defaults, what an app gets without tuning) and `expoMem`
(`cachePolicy="memory-disk"`). expo-image's default `cachePolicy` is
`'disk'`, which **skips its memory cache** on both platforms
(`ios/ImageView.swift`: `cachePolicy = .disk`, mapped to
`SDImageCacheType.disk`; `ExpoImageViewWrapper.kt`: `skipMemoryCache(true)`
unless the policy is memory or memory-disk). `expoMem` caches like
TurboImage's default, memory then disk. A TurboImage win over `expo` but
not `expoMem` comes from that one-prop default, not from expo-image's
engine, so the summary compares TurboImage with each.

## Datasets

`scripts/fixture-server.py` on the host serves every image over HTTP/1.1
with keep-alive, to Android through `adb reverse` and to the simulator
through the Mac's loopback. Both libraries get the same URLs and bytes,
with no rate limits and no third-party variance. It is not a real network
(no TLS, no HTTP/2, near-zero latency), so results show each library's own
pipeline (queueing, decoding, caching, main-thread work), not the internet.

| Source | Bytes | Size |
|---|---|---|
| `photo` | 28 KB JPEG | 600×400 |
| `large` | 368 KB JPEG | 3000×2000 |
| `slow` | `large`, sent in 4 KB chunks 20 ms apart (about 2 s) | 3000×2000 |

URLs (`/<source>/<scenario>-<index>.jpg`, or `-r<index mod 12>` for
`repeated`) are stable across runs, so a warm run finds what the cold run
cached. Distinct URLs are distinct cache entries for both libraries.

## Scenarios

Each preset (`scripts/bench-common.sh`) is one deep link and runs alone:
`PRESETS="cancel" RUNS=5 scripts/bench-android.sh`.

| Preset | What happens | Main question |
|---|---|---|
| `load-100`, `load-500`, `load-1000` | N `photo` images mounted at once in a wrapping `View`, without virtualization | throughput, and latency under a full queue |
| `grid-paced` | A 900-image FlashList scrolled one screen per 300 ms, animated | steady scrolling |
| `grid-fast` | The same, one screen per frame, not animated | a fling that outruns the loader; how fast the destination fills |
| `repeated` | `grid-fast` over 12 URLs | request reuse and coalescing |
| `remount` | One screen mounted for 250 ms and unmounted for a frame, 20 times, then mounted for good | leftover work from unmounted views |
| `cancel` | A screen of `slow` images starts; 300 ms later the list jumps to its end and stays | whether abandoned downloads are cancelled, and whether they delay the new screen |
| `pressure` | `grid-fast` over 900 distinct `large` images | memory under decode pressure |
| `offline` | Server stopped at launch; every image of one screen fails; the script starts the server; the app remounts the screen | recovery, and whether a failure sticks |

Every preset runs in both cache states, which the script sets before each
launch: **cold** (Android `pm clear`, iOS uninstall and reinstall: no disk
or memory cache, a fresh process) and **warm** (the app terminated and
relaunched: disk cache kept, memory empty). Neither uses a
library's cache-clearing API, which would measure that API instead.

`RUNS` sets the iterations (default 5, the minimum the statistics can
use). The libraries alternate order per iteration (A B, then B A), so a
device warming up or throttling hits both alike. Cold and warm runs of one
library are adjacent.

Both scripts also read these environment variables:

- `PRESETS`: the presets to run. The default is all of them.
- `CACHES`: the cache states. The default is `cold warm`.
- `LIBS`: the libraries. The default is `turbo expo expoMem`. Add `rn`
  for React Native's own `<Image>`.

On a phone, `bench-ios.sh` also reads `BENCH_HOST`, the Mac's address as
the phone sees it. The default is the address of the default route's
interface. `bench-android.sh` also reads `COMPILE`, described in
[Compilation on Android](#compilation-on-android).

## Metrics

A metric is **direct** (measured as reported) or **derived** (computed
from direct ones). Anything else is **unavailable** and is not shown.

### From the app (JS clock, `performance.now()`)

The app records only each image's first "load began" and "loaded" event,
by index.

| Metric | Origin | Meaning |
|---|---|---|
| `firstMs`, `p50Ms`, `p95Ms`, `lastMs` | direct | mount → each image's "loaded" event: time to first image, median, P95, total |
| `latencyP50Ms`, `latencyP95Ms` | direct | each image's "load began" → "loaded": the library's own pipeline, queueing included |
| `firstScreenMs` | direct | `grid`: mount → the first screen has settled |
| `lastScreenMs` | direct | `grid`, `cancel`: scroll end (or jump) → the destination screen has loaded |
| `failed` | direct | images whose error event fired |

The times include the event's trip to JS, which an app also pays. Each
library fires "load began" at its own point in its pipeline and may skip
it for memory hits (`withStart` in the raw output counts the images that
had one). So the mount-based metrics are the primary comparison, and the
start-based latency is secondary.

### From outside the app

| Metric | Origin | How |
|---|---|---|
| `requests` | direct | the fixture server's request count over every path, after minus before the run (`/__hits?prefix=/`). Only the app under test talks to it. |
| `aborted` | direct | responses the client closed while the server was still writing the body. Meaningful only for `slow` bodies, as a fast body is sent in full before any cancel arrives. A cancel while the request is still queued is invisible here. |
| `servedWithoutRequestPct` | derived | 1 − requests / loaded images: loads served by memory cache, disk cache or a coalesced request, together. **Not** a per-tier hit rate, as neither library reports which tier served a load. |
| `peakMemMb`, `endMemMb` | direct | Android: `dumpsys meminfo` TOTAL PSS, about once a second. iOS simulator: `footprint` (phys_footprint) of the app's process every 0.5 s. The peak is the highest **sample** and can miss a shorter spike. |
| `jankyPct` | derived | Android: janky frames / total frames from `dumpsys gfxinfo`, reset when the app logs READY. |
| `frameP95Ms` | direct | Android: the 95th-percentile frame time from `gfxinfo`. |

### Unavailable

- **Frame statistics on iOS.** Simulator frame times describe the Mac's
  GPU. On a device, record Instruments' Animation Hitches template while
  the menu runs `grid-fast` (see [iOS on a device](#ios-on-a-device)).
- **Native object lifecycles** (live request, task and bitmap counts).
  Neither library exposes them, and probes would mean modifying a library.
  The `aborted`, `requests` and `remount` results are the observable
  evidence. The Android Profiler / Instruments Allocations can show live
  `Bitmap`/`UIImage` counts by hand.
- **FPS from JS.** A `requestAnimationFrame` counter reports the JS thread,
  not rendering.
- **Cache hit rate per tier.** See `servedWithoutRequestPct`.

## Statistics

`scripts/bench-summary.py` groups runs by platform, device, preset, cache
state and library, and reports each metric's median and P95 across
iterations (nearest rank, so with 5 runs the P95 is the maximum).
TurboImage is **better / worse** than expo-image only if a two-sided
**exact Mann–Whitney U test** gives p < 0.05 **and** the medians differ by
more than 5%. Otherwise the verdict is **no significant difference**.

Mann–Whitney suits skewed run times and small n. With 5 runs per library,
p < 0.05 needs the two sets almost completely separated (exact minimum
p = 0.008). With 3 runs it is impossible (minimum p = 0.1), so 5 is the
floor. Nothing corrects for multiple comparisons, so across about 15
metrics × 10 presets × 2 states a few "significant" results are expected by
chance. Re-run an isolated win with `RUNS=10` before calling it a finding.

Raw output is `tmp/bench/<platform>-<timestamp>.jsonl`, one JSON object
per run (the device, the app's result line, the server counts before and
after, memory and frame stats). The summary goes beside it as
`.summary.json`.

## Controlling the environment

The network, image fixtures and cache state are fixed as described above.
The other controls:

| Variable | Control |
|---|---|
| Device model, OS | recorded in every row (`device`); compare only rows from one device |
| React Native, build | one Release build per platform with both libraries; Android R8 `assembleRelease`, `arm64-v8a` only; iOS Release for the simulator |
| Bytecode compilation (Android) | `COMPILE` (default `speed-profile`), recorded in every row as `device.dexopt`; see [Compilation on Android](#compilation-on-android) |
| List | the same FlashList configuration, cell size and scroll script |
| Duration | scenarios end on an event (all settled), with a 60 s cap that marks the run `timedOut` |
| Thermal state, background load | not controlled; mitigated by interleaving. Close other apps, keep the screen on, and keep the device off the charger if it throttles while charging |

### Compilation on Android

`adb install` leaves an app uncompiled (dexopt state `verify`), so its Java
and Kotlin code is interpreted until the JIT has seen a method often
enough. No installed app stays that way for long, and a Play Store install
never is: the store compiles the baseline profile packaged in the APK. So
after installing, `bench-android.sh` has the profile installer write that
profile and compiles it (`cmd package compile -m speed-profile`).
`COMPILE=none` skips this, and `COMPILE=speed` compiles everything, the
upper bound.

**Rows from different states do not compare.** `device.dexopt` says which
state a row is from. Results dated before 2026-12-01 were measured
uncompiled.

On a Galaxy S25 (2026-12-01, `remount`, three launches each, Perfetto
traces), the main-thread batch that mounts a screen of 21 images took
9.6-11.0 ms uncompiled and 5.9-6.3 ms fully compiled for TurboImage, and
5.7-6.2 ms and 3.4-3.8 ms for expo-image.

The libraries do not arrive equally compiled, and that is part of what is
compared. TurboImage ships a baseline profile for its own code and for the
Coil, coroutine and Okio methods its load path runs. expo-image ships
none, so under `speed-profile` its code is still interpreted. React Native
ships none either, so the framework's share of a mount is interpreted for
both.

### Physical devices

The scripts are written for them. On **Android**, connect a phone with USB
debugging and run `scripts/bench-android.sh`. Do not quote emulator rows
(`"emulator": true`) as performance claims: the repository's notes record
an emulator gap against expo-image that a phone did not reproduce.

### iOS on a device

`bench-ios.sh` drives a simulator by default. A simulator shares the Mac's
CPU, GPU and memory and has no jetsam limit, so it catches regressions and
large differences but supports no claims about iPhones. Given a physical
iPhone's UDID, the script drives the phone with `devicectl`:

    xcodebuild -workspace apps/bench/ios/TurboImageBench.xcworkspace \
      -scheme TurboImageBench -configuration Release -sdk iphoneos \
      -destination 'generic/platform=iOS' -derivedDataPath apps/bench/ios/build \
      -allowProvisioningUpdates DEVELOPMENT_TEAM=<team> build
    RUNS=5 bash scripts/bench-ios.sh "" <device-udid>

The phone must be on the Mac's network and unlocked for the whole run, and
the bench app needs local-network permission (Settings > Privacy &
Security > Local Network).

| | Simulator | Phone |
|---|---|---|
| Fixture server | loopback, port 8765 | every interface, port 8766; the app is told the Mac's LAN address (`base=` in the launch link) |
| A cold run | uninstall and reinstall | the app empties both libraries' memory and disk caches at launch (`fresh=1`), because a reinstall loses the local-network permission and every load then fails as "offline" |
| Memory | `footprint`, sampled from the host | not collected; run Instruments (Allocations or VM Tracker) by hand from the app's menu |
| Frame times | not collected | not collected; run Instruments (Animation Hitches) by hand from the app's menu |

- A phone's cold run is a narrower reset than a reinstall: anything a
  library keeps outside its image caches survives.
- Phone cold times include the Wi-Fi hop to the Mac. They compare
  libraries on one phone, not with Android's, which reach the server
  through `adb reverse` over USB.
- Every run waits two seconds before the app is ended, on simulator and
  phone, because Nuke flushes staged disk-cache writes a second later.
  Without the wait the next warm run downloads some images again.

## Known asymmetries

The benchmark keeps these, because each is part of what a library does by
default:

- **Transitions.** TurboImage cross-fades for 300 ms by default
  (`fadeDuration`, skipped for memory-cache hits). expo-image has no
  transition unless one is set (`src/utils.ts` `resolveTransition`). The
  "loaded" event is unaffected, but frame statistics include the fade's
  extra drawing during scrolling.
- **Downscaling.** Both have `allowDownscaling` on by default. On Android
  both downsample while decoding, by different rules (Coil to the view's
  size; Glide's `ContentFitDownsampleStrategy`). On iOS TurboImage decodes
  at the view's size and caches that. expo-image decodes and caches the
  full image, then redraws a view-sized copy after the load when
  `allowDownscaling` is on. It decodes at the view's size only with
  `tintColor`, `enforceEarlyResizing` or photo-library assets
  (`ios/ImageView.swift` `processImage`, `ImageUtils.swift`). Expect
  different memory on `large` images. expo-image does not report its
  decoded size, so the bench can't check that the pixel counts match.
- **Reloads on prop updates** (iOS). expo-image reloads after every prop
  update and every change of the view's size, with no check that the
  source changed (`ImageModule.swift`, `ImageView.swift`).
- **Precompiled vs source builds** (iOS). ExpoImage and SDWebImage arrive
  as Expo's prebuilt release xcframeworks (Expo SDK 58's default,
  `EXPO_USE_PRECOMPILED_MODULES=1`). TurboImage and Nuke are compiled in the
  app's Release build. Both are optimised builds.
- **Glide module.** expo-image registers Glide's `AppGlideModule`, which is
  why `apps/bench` cannot also compare react-native-fast-image (see
  `adapters.tsx`).
