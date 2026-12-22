# Changelog

The changes in each version of `react-native-turbo-image` that an app can notice. Releases before 2.0 are listed on the [GitHub releases page](https://github.com/duguyihou/react-native-turbo-image/releases).

Each `## <version>` section becomes the top of that version's GitHub release, so add one before you tag a version. [Releasing](docs/releasing.md) has the steps.

## 2.0.0-rc.2

### Fixed

- `children` passed to `<TurboImage>` from untyped JavaScript are no longer forwarded to the native view (#535). In development, TurboImage warns once that they are not drawn and points to `TurboImageBackground`. The TypeScript types already refused them.
- Android: a view with no `onProgress` handler gets no progress events, even from a custom image loader that reports progress it was not asked for (#538). The built-in Coil loader already sent none.

## 2.0.0-rc.1

### Fixed

- Android: a load whose view leaves the window and comes back, such as a row a list scrolls away and back, keeps reporting progress and can still be cancelled (#512). Before this fix, a download that restarted after the view came back reported no progress, and cancelling it did not stop it.

### Changed

- Android: the view no longer exports its event names to the legacy bridge (#516). Under the New Architecture, which TurboImage requires, events are unaffected.

## 2.0.0-beta.4

### Breaking

- React Native 0.89 or newer is required (#494). On 0.89 the template's Kotlin version is new enough, so the migration guide no longer has a Kotlin step.
- tvOS is no longer supported (#495). Stay on 1.x for tvOS. The vendored Nuke frameworks now hold iOS slices only, so the npm package is smaller.

### Fixed

- iOS: `require()` images load when `RCTUseAssetCatalog` is on, which is the default for new React Native 0.89 apps (#493). Before this fix, Release builds failed them with `network`.
- iOS: `accessibilityIgnoresInvertColors={false}` now lets an image invert under Smart Invert (#499). The default stays `true`, so photos are not inverted.
- iOS: `onSuccess` reports an SVG's size in pixels, the same as for a bitmap (#498).
- An SVG under `resizeMode="scale-down"` is drawn at its own size when it fits the view, the same as a bitmap (#497). On Android it was stretched to fill the view.
- Android: an animated image under `cachePolicy="memoryOnly"` stays in the memory cache, so other views and prefetches reuse it instead of downloading it again (#484).
- Android: a view that grows after its first layout reloads the image at the larger size instead of staying blurry (#496).
- A `cacheKey` that contains a URI no longer makes a second, wrong memory-cache key (#503).

### Performance

- Android: the library ships a baseline profile, so the first screen of images mounts faster (#482). On a Galaxy S25, the main-thread work to mount 21 images fell from 9.6–10.8 ms to 7.1–8.9 ms.
- Android: the `blur` prop takes about 25% less time (#500).

## 2.0.0-beta.3

### Added

- `onSuccess` reports `cacheType` and `animated` (#471).
- `TurboImageBackground`, which lays out content over an image (#472).
- `paused`, which stops an animated image on its current frame (#473).

### Fixed

- Android: a cancelled download closes its connection (#479).
- Fixes from a review and an audit before 2.0 (#476, #477).

### Performance

- The `blur` prop blurs at a reduced scale (#475).

## 2.0.0-beta.2

### Added

- `TurboImage.getCachePath`, which returns the path of the cached file for a URL (#468).

### Fixed

- Android: `resizeMode="stretch"` still applies after a cross-fade (#463).
- iOS: SVG arcs whose flags run into the next number are drawn correctly (#464).

## 2.0.0-beta.1

The first 2.0 beta, which rebuilds the library on a shared C++ core, with Nuke on iOS and Coil on Android. It requires the New Architecture. [Migrating from 1.x to 2.0](docs/migration-guide.md) lists every change an app needs to make, and the [RFC](docs/rfc/0001-turbo-image-2-native-toolchain.md) explains why each one was made.

It also includes these fixes from 1.x:

- Android: the build skips the explicit Kotlin plugin when AGP registers the `kotlin` extension (#445).
- iOS: the `visualLookUp` analysis type is used only on iOS 17 and newer (#451).
- `style` is optional (#448).
