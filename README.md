# TurboImage

[![npm](https://img.shields.io/npm/v/react-native-turbo-image/next?label=npm%40next)](https://www.npmjs.com/package/react-native-turbo-image)
[![CI](https://github.com/duguyihou/react-native-turbo-image/actions/workflows/v2-ci.yml/badge.svg?branch=main)](https://github.com/duguyihou/react-native-turbo-image/actions/workflows/v2-ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

TurboImage is an image component for React Native's New Architecture. It
loads images with [Nuke](https://github.com/kean/Nuke) on iOS and
[Coil](https://github.com/coil-kt/coil) on Android. A shared C++ core makes
the caching and loading decisions, so both platforms behave the same way.

> [!NOTE]
> TurboImage 2.0 is in beta and is published under npm's `next` tag.
> `npm install react-native-turbo-image` still installs 1.x, which is
> maintained on the [`1.x`](https://github.com/duguyihou/react-native-turbo-image/tree/1.x) branch.

## Features

- Memory and disk caching, with five cache policies. One policy follows HTTP `Cache-Control`.
- Placeholders from a BlurHash, a ThumbHash, or another image.
- Animated GIF, APNG, and WebP images that you can pause.
- SVG images.
- Native image processing: resize, blur, monochrome, and tint.
- Prefetching and cache control from JavaScript.
- Live Text on iOS.

## Requirements

- React Native 0.89 or newer, with the New Architecture
- iOS 16.0 or newer, built with Xcode 27 or newer
- Android `minSdk` 24, with Kotlin 2.3 or newer

## Installation

```sh
npm install react-native-turbo-image@next
cd ios && pod install
```

React Native's app template targets iOS 15.1. Raise the deployment target
to 16.0, as the [migration guide](docs/migration-guide.md#1-check-the-requirements)
shows.

## Usage

```tsx
import { TurboImage } from 'react-native-turbo-image';

export function Avatar({ uri }: { uri: string }) {
  return (
    <TurboImage
      source={{ uri }}
      style={{ width: 96, height: 96 }}
      resizeMode="cover"
      placeholder={{ blurhash: 'LEHV6nWB2yk8pyo0adR*.7kCMdnj' }}
    />
  );
}
```

The [API reference](packages/react-native-turbo-image/README.md) lists every
prop, event, and static method.

## Documentation

- [API reference](packages/react-native-turbo-image/README.md)
- [Migrating from 1.x](docs/migration-guide.md)
- [Architecture](docs/architecture.md)
- [Design decisions](docs/adr/README.md)
- [Compatibility matrix](docs/compatibility-matrix.md)
- [Benchmark results](docs/benchmark/RESULTS.md)

## Contributing

Read the [contributing guide](CONTRIBUTING.md) to set up the repository, run
the checks, and open a pull request.

## License

TurboImage uses the [MIT license](LICENSE).
