# Migrating from 1.x to 2.0

For app developers. The reasons behind each change are in the [RFC](rfc/0001-turbo-image-2-native-toolchain.md); how the port was staged is in the [migration plan](migration-plan.md).

2.0 keeps the 1.x JavaScript API: every 1.x prop, event, static method and exported type still exists, so most apps need to change very little code. What changes is the platform underneath, a few defaults, and some behaviour that 1.x got wrong or left platform-specific.

## 1. Check the requirements

| | 1.x | 2.0 |
|---|---|---|
| Architecture | Old or New | **New Architecture only** |
| React Native | not pinned | **0.88 or newer** |
| iOS | 13.0 | **16.0**, built with **Xcode 27 or newer** |
| Android | the app's `minSdk` | `minSdk` **24**, **Kotlin 2.3 or newer** |
| tvOS (experimental) | listed in the podspec | **16.0**, with [react-native-tvos](https://github.com/react-native-tvos/react-native-tvos) 0.88 or newer |

If your app is still on the Old Architecture, stay on 1.x until it has moved.

An app on React Native older than 0.88 fails at `pod install` and at Gradle configuration with a message that names the version it found.

On Apple TV, `enableLiveTextInteraction` does nothing: tvOS has no Live Text. Everything else is the iOS implementation. tvOS support is **experimental**: it compiles in CI, and it has been built and run in a fresh react-native-tvos 0.88 app on the simulator, not yet on a device (see the compatibility matrix). Two things an Apple TV app may need, neither specific to TurboImage:

- **Installed with npm:** react-native-tvos 0.88's `@react-native-tvos/virtualized-lists` makes npm install upstream React Native beside the fork, and two React Natives in one bundle break native components (`View config getter callback for component ... must be a function`). Check with `npm ls react-native`, and fix it with an override in `package.json`:

  ```json
  "overrides": { "react-native": "npm:react-native-tvos@0.88.1-0" }
  ```

- **Built with Xcode 27:** the app must adopt the UIScene lifecycle, or UIKit stops it at launch. React Native 0.88's iOS template has a `SceneDelegate`; react-native-tvos's template (0.83) does not yet.

The Kotlin floor comes from Coil 3.6.3. React Native 0.88's app template ships Kotlin 2.2, so most apps have to raise it in `android/build.gradle`. Change both lines: the template declares the Kotlin Gradle plugin without a version, so setting `kotlinVersion` alone leaves the compiler at 2.2.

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

An app whose Kotlin compiler is too old fails at Gradle configuration with a message that names the version it found.

The iOS floor comes from Nuke 14. React Native 0.88's app template targets iOS 15.1, so most apps have to raise it too, in the `Podfile` and in the app target's **Minimum Deployments** setting in Xcode (`IPHONEOS_DEPLOYMENT_TARGET`):

```diff
- platform :ios, min_ios_version_supported
+ platform :ios, '16.0'
```

With a lower target, `pod install` stops with a message that the `TurboImage` pod needs a higher minimum deployment target.

## 2. Install

```sh
npm install react-native-turbo-image@next
cd ios && pod install
```

- **The pod is renamed** from `react-native-turbo-image` to `TurboImage`. Autolinking handles it. If your `Podfile`, a `post_install` hook or a build script names the old pod, update the name.
- **Gifu and APNGKit are gone.** Animated images are played by Nuke. If your app depended on those pods only through TurboImage, they disappear from `Podfile.lock`.
- **Nuke is vendored** as prebuilt `TINuke.xcframework` and `TINukeUI.xcframework` inside the package (Nuke 14.0.0 under private module names), so there is nothing extra to add to the `Podfile`, and an app can link its own Nuke, of any version, beside it.

### Swift Package Manager is not supported

Apps install TurboImage through CocoaPods. React Native 0.88's own SwiftPM integration is a preview that gives a library like this one no stable way to depend on React, so 2.0 does not ship a `Package.swift` for apps. An app converted with `npx react-native spm add` cannot use TurboImage 2.0 yet.

## 3. Change your code

Only three things need an edit in a typical app.

### `cachePolicy="dataCache"` → `"default"`

```diff
- <TurboImage source={{ uri }} cachePolicy="dataCache" />
+ <TurboImage source={{ uri }} cachePolicy="default" />
```

`dataCache` still works throughout 2.x as a prop value and logs a warning in development. It will be removed in 3.0. The exported `CachePolicy` type now names 2.0's five policies and no longer includes `'dataCache'`, so a 1.x variable typed `CachePolicy` that holds it needs `CachePolicy | LegacyCachePolicy` (or `TurboImageProps['cachePolicy']`).

**The default changed.** With no `cachePolicy`, a view, `prefetch` and `getSize` now use `default`, which is 1.x's `dataCache`. In 1.x they used `urlCache`. The difference: `default` keeps an image until it is evicted or disposed, whatever the server's `Cache-Control` says. An app that relied on `Cache-Control` to refresh an image at a fixed URL needs `cachePolicy="urlCache"`, on the views and on any `prefetch` or `getSize` for them. The two policies use separate disk stores, so a view under one cannot see what a prefetch under the other stored.

2.0 has five policies, the same on both platforms:

| Policy | Memory | Disk | Network |
|---|---|---|---|
| `default` | read, write | read, write (keyed by `cacheKey` or the URL) | yes |
| `memoryOnly` | read, write | none | yes |
| `noCache` | none | none | yes |
| `cacheOnly` | read | read | **never** |
| `urlCache` | read, write | the HTTP cache, obeying `Cache-Control` | yes |

`urlCache` is the only policy that honours `Cache-Control`, `ETag` and `no-store`, and in 2.0 it does so on Android too (1.x: iOS only). It keeps its own disk store, so a `cacheOnly` load does not see what a `urlCache` load stored on disk, and the reverse. On iOS that store is a 150 MB `URLCache`, which does not keep a response larger than 5% of its size (7.5 MB): such an image is downloaded again whenever it is not in memory. Android has no such limit.

### Lists that reuse views need `recyclingKey`

When `source` changes, 2.0 keeps the previous image on screen until the new one has loaded, so a changed URL swaps without a blank frame. In a list that reuses views (FlashList), that means a reused row would briefly show the previous row's image. Give each image a key that identifies its content:

```diff
  <TurboImage
    source={{ uri: item.avatarUrl }}
+   recyclingKey={item.id}
  />
```

When the key changes together with the source, the view is blanked (or shows its placeholder) first. This is the same contract as expo-image's prop of that name.

### `source` may be a number

`source` now also accepts a `require()`d asset. Code that reads `.uri` off a source should type it as the exported `Source` and narrow it first:

```ts
import type { Source } from 'react-native-turbo-image';

const uri = typeof source === 'number' ? undefined : source.uri;
```

### Deprecated props

These still work throughout 2.x, log a warning once in development, and will
be removed in 3.0:

| 1.x prop | Replace with |
|---|---|
| `rounded` | `style={{ borderRadius: 9999 }}` (what `rounded` now does) |
| `indicator` | Your own `<ActivityIndicator>` over the image, shown between `onStart` and `onCompletion`. `indicator` forces a container view around the image (see below) |
| `placeholder={{ memoryCacheKey }}` | `placeholder={{ uri }}` with the other image's URI. It is also read from the memory cache, and from the disk when it is not there, though not from the full-size entry a `memoryOnly` prefetch leaves (see "Prefetching: to the disk only") |
| `format`, `isProgressiveImageRenderingEnabled` | Nothing: both are ignored in 2.0 |
| `cachePolicy="dataCache"` | `cachePolicy="default"` (above) |

The 1.x type names (`Start`, `Success`, `Failure`, `Progress`, `Completion`,
`Format`, `Indicator`, `IndicatorStyle`) are marked `@deprecated` too. Use the
`*Event` types.

## New in 2.0, optional

### Prefetching: to the disk only

`TurboImage.prefetch` now only downloads, into the disk cache: no decode and no memory used. A view that shows the image later decodes it from the disk, at the view's size. 1.x also decoded each image into the memory cache at its own size, which no view showing it smaller ever reads: views decode at their own size, under their own memory entries, so a full-size decode only pushed other images out of the cache.

The second argument is now an options object, with the cache policy inside it. 1.x's form, a policy string, still works:

```ts
TurboImage.prefetch(sources);
// 1.x's form, still accepted:
TurboImage.prefetch(sources, 'urlCache');
// The same with options:
TurboImage.prefetch(sources, { cachePolicy: 'urlCache' });
```

Under `cachePolicy="memoryOnly"`, and for a local file, there is no disk tier, so the image is loaded into memory at full size, as 1.x did. Only a view with `allowDownscaling={false}`, or a `placeholder={{ memoryCacheKey }}`, uses that entry: a view that decodes for its own size (the default) keeps its own smaller copy and is never handed the full-size bitmap, so it loads the image again. Prefetch with a disk tier for those views.

### An image's size before rendering

`TurboImage.getSize(source)` resolves the image's own size in pixels, with its EXIF orientation applied, like React Native's `Image.getSize`:

```ts
const { width, height } = await TurboImage.getSize({ uri: photoUrl });
```

It loads the image into the caches like `prefetch`, but reads the size from the file's header rather than decoding it, so the view that shows it next loads from the disk. An SVG reports its canvas at the screen's pixel ratio. It rejects with `onFailure`'s codes.

### The cached file, for other libraries

`TurboImage.getCachePath(source)` resolves the absolute path of the file the disk cache keeps for an image, or `null`. Use it to hand an image TurboImage already downloaded to another library, such as react-native-skia, without downloading it again:

```ts
await TurboImage.prefetch([{ uri: photoUrl }]);
const path = await TurboImage.getCachePath({ uri: photoUrl });
const data = path ? await Skia.Data.fromURI(`file://${path}`) : null;
```

It never downloads, so `prefetch` first. It resolves `null` for an image that was never cached, was evicted, or was cached only under `memoryOnly`, `noCache` or `urlCache` (whose HTTP cache has no stable file). The file holds the downloaded bytes and has no image file extension. The cache can evict or replace it at any time, so read it soon, or copy it somewhere of your own.

### Pausing an animation

`paused` holds an animated image (GIF, APNG, animated WebP) on its current frame; `false` resumes it. Pause animations a user can't see, such as those behind a modal or in a row scrolled half off screen, or when the user asks for stillness:

```tsx
<TurboImage source={{ uri: gifUrl }} style={styles.sticker} paused={!isFocused} />
```

Stills ignore it. On iOS an animation also holds still while Reduce Motion is on or Auto-Play Animated Images is off, and `paused={false}` does not override either setting.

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

`style` and `ref` go to the container, which sets the size; the image fills it. `imageStyle` and `imageRef` go to the image, as does every other prop: `source`, the events, `testID` and accessibility.

### Cache sizes

`TurboImage.configureCache` sizes the caches, in bytes, with expo-image's names. Call it once at startup, in your entry file, before the first image renders and before any other `TurboImage` call (`prefetch`, `getSize` and the rest build the caches too):

```ts
TurboImage.configureCache({ maxDiskSize: 300 * 1024 * 1024 });
```

- It is synchronous: it has taken effect when it returns. It returns `false`, and warns in development, if the caches already exist; they cannot be resized once built.
- `maxDiskSize` (default 150 MB) sizes the disk cache every policy but `urlCache` uses. On Android the `urlCache` policy's HTTP responses share it; on iOS they live in a store of their own, which keeps its 150 MB.
- `maxMemoryCost` sizes decoded images in memory. The default scales with the device (a quarter of the app's memory on Android, Nuke's default on iOS); a fixed size that suits a large phone can strain a small one, so set it only when you have measured.

### Positioning the image, and `scale-down`

`contentPosition` places an image that does not fill its view exactly (expo-image's prop, CSS `object-position`): where a `cover` crop is taken from, or where `contain`, `center` and `scale-down` put the image in the free space. It takes keywords or percentages from an edge:

```tsx
<TurboImage source={{ uri: portraitUrl }} resizeMode="cover" contentPosition="top" />
<TurboImage source={{ uri: logoUrl }} resizeMode="contain" contentPosition={{ left: '0%', bottom: '10%' }} />
```

Point offsets (`{ top: 10 }`) are not supported yet. `resizeMode="scale-down"` draws the image at its own size when it fits and as `contain` when it does not.

### An image as the placeholder

`placeholder` also takes an image, as `{ uri }` or `require('./thumb.jpg')`, typically a small thumbnail already in the cache from a list:

```tsx
<TurboImage source={{ uri: fullUrl }} placeholder={{ uri: thumbnailUrl }} />
```

It loads with the source's headers when it is on the same origin as the source (scheme, host and port), and without them otherwise, so credentials never reach another host. It loads unprocessed and without events of its own, and it is never shown over the loaded image. As with a blurhash, it is removed if the image fails, unless `showPlaceholderOnFailure` is set.

## 4. Behaviour that changed

Nothing here needs a code change to compile, but each can change what your app does.

### Sizes and memory

- **Images are decoded no larger than their view.** A 12 MP photo in a thumbnail costs the thumbnail's memory. `onSuccess` therefore reports the decoded size, not the source's.
- A view whose layout grows after its image loaded (a rotation, a card that expands) gets a sharper copy once it has grown by half, with no events and no flash. A zoom by `transform` does not change the layout, so a zoomable image still shows the smaller decode scaled up: set `allowDownscaling={false}` for it.
- Downscaling to the view is not applied with `resizeMode="center"` or with `blur` without `resize`.
- A `blur` of 4 or more without `resize` gives a bitmap 2, 4 or 8 times smaller on each side than the source, which the view scales up; `onSuccess` reports that size. Not under `resizeMode="center"` or `"scale-down"`, which draw the bitmap at its own size, nor with `allowDownscaling={false}`.
- **iOS: `resizeMode="center"` draws a photo at the same size as Android.** It used to draw its pixels as points, so a 600 px image was 600 points wide on iOS and 600 px (228 dp on a 2.6x screen) on Android. Both now use the image's pixels over the screen scale. SVGs are unchanged: their canvas is already in points.

### Events

- `onSuccess` gains `cacheType` and `animated`. `cacheType` is `'memory'`, `'disk'` or `'none'`: which of TurboImage's caches served the image. `'none'` means it was downloaded, or read from a local file or a bundled asset. A `urlCache` image reports `'none'` when it comes from the HTTP cache too, since iOS can't tell that from a download. `animated` is true when the image plays (GIF, APNG, animated WebP); a processed one is a still.
- `onFailure` gains `code`: `'invalidRequest' | 'notCached' | 'network' | 'http' | 'decode' | 'unknown'`, the same on both platforms. `http` is an error status from the server (a 404, say); `network` is a transport failure or a gateway timeout (504). Branch on `code`; the `error` text is diagnostic and differs between platforms.
- An image with no source, or an empty `uri`, fails with `invalidRequest` as soon as it is mounted. If you render `<TurboImage>` before the URL is known, render it conditionally or expect that event.
- `onCompletion` can report `state: 'cancelled'` when a load is superseded by a newer one. A cancelled load reports neither success nor failure. Every `onStart` is answered by exactly one `onCompletion`.
- `onProgress` is throttled to one event per whole percent, so about 100 per load. A response without `Content-Length` has no percent, so it reports once per 64 KB instead.

### Placeholders, fade and the indicator

- `fadeDuration` defaults to 300 ms on Android too (1.x Android: 100 ms). Set `fadeDuration={100}` to keep the old timing.
- The fade now also runs from a placeholder to the image. 1.x forced it to 0 there; set `fadeDuration={0}` to keep that. Memory-cache hits never fade.
- Passing more than one placeholder kind throws in development only. In release builds native picks one; 1.x threw in every build.
- `showPlaceholderOnFailure` without a `placeholder` does nothing. 1.x threw.
- `placeholder.memoryCacheKey` accepts either the URI or the explicit `cacheKey` the other image was loaded with.
- `indicator` appears only for loads that take longer than 150 ms, so cache hits never flash it, and it is never shown together with a `placeholder`.

### Borders and padding

- Border styles on `<TurboImage>` (`borderWidth`, `borderColor`, `borderStyle`, `borderRadius`, also per edge and per corner) now draw on Android. 1.x ignored them there.
- A `borderRadius` in the style clips the image and its placeholder on both platforms. On iOS 1.x needed `overflow: 'hidden'` for that; it is now the default, and `overflow: 'visible'` in your style turns it off.
- On Android the image is laid out inside the border and the `padding` style, as on iOS. 1.x Android ignored `padding`.

### `rounded`, `indicator` and `ref`

1.x always wrapped the image in a container view. 2.0 adds one only for `indicator`, whose spinner is a second view over the image. `rounded` is a style on the image view, which clips itself.

- `ref` is the outermost view either way (the one that has `style`), so measuring works as before.
- `testID`, accessibility props and `onLayout` go to the image view, as in 1.x. With a container that is the inner view.
- Switching `indicator` on or off for a mounted image adds or removes the container, which remounts the image view and restarts its load. If you toggle it at runtime, keep it set instead. Toggling `rounded` does not remount.

### Caching and the network

- With no `cachePolicy`, views, `prefetch` and `getSize` use `default` (1.x's `dataCache`), not `urlCache`; see [above](#cachepolicydatacache--default).
- `Cache-Control` headers are ignored except under `cachePolicy="urlCache"`.
- An unknown `cachePolicy` or `resizeMode` string is ignored, with a warning in development, and the default applies.
- `TurboImage.prefetch` resolves `false` when any source fails. 1.x always resolved `true`.
- `TurboImage.prefetch` only downloads, into the disk cache; see [Prefetching](#prefetching-to-the-disk-only).
- `TurboImage.dispose` now removes the image from memory and disk. It did nothing in 1.x.
- On Android, `dispose` and `clearDiskCache` reject with code `disk` if the disk cache cannot be written to.
- Scheme and host are lower-cased and the `#fragment` is dropped when a URL becomes a cache key, so `HTTPS://CDN.example.com/a.png#x` and `https://cdn.example.com/a.png` share one entry. An explicit `cacheKey` is used as written.
- `source.headers` are sent with the request but are not part of the cache key. A header whose value holds anything but tab and printable ASCII (CR, LF, NUL, or non-ASCII text such as `café`), or whose name is not an HTTP token, fails the load with `invalidRequest` on both platforms. Percent-encode or Base64 non-ASCII values.
- Local sources (`file://`, `content://`, `android.resource://`, `require()`) are never copied into the disk cache, and `cacheOnly` does not block them.
- A `data:` URI is not a source: it fails with `invalidRequest` on both platforms, as any scheme other than `http`, `https` and the local ones does. Write the bytes to a file and pass its `file://` URL.
- On Android, requests send a descriptive `User-Agent` (`<App>/<version> TurboImage/<version> (Android <release>)`) instead of OkHttp's default, which some CDNs refuse.
- A load that failed with `network` is retried when the app returns to the foreground and, while it is in the foreground, when the network comes back. A local source and an `http` error are not retried.
- On Android, the library declares `INTERNET` and `ACCESS_NETWORK_STATE` (1.x declared none); the second lets a view retry when the network returns, as expo-image's Glide does. Both are normal permissions, granted at install with no prompt. An app that removes `ACCESS_NETWORK_STATE` with `tools:node="remove"` still works and retries on the return to the foreground only.
- Cookies are unchanged from 1.x: iOS sends the shared `HTTPCookieStorage`'s cookies (those `fetch` set) with image requests, Android sends none. To authorise an image on both platforms, use a signed URL or put the session in `source.headers` (a `Cookie` or `Authorization` header). A cached image outlives the session, so clear the caches on logout either way.

### Processors

- `resize`, `blur`, `monochrome` and `tint` are now one cross-platform implementation, so results differ slightly from 1.x on both platforms.
- `blur` is a Gaussian σ in pixels of the (resized) image. On Android it now applies at the original size, not the view's, so the same value looks weaker on a large photo. Pair it with `resize` for a blur that looks the same whatever the source's size.
- A `blur` without `resize` is computed on a smaller copy of the image, since a blur leaves no finer detail to keep: it costs a fraction of the time and memory, and looks the same.
- You no longer need `resize` only to avoid decoding a large image into a small view: every view now decodes at its own size. On its own it adds a separate cache entry for the same picture. Keep it with `blur` for a strength that does not depend on the source's size, to share one bitmap between views of different sizes, or to bound the bitmap that is kept under `allowDownscaling={false}` (the decode itself is still at the original's size).
- A `monochrome` colour's alpha is now the effect's intensity.
- A response that is not an image (an HTML error page sent with `200`) fails with `code: 'decode'` on both platforms.
- Processors on an animated image produce a static image on iOS too. 1.x iOS ignored the processors and animated the raw data.

