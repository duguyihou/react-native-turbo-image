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
  in the remount preset, and in the cancel preset it sent more requests and
  appears to close none of the abandoned downloads.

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
slow frames are 46 ms where expo-image's are over a second. Where the
remount time goes has not been profiled.

### Cancelled downloads (`cancel`, cold)

| | turbo | expo | expoMem |
|---|---|---|---|
| Requests sent (median) | 66 | **54** | **54** |
| Downloads closed early, per run | 0, 21, 0, 21, 0 | 21, 54, 21, 54, 33 | 54, 21, 42, 28, 42 |

A screen of slow downloads is abandoned by a jump to the list's end.
TurboImage sent a request for every abandoned view in every run;
expo-image sent fewer. The server counts a download as closed when it
notices, which can be during the next launch, so the per-library split of
closed downloads is approximate. TurboImage's count is 0 in the three
iterations where it ran first and 21 in the two where it ran straight
after expo-image, which suggests it closed none. The time to show the
destination screen was the same for all three. On the iPhone all three
behaved identically here (39 requests, 6 closed).

Both the behaviour and the count have been fixed since these runs: a
cancelled load now closes its download on Android, and the scripts read
the counts only when the server has finished noticing closed connections.
The table is what was measured before either change.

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

## What these results do not show

- **Memory on iOS.** A host cannot read a phone's footprint. The one
  simulator run on record put TurboImage far below expo-image with large
  sources, and the source explains why (expo-image decodes the full image
  on iOS). That is a lead, not a measurement on a phone.
- **Frame times on iOS.** They need Instruments.
- **The `repeated` preset.** It reported a timeout in most Android runs for
  every library, and in every iPhone run for TurboImage only. The likely
  cause on iOS is the harness: it counts a cell as settled when a load event
  arrives, and TurboImage sends none when a recycled cell is given the image
  it already shows. The harness now counts such a cell as shown, but these
  runs predate that, so the preset's numbers are left out.
- **Other devices, and real networks.** One phone per platform, a local
  server, one host. Per-host connection limits shape every cold number here
  for every library.
- **Why.** These are measurements. None of the differences has been
  profiled.

## Raw data

`tmp/bench/android-20261130-205951.jsonl` and
`tmp/bench/ios-20261130-222755.jsonl`, one line per launch, with a
`.summary.json` beside each. They are not in the repository.
