# react-native-turbo-image

TurboImage is an image component for React Native's New Architecture. It
loads images with [Nuke](https://github.com/kean/Nuke) on iOS and
[Coil](https://github.com/coil-kt/coil) on Android.

> **2.0 is in beta.** npm publishes it under the `next` tag. Until 2.0.0,
> `npm install react-native-turbo-image` installs the stable 1.x release.

## Requirements

- React Native 0.89 or newer, with the New Architecture
- iOS 16.0 or newer, built with Xcode 27 or newer
- Android `minSdk` 24, with Kotlin 2.3 or newer

React Native's app template targets iOS 15.1. Raise the deployment target to
16.0, as the [migration guide](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/migration-guide.md#1-check-the-requirements)
shows.

## Installation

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

Content over an image, as with React Native's `ImageBackground`:

```tsx
import { TurboImageBackground } from 'react-native-turbo-image';

<TurboImageBackground source={{ uri }} style={{ width: 300, height: 200 }} resizeMode="cover">
  <Text>Caption</Text>
</TurboImageBackground>;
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

## Props

`<TurboImage>` takes React Native's `View` props (`style`, `testID`,
accessibility) and these. It takes no children; use `TurboImageBackground`.

| Prop | Type | Default | |
|---|---|---|---|
| `source` | `{ uri, cacheKey?, headers? }` or `require()` | required | `http(s)` and `file://`; on Android also `content://` and `android.resource://`. `headers` are sent with the request and are not part of the cache key |
| `placeholder` | `{ blurhash }`, `{ thumbhash }`, `{ uri }` or `require()` | | Shown until the image loads. One kind at a time. `thumbhash` is base64 |
| `showPlaceholderOnFailure` | `boolean` | `false` | Keep the placeholder when the load fails |
| `cachePolicy` | `'default'`, `'memoryOnly'`, `'noCache'`, `'cacheOnly'`, `'urlCache'` | `'default'` | See [Cache policies](#cache-policies) |
| `resizeMode` | `'contain'`, `'cover'`, `'stretch'`, `'center'`, `'scale-down'` | `'contain'` | React Native's `<Image>` defaults to `'cover'` |
| `contentPosition` | `'top'`, `'bottom right'`, … or `{ top: '20%' }` | centred | Where a `cover` crop is taken from, or where the other modes put the image. Percentages only, no point offsets |
| `recyclingKey` | `string` | | Set it to the row's id in a list that reuses views. When it changes with `source`, the view clears before the new load, not after |
| `fadeDuration` | `number` (ms) | `300` | Cross-fade to the loaded image. Skipped on memory-cache hits; `0` turns it off |
| `allowDownscaling` | `boolean` | `true` | Decode no larger than the view. Set `false` for an image zoomed by `transform` |
| `resize` | `number` (points) | | Target width. Aspect kept, never upscaled |
| `blur` | `number` | | Gaussian sigma in pixels of the image |
| `monochrome` | colour | | Maps luminance onto the colour; `'white'` is greyscale |
| `tint` | colour | | Fills the opaque area with the colour |
| `paused` | `boolean` | `false` | Holds a GIF, APNG or animated WebP on its current frame |
| `enableLiveTextInteraction` | `boolean` | `false` | iOS only |
| `accessibilityIgnoresInvertColors` | `boolean` | `true` | iOS only. Keeps the image out of Smart Invert; `false` lets it invert, as for an icon. React Native's `<Image>` defaults to `false` |
| `allowHardware` | `boolean` | `true` | Android only. `false` gives a software bitmap, for code that reads pixels |

Processors run in the order `resize`, `blur`, `monochrome`, `tint`. An
animated image with a processor becomes a still.

`rounded`, `indicator`, `format`, `isProgressiveImageRenderingEnabled` and
`placeholder.memoryCacheKey` are 1.x props, deprecated and removed in 3.0.
The [migration guide](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/migration-guide.md#deprecated-props)
has their replacements.

### Cache policies

| `cachePolicy` | Memory | Disk | Network |
|---|---|---|---|
| `'default'` | read and write | read and write | yes |
| `'memoryOnly'` | read and write | no | yes |
| `'noCache'` | no | no | yes |
| `'cacheOnly'` | read | read | no |
| `'urlCache'` | read and write | the HTTP cache, obeying `Cache-Control` | yes |

Every policy but `'urlCache'` ignores HTTP freshness headers: a cached image
is served until it is evicted or disposed. The `'urlCache'` store is separate,
so `'cacheOnly'` does not see what `'urlCache'` stored.

For images that must not stay on disk, such as authenticated images an app
removes at logout, use `'memoryOnly'` and call `clearMemoryCache()`. Do not
rely on `clearDiskCache()` or `dispose()` to stop downloads that are still
running.

### Events

Each handler receives `event.nativeEvent`. Per load:
`onStart`, then `onProgress` any number of times, then `onSuccess` or
`onFailure`, then `onCompletion`.

| Event | `nativeEvent` | |
|---|---|---|
| `onStart` | `{ state: 'running' }` | Not sent for a request rejected as `invalidRequest` |
| `onProgress` | `{ completed, total }` | Bytes. `total` is `-1` without `Content-Length`. About one event per percent. `completed` never decreases, and a successful load ends at 100% |
| `onSuccess` | `{ width, height, source, cacheType, animated }` | The decoded size in pixels. `cacheType` is `'memory'`, `'disk'` or `'none'` |
| `onFailure` | `{ code, error }` | `code` is `'invalidRequest'`, `'notCached'`, `'network'`, `'http'`, `'decode'` or `'unknown'`. Branch on `code`; `error` is diagnostic text |
| `onCompletion` | `{ state }` | `'completed'`, or `'cancelled'` when a newer load replaced this one. One per `onStart` |

Progress may pause, for example while a list has the view off screen. If
the download starts again, its progress is not reported until it passes the
point already reported. There is one exception. If the first download and
the restarted one disagree on whether `total` is known, `completed` can go
back once.

After a `'network'` failure the view retries once when the app returns to
the foreground, as a new load with its own events.

### Static methods

| Method | Returns | |
|---|---|---|
| `TurboImage.prefetch(sources, { cachePolicy }?)` | `Promise<boolean>` | Downloads to the disk cache without decoding. `true` only if every source loaded |
| `TurboImage.getSize(source, cachePolicy?)` | `Promise<{ width, height }>` | The image's own size in pixels, read from the file header. Caches the image |
| `TurboImage.getCachePath(source)` | `Promise<string \| null>` | The cached file's path, or `null`. Never downloads |
| `TurboImage.dispose(sources)` | `Promise<void>` | Evicts the sources from memory and disk. A load of the same source still running may cache it again afterwards, so unmount its views first |
| `TurboImage.clearMemoryCache()` | `Promise<void>` | |
| `TurboImage.clearDiskCache()` | `Promise<void>` | Everything on disk when it is called is gone once the promise resolves. A load still running may cache its image afterwards, so unmount image views first to be sure nothing stays on disk |
| `TurboImage.configureCache({ maxDiskSize?, maxMemoryCost? })` | `boolean` | Sizes in bytes. Call once at startup, before any image; returns `false` if the caches already exist |

### TurboImageBackground

Takes every `<TurboImage>` prop, with these differences: `style` and `ref`
go to the container, which sets the size; `imageStyle` and `imageRef` go to
the image, which fills it.

## Documentation

- [Architecture](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/architecture.md)
- [Decision records](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/adr/README.md)
- [Detailed behaviour (RFC 0001)](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/rfc/0001-turbo-image-2-native-toolchain.md)
- [Migrating from 1.x](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/migration-guide.md)
- [Compatibility matrix](https://github.com/duguyihou/react-native-turbo-image/blob/main/docs/compatibility-matrix.md)

## License

MIT
