# Changelog

The changes in each version of `react-native-turbo-image` that an app can notice. Releases before 2.0 are listed on the [GitHub releases page](https://github.com/duguyihou/react-native-turbo-image/releases).

Each `## <version>` section becomes the top of that version's GitHub release, so add one before you tag a version. [Releasing](docs/releasing.md) has the steps.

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