### Formats

- `format` is ignored: GIF, APNG, animated WebP and SVG are detected from the bytes. You can delete the prop.
- `isProgressiveImageRenderingEnabled` is ignored. It had no effect in 1.x either.
- On iOS an animation shows its first frame while Reduce Motion is on or Auto-Play Animated Images is off (Settings › Accessibility › Motion). Animations loop for as long as they are shown, on both platforms.
- On iOS, images are no longer inverted by Smart Invert.

### Jest

`<TurboImage>` renders in tests with React Native's Jest preset alone, without a mock or a `transformIgnorePatterns` exception, as in 1.x: Jest loads the package's compiled CommonJS (`main`), while Metro builds from its TypeScript source (the `react-native` field). The statics (`prefetch`, `getSize` and the rest) need the native module, so mock `react-native-turbo-image` in tests that call them.

## 5. SVG on iOS and App Review

2.0 renders SVG on iOS the way 1.x did: through Apple's CoreSVG framework, which is private. The functions are looked up at run time (`dlsym`), so if a future iOS removes them, an SVG fails to load (`onFailure` with `code: 'decode'`) instead of crashing the app.

This is the same technique [SDWebImageSVGCoder](https://github.com/SDWebImage/SDWebImageSVGCoder) uses, and its maintainers report having shipped App Store apps with it. It is still private-API use, and Apple could flag it in review. If that risk is not acceptable for your app, do not load SVG through TurboImage on iOS: convert the assets to PDF or PNG, or render them with a library such as react-native-svg.

Android uses `coil-svg` and has no such concern.

## 6. Checklist

- [ ] App is on the New Architecture, React Native 0.88+, Kotlin 2.3+, iOS 16.0+ (deployment target raised in the `Podfile` and in Xcode)
- [ ] `Podfile` and scripts no longer name the `react-native-turbo-image` pod
- [ ] `cachePolicy="dataCache"` replaced with `"default"`
- [ ] Images that relied on `Cache-Control` with no `cachePolicy` (1.x's `urlCache` default), and their `prefetch` calls, set `cachePolicy="urlCache"`
- [ ] Images in recycled lists have a `recyclingKey`
- [ ] Code that reads `source.uri` handles a numeric source
- [ ] `onFailure` handlers branch on `code`
- [ ] Zoomable or growing images set `allowDownscaling={false}`
- [ ] `format` and `isProgressiveImageRenderingEnabled` removed
- [ ] No development warnings about deprecated props (`rounded`, `indicator`, `placeholder.memoryCacheKey`)
- [ ] You have decided whether SVG through CoreSVG is acceptable on iOS
