# Migrating from 1.x to 2.0

For app developers. The reasons behind each change are in the [RFC](rfc/0001-turbo-image-2-native-toolchain.md).

2.0 keeps every 1.x prop, event, static method and exported type. It changes the platform underneath, a few defaults, and behaviour that 1.x got wrong or left platform-specific.

## 1. Check the requirements

| | 1.x | 2.0 |
|---|---|---|
| Architecture | Old or New | **New Architecture only** |
| React Native | not pinned | **0.88 or newer** |
| iOS | 13.0 | **16.0**, built with **Xcode 27 or newer** |
| Android | the app's `minSdk` | `minSdk` **24**, **Kotlin 2.3 or newer** |
| tvOS (experimental) | listed in the podspec | **16.0**, with [react-native-tvos](https://github.com/react-native-tvos/react-native-tvos) 0.88 or newer |

Stay on 1.x until your app is on the New Architecture. An app below a floor fails at `pod install` or Gradle configuration with a message that names the requirement.

**Kotlin.** React Native 0.88's template ships 2.2 and declares the Kotlin Gradle plugin without a version, so change both lines in `android/build.gradle`. Setting `kotlinVersion` alone leaves the compiler at 2.2.

```diff
  buildscript {
    ext {
-     kotlinVersion = "2.2.0"
+     kotlinVersion = "2.4.21"
    }
    dependencies {
-     classpath("org.jetbrains.kotlin:kotlin-gradle-plugin")
+     classpath("org.jetbrains.kotlin:kotlin-gradle-plugin:$kotlinVersion")
    }
  }
```

**iOS.** The template targets 15.1. Raise it in the `Podfile` and in the app target's **Minimum Deployments** in Xcode (`IPHONEOS_DEPLOYMENT_TARGET`):

```diff
- platform :ios, min_ios_version_supported
+ platform :ios, '16.0'
```

**tvOS** is experimental: it compiles in CI and has run on the simulator in a fresh react-native-tvos 0.88 app, not yet on a device (see the compatibility matrix). It is the iOS implementation, but `enableLiveTextInteraction` does nothing, as tvOS has no Live Text. An Apple TV app may need two fixes, neither specific to TurboImage:

- **Installed with npm:** react-native-tvos 0.88's `@react-native-tvos/virtualized-lists` makes npm install upstream React Native beside the fork, which breaks native components (`View config getter callback for component ... must be a function`). Check with `npm ls react-native`; fix it with an override in `package.json`:

  ```json
  "overrides": { "react-native": "npm:react-native-tvos@0.88.1-0" }
  ```

- **Built with Xcode 27:** the app must adopt the UIScene lifecycle, or UIKit stops it at launch. React Native 0.88's iOS template has a `SceneDelegate`; react-native-tvos's (0.83) does not yet.

## 2. Install

```sh
npm install react-native-turbo-image@next
cd ios && pod install
```

- **The pod is renamed** from `react-native-turbo-image` to `TurboImage`. Autolinking handles it; update any `Podfile`, `post_install` hook or build script that names the old pod.
- **Gifu and APNGKit are gone**; Nuke plays animated images. If your app had them only through TurboImage, they leave `Podfile.lock`.
- **Nuke 14.0.0 is vendored** as `TINuke.xcframework` and `TINukeUI.xcframework`, under private module names. Add nothing to the `Podfile`; your app can link its own Nuke, of any version, beside it.

### Swift Package Manager is not supported

Install through CocoaPods. 2.0 ships no `Package.swift` for apps, as React Native 0.88's SwiftPM support is a preview. An app converted with `npx react-native spm add` cannot use TurboImage 2.0 yet.

## 3. Change your code

Only three things need an edit in a typical app.

### `cachePolicy="dataCache"` → `"default"`

```diff
- <TurboImage source={{ uri }} cachePolicy="dataCache" />
+ <TurboImage source={{ uri }} cachePolicy="default" />
```

`dataCache` still works in 2.x, with a development warning. The exported `CachePolicy` type no longer includes `'dataCache'`, so a variable that holds it needs `CachePolicy | LegacyCachePolicy` (or `TurboImageProps['cachePolicy']`).

**The default changed** from `urlCache` to `default` (1.x's `dataCache`), for views, `prefetch` and `getSize`. `default` keeps an image until it is evicted or disposed, whatever `Cache-Control` says. To refresh an image at a fixed URL by `Cache-Control`, set `cachePolicy="urlCache"` on its views and on their `prefetch` and `getSize` calls: the two policies have separate disk stores, so neither sees what the other stored.

The five policies, the same on both platforms:

| Policy | Memory | Disk | Network |
|---|---|---|---|
| `default` | read, write | read, write (keyed by `cacheKey` or the URL) | yes |
| `memoryOnly` | read, write | none | yes |
| `noCache` | none | none | yes |
| `cacheOnly` | read | read | **never** |
| `urlCache` | read, write | the HTTP cache, obeying `Cache-Control` | yes |

Only `urlCache` honours `Cache-Control`, `ETag` and `no-store`, now on Android too (1.x: iOS only). `cacheOnly` does not see what `urlCache` stored on disk, and the reverse. On iOS that store is a 150 MB `URLCache`, which keeps no response over 7.5 MB (5% of its size), so such an image downloads again whenever it is not in memory. Android has no such limit.

### Lists that reuse views need `recyclingKey`

When `source` changes, 2.0 keeps the previous image until the new one loads, so there is no blank frame. In a list that reuses views (FlashList), a reused row would then briefly show the previous row's image. Give each image a key for its content:

```diff
  <TurboImage
    source={{ uri: item.avatarUrl }}
+   recyclingKey={item.id}
  />
```

When the key changes with the source, the view is blanked (or shows its placeholder) first, as with expo-image's prop of that name.

### `source` may be a number

`source` also accepts a `require()`d asset. Type code that reads `.uri` as the exported `Source`, and narrow it:

```ts
import type { Source } from 'react-native-turbo-image';

const uri = typeof source === 'number' ? undefined : source.uri;
```

### Deprecated props

These work throughout 2.x, warn once in development, and will be removed in 3.0:

| 1.x prop | Replace with |
|---|---|
| `rounded` | `style={{ borderRadius: 9999 }}`, which is what it now does |
| `indicator` | Your own `<ActivityIndicator>` over the image, between `onStart` and `onCompletion`. `indicator` adds a container view ([below](#rounded-indicator-and-ref)) |
| `placeholder={{ memoryCacheKey }}` | `placeholder={{ uri }}` with the other image's URI, read from memory, then disk, but not from a `memoryOnly` prefetch's full-size entry ([Prefetching](#prefetching-to-the-disk-only)) |
| `format`, `isProgressiveImageRenderingEnabled` | Nothing: both are ignored |
| `cachePolicy="dataCache"` | `cachePolicy="default"` |

The 1.x type names `Start`, `Success`, `Failure`, `Progress`, `Completion`, `Format`, `Indicator` and `IndicatorStyle` are `@deprecated` too; use the `*Event` types.

## New in 2.0, optional

### Prefetching: to the disk only

`TurboImage.prefetch` only downloads, into the disk cache, with no decode and no memory used. A view decodes the image later, from disk, at its own size. The second argument is now an options object; 1.x's policy string still works:

```ts
TurboImage.prefetch(sources, { cachePolicy: 'urlCache' });
TurboImage.prefetch(sources, 'urlCache'); // 1.x's form
```

Under `cachePolicy="memoryOnly"`, and for a local file, there is no disk tier, so prefetch loads the image into memory at full size, as 1.x did. Only a view with `allowDownscaling={false}`, or a `placeholder={{ memoryCacheKey }}`, uses that entry; a view that decodes at its own size (the default) loads the image again. Prefetch with a disk tier for those.

### An image's size before rendering

`TurboImage.getSize(source)` resolves the image's size in pixels, EXIF orientation applied, like React Native's `Image.getSize`:

```ts
const { width, height } = await TurboImage.getSize({ uri: photoUrl });
```

It caches the image like `prefetch`, reading the size from the header without decoding, so the next view loads it from disk. An SVG reports its canvas at the screen's pixel ratio. It rejects with `onFailure`'s codes.

### The cached file, for other libraries

`TurboImage.getCachePath(source)` resolves the absolute path of an image's disk-cache file, or `null`. Use it to hand an image TurboImage already downloaded to a library such as react-native-skia:

```ts
await TurboImage.prefetch([{ uri: photoUrl }]);
const path = await TurboImage.getCachePath({ uri: photoUrl });
const data = path ? await Skia.Data.fromURI(`file://${path}`) : null;
```

It never downloads, so `prefetch` first. It resolves `null` for an image never cached, evicted, or cached only under `memoryOnly`, `noCache` or `urlCache`. The file holds the downloaded bytes, with no image extension, and can be evicted or replaced at any time: read it soon or copy it.

### Pausing an animation

`paused` holds an animated image (GIF, APNG, animated WebP) on its current frame; `false` resumes it. Use it for animations nobody can see, such as behind a modal, or when the user asks for stillness. Stills ignore it. For iOS's motion settings, see [Formats](#formats).

```tsx
<TurboImage source={{ uri: gifUrl }} style={styles.sticker} paused={!isFocused} />
```

### Content over an image

`TurboImageBackground` draws its children over an image, as React Native's `ImageBackground` does for `<Image>`:

```tsx
<TurboImageBackground
  source={{ uri: photoUrl }}
  style={{ width: 300, height: 200 }}
  imageStyle={{ borderRadius: 12 }}
  resizeMode="cover"
>
  <Text style={styles.caption}>{title}</Text>
</TurboImageBackground>
```

`style` and `ref` go to the container, which sets the size the image fills. `imageStyle`, `imageRef` and every other prop (`source`, events, `testID`, accessibility) go to the image.

### Cache sizes

`TurboImage.configureCache` sizes the caches in bytes, with expo-image's names. It is synchronous. Call it once in your entry file, before the first image renders or any other `TurboImage` call, since those build the caches:

```ts
TurboImage.configureCache({ maxDiskSize: 300 * 1024 * 1024 });
```

- Once the caches exist they cannot be resized: it returns `false` and warns in development.
- `maxDiskSize` (default 150 MB) sizes the disk cache that every policy but `urlCache` uses. On Android `urlCache` responses share it; on iOS they keep their own 150 MB store.
- `maxMemoryCost` sizes decoded images in memory. The default scales with the device (a quarter of the app's memory on Android, Nuke's default on iOS); set it only when you have measured.

### Positioning the image, and `scale-down`

`contentPosition` (expo-image's prop, CSS `object-position`) sets where a `cover` crop is taken from, or where `contain`, `center` and `scale-down` place the image. It takes keywords or percentages from an edge; point offsets (`{ top: 10 }`) are not supported yet.

```tsx
<TurboImage source={{ uri: portraitUrl }} resizeMode="cover" contentPosition="top" />
<TurboImage source={{ uri: logoUrl }} resizeMode="contain" contentPosition={{ left: '0%', bottom: '10%' }} />
```

`resizeMode="scale-down"` draws the image at its own size when it fits, and as `contain` when it does not.

### An image as the placeholder

`placeholder` also takes an image, as `{ uri }` or `require('./thumb.jpg')`, such as a thumbnail already cached from a list:

```tsx
<TurboImage source={{ uri: fullUrl }} placeholder={{ uri: thumbnailUrl }} />
```

It gets the source's headers only on the source's origin (scheme, host and port), so credentials never reach another host. It loads unprocessed, has no events, and never covers the loaded image. Like a blurhash, it is removed if the image fails, unless `showPlaceholderOnFailure` is set.

## 4. Behaviour that changed

These compile unchanged but can change what your app does.

### Sizes and memory

- **Images are decoded no larger than their view**, and `onSuccess` reports the decoded size, not the source's.
- A view whose layout grows by half after loading (a rotation, an expanding card) gets a sharper copy, with no events or flash. A `transform` zoom does not change the layout: set `allowDownscaling={false}` on zoomable images.
- There is no downscaling to the view under `resizeMode="center"`, or for `blur` without `resize`.
- A `blur` of 4 or more without `resize` gives a bitmap 2, 4 or 8 times smaller per side, scaled up by the view, and `onSuccess` reports that size. This does not apply under `"center"` or `"scale-down"`, or with `allowDownscaling={false}`.
- **iOS: `resizeMode="center"` draws a photo at the same size as Android**, its pixels over the screen scale, not pixels as points. SVGs are unchanged.

### Events

- `onSuccess` gains `cacheType` and `animated`. `cacheType` is `'memory'` or `'disk'` for the TurboImage cache that served the image, or `'none'` for a download, a local file, a bundled asset, or a `urlCache` HTTP-cache hit (iOS can't tell that from a download). `animated` is true when the image plays; a processed one is a still.
- `onFailure` gains `code`: `'invalidRequest' | 'notCached' | 'network' | 'http' | 'decode' | 'unknown'`, the same on both platforms. `http` is an error status (a 404); `network` is a transport failure or a 504. Branch on `code`; the `error` text differs by platform.
- No source, or an empty `uri`, fails with `invalidRequest` on mount. Render `<TurboImage>` once the URL is known, or expect that event.
- `onCompletion` reports `state: 'cancelled'` when a newer load supersedes one, with no success or failure. Every `onStart` gets exactly one `onCompletion`.
- `onProgress` fires once per whole percent, or per 64 KB without `Content-Length`.

### Placeholders, fade and the indicator

- `fadeDuration` defaults to 300 ms on Android too (1.x: 100 ms). Set `fadeDuration={100}` to keep the old timing.
- The fade now also runs from a placeholder (1.x: none); set `fadeDuration={0}` to keep that. Memory-cache hits never fade.
- More than one placeholder kind throws in development only (1.x: in every build). Release builds pick one.
- `showPlaceholderOnFailure` without a `placeholder` does nothing. 1.x threw.
- `placeholder.memoryCacheKey` accepts the URI or the explicit `cacheKey` the other image used.
- `indicator` shows only for loads over 150 ms, so cache hits never flash it, and never with a `placeholder`.

### Borders and padding

- Border styles (`borderWidth`, `borderColor`, `borderStyle`, `borderRadius`, per edge and corner too) now draw on Android.
- `borderRadius` clips the image and its placeholder on both platforms, where 1.x iOS needed `overflow: 'hidden'`. `overflow: 'visible'` turns it off.
- On Android the image sits inside the border and `padding`, as on iOS. 1.x Android ignored `padding`.

### `rounded`, `indicator` and `ref`

1.x always wrapped the image in a container view. 2.0 adds one only for `indicator`'s spinner; `rounded` is a style on the image view.

- `ref` is the outermost view (the one with `style`) either way, so measuring is unchanged.
- `testID`, accessibility props and `onLayout` go to the image view, as in 1.x: the inner view when there is a container.
- Toggling `indicator` on a mounted image adds or removes the container, which remounts the image view and restarts its load. Keep it set instead. Toggling `rounded` does not remount.

### Caching and the network

- With no `cachePolicy` the policy is `default`, and `Cache-Control` is ignored except under `urlCache` ([above](#cachepolicydatacache--default)).
- An unknown `cachePolicy` or `resizeMode` falls back to the default, with a development warning.
- `TurboImage.prefetch` only downloads to disk ([Prefetching](#prefetching-to-the-disk-only)), and resolves `false` when any source fails (1.x: always `true`).
- `TurboImage.dispose` now removes the image from memory and disk; in 1.x it did nothing. On Android, `dispose` and `clearDiskCache` reject with code `disk` if the disk cache cannot be written to.
- A URL's scheme and host are lower-cased and its `#fragment` dropped in the cache key, so `HTTPS://CDN.example.com/a.png#x` and `https://cdn.example.com/a.png` share one entry. An explicit `cacheKey` is used as written.
- `source.headers` are sent but not part of the cache key. A header value with anything but tab and printable ASCII (CR, LF, NUL, `café`), or a name that is not an HTTP token, fails with `invalidRequest` on both platforms. Percent-encode or Base64 non-ASCII values.
- Local sources (`file://`, `content://`, `android.resource://`, `require()`) never enter the disk cache, and `cacheOnly` does not block them.
- A `data:` URI fails with `invalidRequest` on both platforms, like any scheme but `http`, `https` and the local ones. Write the bytes to a file and pass its `file://` URL.
- Android sends a `User-Agent` of `<App>/<version> TurboImage/<version> (Android <release>)`, not OkHttp's default, which some CDNs refuse.
- A `network` failure is retried when the app returns to the foreground and, in the foreground, when the network comes back. Local sources and `http` errors are not.
- On Android, the library declares `INTERNET` and `ACCESS_NETWORK_STATE` (1.x: none), normal permissions granted at install with no prompt. An app that removes the second with `tools:node="remove"` still works, but retries only on the return to the foreground.
- Cookies are unchanged: iOS sends the shared `HTTPCookieStorage`'s cookies (those `fetch` set), Android sends none. To authorise images on both, use a signed URL or put the session in `source.headers` (`Cookie` or `Authorization`). A cached image outlives the session, so clear the caches on logout.

### Processors

- `resize`, `blur`, `monochrome` and `tint` share one cross-platform implementation, so results differ slightly from 1.x on both platforms.
- `blur` is a Gaussian σ in pixels of the (resized) image. On Android it now applies at the original size, not the view's, so it looks weaker on a large photo. Add `resize` for a blur that looks the same at any source size.
- A `blur` without `resize` runs on a smaller copy, for a fraction of the time and memory, and looks the same.
- `resize` is no longer needed to avoid decoding a large image into a small view, and alone it adds a separate cache entry. Keep it with `blur`, to share one bitmap between views of different sizes, or to bound the bitmap kept under `allowDownscaling={false}` (the decode is still full size).
- A `monochrome` colour's alpha is now the effect's intensity.
- A response that is not an image (an HTML error page with `200`) fails with `code: 'decode'` on both platforms.
- Processors on an animated image give a still on iOS too. 1.x iOS ignored them and animated the raw data.

### Formats

- `format` is ignored: GIF, APNG, animated WebP and SVG are detected from the bytes. `isProgressiveImageRenderingEnabled` is ignored, and had no effect in 1.x either. Delete both.
- On iOS an animation shows its first frame while Reduce Motion is on or Auto-Play Animated Images is off (Settings › Accessibility › Motion), and `paused={false}` does not override that. Animations loop while shown, on both platforms.
- On iOS, Smart Invert no longer inverts images.

### Jest

`<TurboImage>` renders under React Native's Jest preset alone, with no mock or `transformIgnorePatterns` exception, as in 1.x. Mock `react-native-turbo-image` in tests that call the statics (`prefetch`, `getSize` and the rest), which need the native module.

## 5. SVG on iOS and App Review

On iOS, 2.0 renders SVG as 1.x did, through Apple's private CoreSVG framework, looked up at run time (`dlsym`). If a future iOS removes it, an SVG fails with `code: 'decode'` instead of crashing the app.

[SDWebImageSVGCoder](https://github.com/SDWebImage/SDWebImageSVGCoder) does the same, and its maintainers report shipping App Store apps with it, but it is private-API use that Apple could flag in review. If that risk is not acceptable, do not load SVG through TurboImage on iOS: convert the assets to PDF or PNG, or use a library such as react-native-svg. Android uses `coil-svg` and has no such concern.

## 6. Checklist

- [ ] New Architecture, React Native 0.88+, Kotlin 2.3+, iOS 16.0+ (in the `Podfile` and Xcode)
- [ ] No `Podfile` or script names the `react-native-turbo-image` pod
- [ ] `cachePolicy="dataCache"` replaced with `"default"`
- [ ] Images relying on `Cache-Control` with no `cachePolicy`, and their `prefetch` calls, set `cachePolicy="urlCache"`
- [ ] Images in recycled lists have a `recyclingKey`
- [ ] Code that reads `source.uri` handles a numeric source
- [ ] `onFailure` handlers branch on `code`
- [ ] Zoomable or growing images set `allowDownscaling={false}`
- [ ] `format` and `isProgressiveImageRenderingEnabled` removed
- [ ] No development warnings about deprecated props (`rounded`, `indicator`, `placeholder.memoryCacheKey`)
- [ ] You have decided whether SVG through CoreSVG is acceptable on iOS
