# Native dependency compatibility matrix

What TurboImage 2.0 is built against, which combinations work, and what to
check again when a dependency moves. The pins themselves are in
`scripts/native-versions.env`, and CI fails when a manifest disagrees
(`bun run check:versions`).

Legend: ✅ verified by building (and running, where noted) · 🟡 builds, needs more verification · ❌ incompatible · — not applicable

## Toolchain

| Component | Pinned | Requires |
|---|---|---|
| React Native | 0.89.0 (the oldest supported; 0.88 was dropped before 2.0.0) | Node ≥ 22.11, New Architecture |
| Nuke (SwiftPM) | 14.0.0, the vendored `TINuke` xcframeworks as binary targets (since 2026-11-29) | iOS 16, tvOS 16, Swift tools 6.4 (Xcode 27) |
| Nuke (CocoaPods) | 14.0.0, vendored as `TINuke.xcframework` and `TINukeUI.xcframework` | Same tag, built by `build-nuke-xcframework.sh`; iOS and tvOS slices |
| react-native-tvos (tvOS) | 0.88.1-0 | tvOS 16.0; app from `@react-native-tvos/template-tv` 0.83.0-0, the newest published, with React Native 0.88's scene delegate and an npm `overrides` entry (see the migration guide) |
| Coil | 3.6.3 (`coil-core`, `coil-network-okhttp`, `coil-network-cache-control`, `coil-gif`, `coil-svg`) | **Kotlin ≥ 2.3** in the app (built with 2.4.10) |
| Kotlin (app) | 2.4.21 | — |
| AGP | 9.2.1 (from RN) | Gradle 9.4.1, JDK 17 |
| Android NDK | 28.2.13676358 (from RN 0.89) | — |
| compileSdk / targetSdk / minSdk | 37 / 37 / 24 | — |
| C++ standard | C++20 | Apple Clang (Xcode 27.2), NDK Clang, CMake ≥ 3.22 |
| GoogleTest | 1.17.0 | — |
| Bun | 1.3.13, hoisted linker | — |
| react-native-safe-area-context (example only) | 5.11.1 | — |
| Xcode | 27.2 (local) | Swift tools ≥ 6.4 for Package.swift (Nuke 14) |
| blurhash / thumbhash (npm, devDependencies) | 2.0.5 / 0.1.1 | Reference implementations for the C++ goldens only |

tvOS is experimental: `test-packed-install.sh tvos` loads an image in a
Release app on the Apple TV 4K simulator, and the library builds for the
tvOS device SDK. It has never run on a device. Android TV has not been tried.

## Cross-version matrix

| | RN 0.88.1 (Kotlin 2.2.0 default) | RN 0.88.1 + Kotlin 2.4.21 | RN 0.89.0 (Kotlin 2.3.21 default, NDK 28.2; the workspace pin since 2026-12-11) |
|---|---|---|---|
| Coil 3.6.3 | ❌ metadata 2.4 unreadable by 2.2. The library's Gradle check fails early with a fix-it message | ✅ | ✅ R8 release smoke test passes (0.89.0-rc.1 with Kotlin 2.3.21, so 2.3 reads Coil's 2.4 metadata; 0.89.0 with the pinned 2.4.21, 54/54, 2026-12-11) |
| Android NDK | 27.1 ✅ | 27.1 ✅ | 28.2 ✅ (AGP auto-installs it) |
| iOS (CocoaPods, Release simulator) | — | ✅ | ✅ smoke 54/54 and view tests 45/45 (2026-12-11), with `RCTUseAssetCatalog` on (below) |

RN 0.89 app-side changes, none of them in TurboImage itself:

- Apps must add `@react-native/community-cli-plugin` as a devDependency. `bundle` moved there, and release bundling fails without it.
- `DefaultReactActivityDelegate(activity, name, fabricEnabled)` is removed. The example uses the two-argument form, which also works on 0.88.
- The 0.89 template sets `RCTUseAssetCatalog` in `Info.plist`, so a Release build compiles `require()` images into `RNAssets.bundle` instead of copying them as files, and the URL JS resolves names a file that isn't there. On iOS, TurboImage then takes the image from the catalog as React Native's `<Image>` does (`RCTImageFromLocalAssetURL`). Such an image has nothing to decode, so `allowDownscaling` doesn't shrink it; processing (blur, tint, `resize`) still applies. The example sets the key, so the `requireAsset` smoke scenario covers it. An incremental build can keep a copy of the image from before the key was set and hide a failure; CI builds from scratch.
- Upgrading an existing app: `pod install` keeps `React-Core-prebuilt` at the old version that `Podfile.lock` records, and the build fails on a missing `React/RCTArrayBuffer.h`. Run `pod update React-Core-prebuilt` once.
- The library's `react-native` peer range is `*`, so a pre-release raises no peer warning. A range such as `>=0.88.0` excludes every pre-release, and every react-native-tvos version is one (`0.88.1-0`), so `npm install` would fail for Apple TV apps.

Reproduce with `scripts/eval-rn-version.sh <version>`. The 0.88 columns are history: 0.88 was supported until 2.0.0-beta.3.

| | iOS 15.1 floor (RN default) | iOS 16.0 floor |
|---|---|---|
| Nuke 13.2.3 (pinned until 2026-11-23) | ✅ | ✅ |
| Nuke 14.0.0 (pinned) | ❌ Nuke 14 requires iOS 16 | ✅ the adapter compiled unchanged (`ImagePipeline.Configuration`, `ImageRequest.Options`, `imageID` and `ImageTask.image` are source-compatible). It now plays animations with NukeUI's player (ADR 0012) |

Apps integrate on iOS through CocoaPods only. React Native's SwiftPM integration is not supported since 2026-11-25 (ADR 0015).

| iOS integration (CocoaPods) | Status |
|---|---|
| Debug, simulator | ✅ runs |
| Release, simulator | ✅ smoke test passes |
| Device (arm64) | 🟡 compiles and links (unsigned Release); not run |
| `use_frameworks! :linkage => :static` | 🟡 not yet built |

## Behaviour parity (adapter configuration)

See RFC §4.2. Things to re-verify on every Nuke or Coil bump:

- [ ] `imageID` (Nuke) and `memoryCacheKey`/`diskCacheKey` (Coil) still key both tiers.
- [ ] HTTP caching is still disabled for keyed requests (`withDataCache` sets `urlCache = nil`; `CacheStrategy.DEFAULT` semantics).
- [ ] `urlCache` still obeys `Cache-Control` on both platforms (RFC §4.2a). Coil's `CacheControlCacheStrategy` is `@ExperimentalCoilApi`; the smoke scenarios `urlCache*` assert the requests the fixture server received.
- [ ] Decode-time downscaling still holds (RFC §4.5c): the smoke scenarios `downscaled` and `fullSize`.
- [ ] Coil's `DeDupeConcurrentRequestStrategy` still exists. It is `@ExperimentalCoilApi`.
- [ ] Cancellation drops callbacks (`ImageTask.cancel` / `Disposable.dispose`).
- [ ] Error classification still holds. The smoke test's `cacheMiss` expects `notCached` (Nuke `dataMissingInCache`; Coil's synthetic 504).
- [ ] The R8 mapping keeps `com.turboimage.core.{ResolvedRequest,ResolveFailure,PlaceholderPixels,TurboImageCore}` (CI asserts this).
