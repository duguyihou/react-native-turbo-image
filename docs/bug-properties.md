# Fixed bugs and the properties that hold them

Every bug this project has fixed, and the test that now states the invariant
it broke. A property test checks that invariant against generated inputs
rather than the one input from the report, so the bug cannot come back in a
neighbouring shape.

Sources: every `fix` commit in `git log`, the closed bug issues, and the
fixes made since 2.0's code landed. The 2.0 development history before
`4c5493b` is one squashed commit, so bugs found and fixed inside it are not
listed one by one; the tests written with them are in the suites below.

Where the properties live, and how to run them:

| Layer | File | Run |
|---|---|---|
| C++ core | `packages/react-native-turbo-image/cpp/tests/PropertyTest.cpp` | `bun run test:core` |
| JS | `packages/react-native-turbo-image/src/__tests__/properties.test.tsx` | `bun run test` |
| iOS adapter | `packages/react-native-turbo-image/ios/Tests/NukeAdapterTests/SVGArcSpellingPropertyTests.swift` | `bun run test:ios` |

The core and JS suites print a failing case's seed and take
`TURBOIMAGE_PROPERTY_SEED` and `TURBOIMAGE_PROPERTY_CASES`.

## Held by a property

Most 1.x bugs lived in native view code that 2.0 replaced with the core, so
their invariants are now the core's. "Lifecycle" is
`TheViewLifecycleKeepsItsPromisesUnderAnySchedule`, one model of a view that
checks all its rules after every step.

| Bug | What went wrong | Invariant | Property |
|---|---|---|---|
| #41 `6cd377c`, #115 `4e3ed5a`, #150 `0fafd2f`, #165 `8e8987d`, #206 `c7c62b6` | Prop setters appended to a stored list of processors (on the view manager, then on the view), so stages ran twice, in arrival order, or on another image | A spec holds each stage once and they run in one order | core `ProcessingRunsEachStageOnceInItsOrder` |
| #136 `0c00c59`, #206 `c7c62b6` | Android passed `resize` in dp where pixels were due | `resize` and the screen scale enter only as their product; `blur` is never scaled | core `ResizeIsInPointsAndBlurInPixels` |
| #343 `7539fa4` | A new `tint` did not reload, and every colour shared one cache identifier | Props that draw different pixels are different requests with different processor keys | core `PropsThatDrawDifferentPixelsNeverShareARequestOrAVariant` |
| #356 `1f4c356` | Android's cast of `source.headers` always gave null | Valid headers reach the loader as written, in order, from every shape JS accepts | core `ValidHeadersReachTheLoaderUnchangedAndInOrder`; JS "sends the same headers whichever shape they were given in" |
| #314 `ca18d2c`, #317 `d7fe16d` | The SVG decoder was chosen by how the URL ended | How a URI is spelled changes only its URL and key, never how it is loaded | core `HowAURIIsSpelledNeverChangesHowItIsLoaded` |
| #175 `b6f47fe`, #342 `61453fb`, #400 `69b5a8f` | `resizeMode` was set on a view that did not draw the image, the GIF or the placeholder | Contain, cover and stretch give different rects whenever the shapes differ, each with its own guarantee | core `ContainCoverAndStretchDifferWheneverTheShapesDo`, `PlacedImagesFitCoverAndKeepTheirShape` |
| #365 `210a3e0`, #402 `fc965d4`, #170 `d06b1bd` | A changed source only set a flag; a view detached mid-load was cancelled and never restarted | A valid request starts its load in the same call, and every start gets one completion | core Lifecycle |
| #340 `c0cae80`, #403 `bfa73b1` + `e562921`, PR #442 `60b662d` | Every prop update, and every return to the foreground, restarted the load | A prop outside the request touches only the placeholder; a retry runs once per retryable failure | core Lifecycle |
| #388 `1c5b0ae` | Going to the background set the request to nil and blanked the image | Only a new request, its failure or a recycle takes an image off screen | core Lifecycle |
| #360 `5ab1430` | A failed load never looked up a `memoryCacheKey` placeholder; `{}` passed the one-placeholder check | Over a failure with `showPlaceholderOnFailure` the current placeholder, of any kind, has been asked for; without it the view is blank; more than one kind is rejected | core Lifecycle; JS "is rejected exactly when it names more than one kind" |
| #412, #387, #286 `dc44e26` | Without `resize`, Android decoded every image at full size | A request decodes the original only for `allowDownscaling={false}`, `blur` without `resize`, or `center` | core `DecodeTargetsFollowTheirPrecedence` |
| PR #426 `107284d` | A thumbhash that decoded to a zero side crashed bitmap creation | A decoded hash has both sides at least 1 px and a buffer of exactly its size | core `ThumbhashesDecodeWithin32PixelsOrNothing`, `BlurhashesDecodeToTheAskedSizeOrNothing` |
| `85e7d64` | `sameOrigin` matched two empty hosts; a monochrome under an opaque tint split the cache; an invalid request decoded its placeholder twice | Headers never go to another host; same pixels, same spec; one placeholder request per transaction | core `SameOriginNeverSendsHeadersToAnotherHost`, `AnOpaqueTintHidesMonochromeSoTheSpecDropsIt`, Lifecycle |
| PR #477 | A URI whose only `://` is in its query or fragment had an origin, and its cache key none | Canonicalising a URI never changes whether it has an origin | core `CanonicalisingKeepsTheOrigin` |
| #236 `ccac91a` | JS always sent an `indicator` object, so a spinner showed on every image | The spinner shows exactly while an asked-for indicator's load has run 150 ms, with no placeholder and no remount | JS "spins exactly while a load it was asked to show has run for 150 ms" |
| #284 `ed981db` | `style` went to the inner view, so borders drew nothing on Android | The app's style lands whole on the outermost view | JS "puts the app's style on the outermost view, whatever else is set" |
| #312, #347 `c29ec9e` | An unset or unknown `resizeMode` reached native | Native receives a value of the spec, or nothing | JS "send native a value of the spec, or nothing" |
| #318 | A `source` not yet built crashed the Android view manager | `source` always reaches native as an object with a string `uri` | JS "always reaches native as an object with a string uri" |
| #382 `4acd408` | CoreSVG misread arcs whose flags run into the next number | Respelling keeps every command, number and flag in order, changes only arc paths, and is stable on any bytes | iOS `SVGArcSpellingPropertyTests` |

