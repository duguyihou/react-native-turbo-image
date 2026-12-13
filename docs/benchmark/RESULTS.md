# Benchmark results: TurboImage vs expo-image

Measured 2026-11-30 on two phones, five runs per case. How the benchmark
works, and what its numbers can and cannot support, is in
[BENCHMARK_METHODOLOGY.md](BENCHMARK_METHODOLOGY.md).

| | Android | iOS |
|---|---|---|
| Device | Galaxy S25 (SM-S931B), Android 17 | iPhone 17, iOS 27.2.1 |
| Launches | 300, none failed | 300, none failed |
| Server reached over | USB (`adb reverse`) | Wi-Fi |
| Memory and frame times | collected | not collected |

Versions: TurboImage `2.0.0-beta.3` plus the fixes of #477 (Nuke 14.0.0,
Coil 3.6.3), expo-image 58.0.18, React Native 0.88.1, release builds.

Three cases were measured on 2026-12-01 with the fixes of #479, on the
same phones: `cancel` and `repeated` on the Galaxy S25 (60 launches, none
failed) and `repeated` on the iPhone 17 (30 launches, one unusable). Their
sections say so. Every other number is from 2026-11-30.

The Android numbers below were measured on an uncompiled app, as `adb
install` leaves it: its code ran in the interpreter. Since 2026-12-01 the
script compiles the app's baseline profile first, as a Play Store install
does, and TurboImage ships one
([Compilation on Android](BENCHMARK_METHODOLOGY.md#compilation-on-android)).
Only `remount` has been measured again that way (Galaxy S25, 2026-12-01,
five runs, two rounds): TurboImage's 95th-percentile frame was 13-15 ms,
against 19-20 ms uncompiled the same day, and its share of janky frames
24-32% against 40-43%; expo-image's numbers did not move. The other Android
presets have not been rerun, so their frame and timing numbers overstate
what an installed app costs, for both libraries.

Three libraries run in every case: `turbo`, `expo` (expo-image's defaults,
which skip its memory cache) and `expoMem` (expo-image with
`cachePolicy="memory-disk"`). A difference counts only when it passes the
methodology's rule: p < 0.05 over five runs each and medians more than 5%
apart. Everything else is reported as no difference.

## Summary

- **Memory (Android):** TurboImage's peak was lower in every preset but
  one, by 20 to 40% in the scrolling and remount presets and far more when
  hundreds of images are mounted at once. In the paced grid it was level
  with expo-image's default.
- **Remount:** TurboImage showed a remounted screen in about 9 ms on the
  iPhone, against 33 ms for expo-image with its memory cache on and 56 ms
  for its default. On Android it was level with `expoMem` and 3.5 times
  faster than the default.
- **Scrolling grids:** no difference in load times on either phone.
- **Mounting many images at once:** on Android, level at 100 images cold and
  about twice as fast at 500 and 1,000. On the iPhone, no difference in the
  time to the last image.
- **Against TurboImage:** on Android it had a higher share of janky frames
  in the remount and repeated presets. In the first run it also closed none
  of the downloads a jump abandoned; that was a defect, since fixed, and the
  second run shows it closing all of them.

## Android (Galaxy S25)

Medians of five runs. Bold marks a significant difference from `turbo`.

### Last image shown (ms, lower is better)

| Preset | Cache | turbo | expo | expoMem |
|---|---|---|---|---|
| load-100 | cold | 209 | 176 | 166 |
| load-100 | warm | 177 | **282** | **275** |
| load-500 | cold | 825 | **1704** | **1672** |
| load-500 | warm | 733 | **2500** | **2515** |
| load-1000 | cold | 1576 | **2800** | **3198** |
| load-1000 | warm | 1360 | **5647** | **5233** |
| grid-paced | cold | 16213 | 16188 | 16196 |
| grid-fast | cold | 2697 | 2656 | 2639 |
| remount | cold | 18 | **65** | 17 |
| remount | warm | 22 | **72** | 23 |
| cancel | warm | 447 | **579** | **608** |
| pressure | cold | 3179 | 3110 | 3157 |
| pressure | warm | 2873 | **3047** | **3042** |
| offline | warm | 23 | **73** | **13** |

`offline` warm is the one time where `expoMem` beat TurboImage (13 ms
against 23 ms).

### Peak memory (PSS in MB, lower is better)

| Preset | Cache | turbo | expo | expoMem |
|---|---|---|---|---|
| load-100 | cold | 113 | **260** | **261** |
| load-500 | cold | 136 | **2309** | **2371** |
| load-1000 | cold | 154 | **4092** | **4310** |
| grid-paced | cold | 180 | 179 | **220** |
| grid-fast | cold | 127 | **171** | **215** |
| remount | cold | 114 | **143** | **134** |
| cancel | cold | 114 | **175** | **174** |
| pressure | cold | 134 | **179** | **219** |
| offline | cold | 120 | **141** | **141** |

The `load-500` and `load-1000` figures are real samples (`dumpsys meminfo`,
about one a second) but those presets mount 500 or 1,000 images at once,
which no list does. The scrolling presets are the ones to quote.

### Frames

| Preset | Cache | Metric | turbo | expo | expoMem |
|---|---|---|---|---|---|
| remount | cold | janky frames | 42% | **14%** | 33% |
| remount | warm | janky frames | 40% | **12%** | **27%** |
| remount | cold | frame p95 | 18 ms | **13 ms** | 15 ms |
| load-1000 | cold | janky frames | 56% | **30%** | **35%** |
| load-1000 | cold | frame p95 | 46 ms | **1400 ms** | **750 ms** |
| grid-paced | cold | janky frames | 2.5% | **4.0%** | **4.0%** |
| grid-fast | cold | janky frames | 5.3% | 5.2% | 3.6% |

TurboImage is worse in `remount` on both measures. In `load-1000` the two
measures disagree: more of TurboImage's frames miss their deadline, but its
slow frames are 46 ms where expo-image's are over a second.

#### What the remount numbers mean

The remount preset was traced on the same phone on 2026-12-01 (Perfetto,
one warm run per library, and a CPU profile of TurboImage). The share of
janky frames turns out to compare two different numbers of frames:

| One warm run | turbo | expo | expoMem |
|---|---|---|---|
| Frames drawn | 26 | 118 | 38 |
| Frames the system marked janky | 20 | 21 | 29 |
| Of those, the app missed its deadline | 8 | 0 | 3 |

- **The percentage is mostly the denominator.** TurboImage shows a
  remounted screen in one frame. expo-image's default shows it over four
  or five more, each cheap, so about the same number of janky frames is a
  much smaller share of them.
- **The missed deadlines are real.** Mounting a screen of 21 images takes
  TurboImage 9 to 14 ms on the main thread, in one frame, on a display
  that allows 8.3 ms. expo-image takes 6 to 9 ms for the same batch.
- **The difference is where views are created, not what they cost.** A
  TurboImage view takes 0.31 ms to create and an expo-image view 0.40 ms.
  But React Native created about 8 of expo-image's 21 views ahead of the
  frame (its view preallocation), and TurboImage's in only 1 or 2 of 13
  mounts.
- **TurboImage misses preallocation because its JS render is faster.**
  React Native preallocates a view only if a frame tick falls between the
  moment JS creates the node and the commit. Rendering the screen took the
  JS thread about 7.5 ms with TurboImage and about 12 ms with expo-image.
  At 120 Hz a frame is 8.3 ms, so expo-image's render always spans a tick
  and TurboImage's usually fits between two. In the mounts where
  TurboImage's render happened to run long (10 to 11 ms), its views were
  preallocated and the mount took 4 to 5 ms: less than expo-image's, and
  inside the frame.

So the missed deadlines come from how this preset meets React Native's
preallocation, not from the cost of TurboImage's views. A screen of
nothing but images is the best case for a fast render and so the worst
case for preallocation; a screen with more on it renders longer and gets
it more often. On a 60 Hz display the whole mount fits in one frame
either way.

These are single runs, read from traces. They explain the table above;
they are not a second measurement of it.

### Cancelled downloads (`cancel`)

A screen of 33 slow downloads is abandoned by a jump to the list's end.
Measured twice: on 2026-11-30, and on 2026-12-01 after a cancelled load was
made to close its download (#479).

| Cold, per run | turbo | expo | expoMem |
|---|---|---|---|
| Downloads closed early, 2026-11-30 | 0, 21, 0, 21, 0 | 21, 54, 21, 54, 33 | 54, 21, 42, 28, 42 |
| Downloads closed early, 2026-12-01 | 33, 33, 33, 33, 33 | 21, 21, 33, 21, 21 | 21, 33, 21, 33, 33 |
| Requests sent, 2026-12-01 | 66, 66, 66, 66, 66 | 54, 54, 66, 54, 54 | 54, 66, 54, 66, 66 |

- **Before the fix TurboImage closed none.** The first run's counts leaked
  between consecutive launches (the server notices a closed connection
  late), which is why TurboImage shows 21 in the two iterations where it
  ran straight after expo-image. The scripts were fixed with the library.
- **After it, TurboImage closes all 33, in every run.** expo-image closes
  21 or 33 and sends 54 or 66 requests, so in most runs 12 of its 66 loads
  never reach the server.
- **The destination screen is no faster for it.** Its last image arrived
  at 2555 ms for TurboImage against 2570 and 2558, no difference.

Warm, the fix has a cost. An image abandoned mid-download is no longer
stored, so the second launch asks for the first screen's 33 again and
closes them again (expo-image: 21 or 33). The destination screen, which is
on disk, still showed first for TurboImage: 430 ms against **568** and
**572**.

### Twelve images over 900 cells (`repeated`, 2026-12-01)

The fast grid, with 12 URLs repeated across all its cells. The first run
could not measure this preset; the harness fix of #479 made it possible.

| Cache | Metric | turbo | expo | expoMem |
|---|---|---|---|---|
| cold | last image | 2594 ms | 2557 ms | 2601 ms |
| cold | requests | 12 | 12 | 12 |
| cold | peak memory | 119 MB | **156 MB** | 123 MB |
| cold | janky frames | 6.9% | **1.8%** | **5.5%** |
| cold | frame p95 | 15 ms | **11 ms** | **12 ms** |
| warm | last image | 2593 ms | 2602 ms | 2589 ms |
| warm | requests | 0 | 0 | 0 |
| warm | peak memory | 119 MB | **156 MB** | 122 MB |
| warm | janky frames | 5.6% | 2.0% | 9.3% |

Every library makes one request per distinct image and none when warm.
Times are level. TurboImage's frames are worse than both when cold, and no
different when warm.

## iOS (iPhone 17)

Load times and request counts only. Cold times include the Wi-Fi hop to the
Mac, so they compare the libraries on this phone and nothing else.

### Last image shown (ms, lower is better)

| Preset | Cache | turbo | expo | expoMem |
|---|---|---|---|---|
| load-100 | cold | 1057 | 1005 | 919 |
| load-100 | warm | 113 | 110 | 109 |
| load-500 | cold | 3527 | 4413 | 4213 |
| load-500 | warm | 507 | 505 | 505 |
| load-1000 | cold | 7525 | 9498 | 7836 |
| load-1000 | warm | 996 | 1009 | 1009 |
| grid-paced | cold | 16242 | 16298 | 16324 |
| grid-fast | cold | 3518 | 3340 | 3317 |
| remount | cold | 9 | **56** | **33** |
| remount | warm | 9 | **56** | **33** |
| cancel | warm | 457 | **617** | **624** |
| pressure | cold | 7497 | 6526 | 7203 |
| pressure | warm | 2920 | **3334** | **3297** |
| offline | warm | 9 | **61** | **34** |

### First image shown (ms, lower is better)

| Preset | Cache | turbo | expo | expoMem |
|---|---|---|---|---|
| load-100 | warm | 16 | **28** | **28** |
| load-500 | cold | 72 | **187** | **184** |
| load-500 | warm | 45 | **123** | **124** |
| load-1000 | cold | 77 | **299** | **295** |
| load-1000 | warm | 80 | **242** | **245** |
| pressure | warm | 25 | **82** | **275** |

With many images mounted, TurboImage's first image arrives two to four
times sooner, while the last arrives at the same time.

### Twelve images over 900 cells (`repeated`, 2026-12-01)

The first run could not measure this preset on the iPhone; the harness fix
of #479 made it possible.

| Cache | Metric | turbo | expo | expoMem |
|---|---|---|---|---|
| cold | median image | 2542 ms | 2585 ms | 2471 ms |
| cold | last image | 2889 ms | 2922 ms | 2852 ms |
| cold | requests | 12 | 12 | 12 |
| warm | median image | 2442 ms | 2456 ms | 2409 ms |
| warm | last image | 2790 ms | 2798 ms | 2790 ms |
| warm | requests | 0 | 0 | 0 |

No difference between the libraries, cold or warm, and none timed out.

TurboImage's figures are from four runs, not five. Its first launch, the
first of the whole pass, failed every load as "offline" (`-1009`) straight
after the app was installed; the launch after it made the 12 requests. That
iteration is left out for TurboImage, cold and warm. The other 28 launches
were clean.

## What these results do not show

- **Memory on iOS.** A host cannot read a phone's footprint. The one
  simulator run on record put TurboImage far below expo-image with large
  sources, and the source explains why (expo-image decodes the full image
  on iOS). That is a lead, not a measurement on a phone.
- **Frame times on iOS.** They need Instruments.
- **The other Android presets after #479.** A cancelled load now closes its
  download, which could move the scrolling presets a little. They were not
  run again.
- **Other devices, and real networks.** One phone per platform, a local
  server, one host. Per-host connection limits shape every cold number here
  for every library.
- **Why, beyond the Android remount.** Only the remount frames were
  traced ([What the remount numbers mean](#what-the-remount-numbers-mean)).
  None of the other differences has been profiled.

## Raw data

`tmp/bench/android-20261130-205951.jsonl`,
`tmp/bench/android-20261201-072534.jsonl` (the second Android run),
`tmp/bench/ios-20261130-222755.jsonl` and
`tmp/bench/ios-20261201-073741.jsonl` (`repeated` on the iPhone), one line
per launch, with a
`.summary.json` beside each. They are not in the repository.
