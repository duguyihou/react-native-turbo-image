# TurboImage 2.0 example app

This app runs this checkout's `packages/react-native-turbo-image` (linked by
`workspace:*`). It shows the API, runs the smoke test that CI runs on an iOS
simulator and an Android emulator, and reproduces performance problems on
datasets of 100 to 1000 images.

Commands run from the repository root unless they say otherwise.

## Install

Requirements: Bun 1.3.13, Node ≥ 22.11, Xcode 27 with an iOS simulator,
CocoaPods, JDK 17 and the Android SDK (pins in `docs/compatibility-matrix.md`).

```sh
bun install                         # all workspaces; hoisted node_modules
```

### iOS setup

```sh
bun run vendor:nuke                 # TINuke.xcframework + TINukeUI.xcframework (Nuke, renamed), from the pinned tag
(cd apps/example && bun run pods)   # pod install; also runs iOS Codegen
```

iOS Codegen runs in `bun run pods`, not in the Xcode build. Re-run it after
changing `src/TurboImageViewNativeComponent.ts`.

### Android setup

Gradle fetches Coil. Start an emulator or connect a device with USB debugging.

## Run

```sh
bun run fixtures                    # terminal 1: the image server (Ctrl-C stops it)
(cd apps/example && bun run start)  # terminal 2: Metro
(cd apps/example && bun run ios)
(cd apps/example && bun run android)
```

You can also launch from Xcode (`apps/example/ios/TurboImageExample.xcworkspace`)
or Android Studio (`apps/example/android`).

Every remote image comes from `scripts/fixture-server.ts`, so runs repeat and
work offline. The server can refuse a header, revalidate with an ETag, send a
body slowly, return HTML and count requests. `bun run fixtures` also runs
`adb reverse tcp:8765 tcp:8765` for each attached Android device, so run it
again after an emulator restarts. Every screen shows a banner while the server
is unreachable.

A physical iPhone cannot reach the Mac's `localhost`. Run
`bun run fixtures --host 0.0.0.0` and launch the app with the Mac's LAN address
in the deep link's `base` parameter, for example
`turboimageexample://gallery?base=http://192.168.1.20:8765` (Xcode: the scheme's
`-launchURL` argument). Without `base` the app uses `http://localhost:8765`.
The smoke scripts pass the port they serve on, so
`FIXTURE_SERVER_PORT=8771 scripts/smoke-android.sh` runs alongside a run on
8765.

Measure performance in a release build. A debug build runs the JS unoptimised
and adds the developer tools' overhead.

```sh
(cd apps/example && bun run build:ios:release)       # simulator .app under ios/build
(cd apps/example && bun run build:android:release)   # app-release.apk, R8, arm64-v8a
```

## Screens