Each new property was checked against its bug: with the bug put back into
the source, the property fails (`tmp/bug-inventory/mutate.py` and
`mutate-js.py` hold the mutations; they are not part of the repository).

## Not a property

These broke something a generated input cannot reach from the three suites
above: a platform object, a build, or a promise held by the native module.
"Example test" names a fixed-input test that covers the fix today.

| Bug | What went wrong | Why no property | Example test |
|---|---|---|---|
| #414 `914394d` | Coil's cross-fade kept the image's shape under `stretch` | Needs a drawn Android view | `LoadingTest.aFadedImageUnderStretchFillsTheView`, `underStretchTheImageFadedFromStaysStretched` |
| #132 `37c1c48`, #225 `62068a1` | `prefetch` resolved before any request finished, or did nothing | The promise is the native module's | `prefetchReportsWhetherTheImageLoaded` (both adapters), smoke `prefetchThenCacheOnly` |
| #425 `94a8929`, #396 | Overlapping `prefetch` calls, or an empty list on Android, never settled | As above | `overlappingPrefetchesSettleIndependently`, `prefetchingAnEmptyListResolvesTrue` (Android module test), their iOS view-test counterparts |
| #165 `8e8987d` (Android), #340 `c0cae80` (payload) | `onFailure` registered under another name; `onSuccess` used the wrong key | Event names and payloads are Codegen's now | smoke `network`, `lifecycle` |
| #126 `d1b0670` | `clearDiskCache` left the keyed disk cache | Needs both real disk caches | smoke `clearCaches` |
| #292 `38127c1` | A release build's bare resource name reached the loader | Resolved in Kotlin (`SourceUris.kt`) | smoke `requireAsset` |
| PR #477 | A non-string `uri` passed to the Android cache module threw on the main thread | The promise is the native module's | `TurboImageModuleTest` |
| PR #477 | A network callback the system refused threw in the first view's constructor | Needs the system's callback limit | `aNetworkCallbackTheSystemRefusesIsNotRegisteredAndDoesNotThrow` |
| PR #477 | A decoded hash placeholder was posted to an unattached view from a worker thread | Needs an Android view | `aHashPlaceholderShowsOnAViewThatIsNotAttached` |
| PR #477 | Nuke kept any image costing a tenth of the memory limit or more out of the cache | Needs Nuke's cache | `anImageOverATenthOfTheLimitIsStillCached` |
| PR #479 | A cancelled load on Android kept downloading to its last byte: Coil reads the response body in a call nothing interrupts | Needs a real connection and a server that sees it close | `aCancelledLoadClosesItsDownload`, `cancellingOneOfTwoLoadsOfAnImageLeavesTheOtherToLoad` |
| #216 `eaeb15d` | `fadeDuration` in milliseconds read as seconds | Native animation timing | none found |
| #210 `3ff9fd8`, #162 `dc7f6ca`, PR #420 `e562921`, #440 `65d2c2b`, PR #441 `ab97690` | State shared by every view, a process-wide decoder, retain cycles, a loader per image, a pipeline per access | Structure, not a function of inputs | none found |
| #405 `6aaa728` | NukeUI's default placeholder covered `backgroundColor` | Needs a drawn iOS view | none found |
| #435 `e3f5600`, `ccc1fa0` | `style` typed as `ImageStyle`, and required | Compile-time | `bun run typecheck` |
| #366 `78086d7`, `524aaf0`, #373 `7dff435`, #407 `e10b810`, #450 `ae304db`, #436 `18f9a83`, PR #445 `091a5fe`, #410 `bfdace1` | tvOS, Intel simulator, deployment target, iOS 16 symbols, a stale bridge declaration, AGP 9, 16 KB pages | Builds and linking | the CI build matrix |
| `7fc3463`, `ff6f23f` | The smoke script raced the emulator's network; Nuke's licence was not shipped | Not library behaviour | none |
