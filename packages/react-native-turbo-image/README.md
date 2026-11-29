# react-native-turbo-image

Performant image component for React Native, backed by
[Nuke](https://github.com/kean/Nuke) on iOS and
[Coil](https://github.com/coil-kt/coil) on Android.

> **2.0 is in development and not on npm yet.** This is the New
> Architecture-only rewrite. `npm install react-native-turbo-image` gives you
> the stable 1.x line; pre-releases of 2.0 will be published under the `next`
> tag.

## Requirements

- React Native 0.88 or newer, New Architecture only
- iOS 16.0 or newer, built with Xcode 27 or newer. React Native's template targets 15.1: raise `platform :ios` in the `Podfile` and the app's deployment target
- tvOS 16.0 or newer, with react-native-tvos 0.88 or newer: **experimental**, built in CI but never run on a device (Live Text is iOS only)
- Android `minSdk` 24, Kotlin 2.3 or newer. React Native's template ships 2.2 and declares the Kotlin Gradle plugin without a version: in `android/build.gradle`, raise `kotlinVersion` and also add `:$kotlinVersion` to the plugin's `classpath`, or the compiler stays at 2.2 ([diff](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/migration-guide.md#1-check-the-requirements))

## Installation

Once a pre-release is out:

```sh
npm install react-native-turbo-image@next
cd ios && pod install
```

The pod is named `TurboImage` (it was `react-native-turbo-image` in 1.x).
Autolinking handles the rename; a `Podfile` that names the pod directly needs
updating.

## Usage

```tsx
import { TurboImage } from 'react-native-turbo-image';

export function Avatar({ uri }: { uri: string }) {
  return (
    <TurboImage
      source={{ uri }}
      style={{ width: 96, height: 96 }}
      resizeMode="cover"
      cachePolicy="default"
      placeholder={{ blurhash: 'LEHV6nWB2yk8pyo0adR*.7kCMdnj' }}
      onFailure={(event) => console.warn(event.nativeEvent.code)}
    />
  );
}
```

Cache management:

```ts
// Downloads into the disk cache; views decode it at their own size:
await TurboImage.prefetch([{ uri: 'https://example.com/photo.jpg' }]);
// The cached file, for other libraries (null if it isn't on disk):
const path = await TurboImage.getCachePath({ uri: 'https://example.com/photo.jpg' });
await TurboImage.dispose([{ uri: 'https://example.com/photo.jpg' }]);
await TurboImage.clearMemoryCache();
await TurboImage.clearDiskCache();
```

## Documentation

- [Architecture](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/architecture.md)
- [Decision records](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/adr/README.md)
- [Detailed behaviour (RFC 0001)](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/rfc/0001-turbo-image-2-native-toolchain.md)
- [Migrating from 1.x](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/migration-guide.md)
- [Migration plan from 1.x](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/migration-plan.md)
- [Compatibility matrix](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/compatibility-matrix.md)

## License

MIT