| Screen | Shows |
|---|---|
| Home | A quick-start snippet and links to the other screens. |
| Gallery | Sources, decoded sizes, resize modes, placeholders, corners, a loading spinner, a pausable GIF, `TurboImageBackground` and failures. Tap an image to open it in Image detail. |
| Image detail | One image, its event log and timings, over a choice of sources, cache policies, cache statics and processors. |
| Performance | See [Performance testing](#performance-testing). |
| Playground | Every public 2.0 prop, with the JSX for the current settings. |
| Smoke test | The CI suite (below). |

The app follows the system's light or dark appearance.

## Architecture

```
apps/example/
  index.js                 reads the launch link, then loads App
  App.tsx                  the navigation stack and deep links
  src/launch.ts            the launch link: first screen and `base`
  src/startup.ts           TurboImage.configureCache, before any image
  src/fixtures.ts          the server's address, URL helpers, the demo sources
  src/screens/*.tsx        Home, Gallery, Detail, Performance, Playground
  src/smoke/SmokeTest.tsx  the smoke suite
  src/events.tsx           the event log used by Detail and Playground
  src/ui.tsx, theme.ts     the shared components and the light/dark colours
  src/ServerBanner.tsx     the "fixture server not reachable" banner
  fixtures/                the images the server sends
```

The runtime dependencies are `react`, `react-native`,
`react-native-safe-area-context` and the library, with no navigation or state
library. The only native change is the `turboimageexample://` URL scheme in
`Info.plist` and `AndroidManifest.xml`.

### Deep links

Scripted runs choose the first screen with a deep link:

```sh
# iOS simulator: the link as a launch argument (relaunches the app)
xcrun simctl terminate booted org.reactjs.native.example.TurboImageExample
xcrun simctl launch booted org.reactjs.native.example.TurboImageExample \
  -launchURL 'turboimageexample://performance?count=1000&dataset=repeated'
# Android
adb shell am start -a android.intent.action.VIEW \
  -d 'turboimageexample://performance?count=1000&dataset=repeated' com.turboimageexample
```

`-launchURL` lasts for one launch. `xcrun simctl openurl booted '<link>'` also
works, but iOS first asks "Open in TurboImageExample?", which a script cannot
answer.

| Link | Opens |
|---|---|
| `turboimageexample://smoke` | the smoke test |
| `turboimageexample://gallery`, `…://playground` | that screen |
| `turboimageexample://detail?source=gif` | Image detail on a source (ids in `src/fixtures.ts`) |
| `turboimageexample://performance?count=…&dataset=…&autorun=…` | Performance: `count` 100, 500 or 1000; `dataset` `unique`, `repeated`, `large` or `slow`; `autorun` `scroll` or `remount` |
| `…&base=http://<host>:<port>` on any of them | that screen, with the fixture server at that address (read at launch only) |

## Smoke test

55 scenarios, each checking one cross-platform contract through the real view
and loader. When all have settled, the screen logs
`TURBOIMAGE_SMOKE {"pass":true,...}`.

```sh
(cd apps/example && bun run build:ios:release) && bash scripts/smoke-ios.sh
(cd apps/example && bun run build:android:release) && bash scripts/smoke-android.sh
```

The scripts reinstall the app so the caches are cold, start the fixture
server, open `turboimageexample://smoke` and wait for the line. Opened from
Home, the smoke test runs with warm caches, so a failure there proves nothing
until the scripts reproduce it.

## Performance testing

The Performance screen is a 3-column FlatList over one of four fixed datasets:

| Dataset | URLs | What it shows |
|---|---|---|
| Unique | N distinct 600×400 JPEGs (28 KB) | a feed |
| Repeated ×12 | 12 URLs repeated over N rows | request reuse: about 12 server requests, however many rows |
| 3000×2000 | N distinct 368 KB JPEGs | decoding big images into small cells |
| Slow | N distinct 3000×2000 JPEGs, each sent over about 2 s | cancellation: scrolling past a cell must abandon its download |

The URLs never change, so a second run starts with a warm disk cache. For a
cold run, press **Clear disk** and **Clear memory**, or reinstall.

The scenarios:

- **Fast scroll**: the same scripted pass to the end and back each run, at ¼,
  1 or 3 screens per frame, one `scrollToOffset` per `requestAnimationFrame`.
- **Remount ×20**: unmounts the list for one frame, then mounts it for 250 ms,
  twenty times.
- **Remount**: mounts the list once, from scratch.
- **Screen navigation**: leave the screen and come back. Each screen unmounts
  when you leave it.
- **Offline and recovery**: stop `bun run fixtures` and scroll to unloaded
  rows, which fail with `network`. Start the server and press **Remount**.
  TurboImage never retries a failed load, so rows load only when they mount
  again.

With `autorun` in the deep link, the scenario starts a second after the list
mounts. When it ends, the app logs one line, at error level in release builds
so iOS keeps it:

```sh
# after launching turboimageexample://performance?count=1000&dataset=slow&autorun=scroll
xcrun simctl spawn booted log stream --predicate 'eventMessage CONTAINS "TURBOIMAGE_PERF"'
# Android: adb logcat -s ReactNativeJS:V | grep TURBOIMAGE_PERF
```

`TURBOIMAGE_PERF {"scenario":"scroll","count":1000,"dataset":"slow","starts":…,"server":{"count":…,"aborted":…},"scrollFrames":…,"scrollMs":…}`

For timing comparisons between libraries, use `apps/bench`.

### What the numbers are

Each label names its source. What the app cannot measure is greyed out.

| Shown | Source | Note |
|---|---|---|
| onStart / onSuccess / onFailure (by code) / completed as cancelled | Each cell's event handlers, counted in JS | An unmounted view sends no more events, so a start with no completion is not necessarily in flight. |
| First / last onSuccess since mount | `performance.now()` from the list's mount | Includes the time events take to reach JS. |
| Scroll pass | `requestAnimationFrame` steps and their time | The JS thread's frame rate, not the UI thread's. |
| Requests for this dataset | The fixture server's count since the last reset (`/__hits?prefix=`) | Reuse, coalescing and cache hits show as fewer requests than rows. |
| Bodies aborted by the client | Responses the client closed mid-write | An abandoned download, for **Slow** only: a fast body is sent before a cancel arrives. Remount does not trigger it, because the remounted cells ask for the same URLs a frame later. |

The app does not measure these, so use the platform tools:

- **UI frame rate**: the dev menu's Perf Monitor in debug builds. In release
  builds, Xcode Instruments (Animation Hitches), Android Studio's profiler or
  `adb shell dumpsys gfxinfo com.turboimageexample`.
- **Memory**: Xcode's memory gauge, Instruments (Allocations),
  `adb shell dumpsys meminfo com.turboimageexample` or Android Studio's memory
  profiler. Over several Remount ×20 runs, steady growth is a leak and a
  plateau is the memory cache filling.
- **Cache hit rate**: TurboImage does not report which tier served a load.
  Comparing onSuccess with the server's requests gives the share served
  without a request, from memory, disk and coalescing together.

### Recipes

| Problem | Steps | Expected |
|---|---|---|
| Request reuse | Clear disk, Clear memory, Reset counts; Repeated ×12, 1000 images; Fast scroll | Server requests ≈ 12 |
| Cancellation | As above with Slow, 500 images; Fast scroll at 3 screens/frame; Refresh server counts | Server requests far below onStart, because queued loads (about six per host run at once) never reach the wire. **Unverified**: on 2026-11-25 "bodies aborted" stayed 0 on both platforms. |
| Disk cache | Unique, 100; wait for the first screen; Remount | onSuccess climbs; server requests stay flat |
| Memory growth | 3000×2000, 1000; Remount ×20 three times, watching the memory tool | Memory levels off |
| Offline recovery | Unique, 500; scroll part-way; stop the server; scroll on; restart it; Remount | `network` failures, then the rows load |

## Platform differences

These are differences in TurboImage itself:

- **SVG**: `onSuccess` reports the view's size on Android, which draws the SVG
  for the view, and the canvas size on iOS, which keeps a vector. Processed
  SVGs rasterise at the view's size on both.
- **Cookies**: iOS sends the cookies `fetch` stored in `HTTPCookieStorage`.
  Android sends none. Use `source.headers` or signed URLs behind a login.
- **`allowHardware`** is Android-only. **`enableLiveTextInteraction`** is
  iOS-only.
- **`urlCache`** on iOS keeps its own 150 MB store and never stores responses
  over 7.5 MB.
- **Animated images on iOS** show their first frame only while Reduce Motion
  is on or Auto-Play Animated Images is off.
- **Android** runs at most five OkHttp requests per host. More than five loads
  that never finish starve the rest, which the Slow dataset shows if
  cancellation regresses.
- **Physical devices**: Android uses `adb reverse`. An iPhone needs the LAN
  address (see [Run](#run)).

## Known limitations

- Every dataset serves one photo under many names, so a recycled row showing
  the previous row's image looks right. Only the index label tells rows apart.
- On iOS there is no swipe-back gesture. Use the Back button.
