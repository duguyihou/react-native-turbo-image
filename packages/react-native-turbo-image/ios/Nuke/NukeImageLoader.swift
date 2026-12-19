// Nuke adapter (iOS). All Nuke code lives here, behind `TIImageLoading`
// (RFC rule 1). Only the ObjC entry point the registry finds by name is public.

import Foundation
import ImageIO
import TINuke
import TINukeUI
import UIKit

// SwiftPM: the seam is a separate target. CocoaPods: same module.
#if canImport(TurboImageLoaderAPI)
  import TurboImageLoaderAPI
#endif

/// Cancellable handle that hides Nuke types.
private final class NukeLoadTask: NSObject, TIImageLoadTask, @unchecked Sendable {
  // Set once before being returned, then read-only: hence `@unchecked Sendable`.
  private let task: Task<Void, Never>
  private let progressTask: Task<Void, Never>?
  private let imageTask: ImageTask

  init(imageTask: ImageTask, task: Task<Void, Never>, progressTask: Task<Void, Never>?) {
    self.imageTask = imageTask
    self.task = task
    self.progressTask = progressTask
  }

  func cancel() {
    // Idempotent; cancelled Tasks drop their results.
    imageTask.cancel()
    task.cancel()
    progressTask?.cancel()
  }
}

/// The handle of a load that completed inside `loadImage`: nothing to cancel.
private final class FinishedTask: NSObject, TIImageLoadTask, @unchecked Sendable {
  func cancel() {}
}

/// Handle for `imageSize` and disk-only prefetch; cancel drops the result.
private final class AsyncTask: NSObject, TIImageLoadTask, @unchecked Sendable {
  private let task: Task<Void, Never>
  init(task: Task<Void, Never>) { self.task = task }
  func cancel() { task.cancel() }
}

@objc(TurboImageNukeLoader)
public final class NukeImageLoader: NSObject, TIImageLoading, @unchecked Sendable {
  // `ImagePipeline` is Sendable.
  /// Every policy but `urlCache`: disk tier is `DataCache` by `cacheKey`.
  /// Internal for tests.
  let pipeline: ImagePipeline
  /// `urlCache` requests (`TIImageRequest.httpCache`): a pipeline whose disk
  /// tier is an HTTP cache. Replaced whole by `clearDiskCache`.
  private struct HTTPTier {
    let cache: URLCache
    let pipeline: ImagePipeline
  }
  // Locked, though the seam calls in on the main thread only: the class is
  // `@unchecked Sendable`, so nothing else would catch an off-main read.
  private let httpTierLock = NSLock()
  private var httpTier: HTTPTier
  /// Numbers the HTTP cache's folders under `httpCacheRoot`; the highest is
  /// the one in use.
  private var httpGeneration: Int
  private let httpCacheRoot: URL?
  private let makeHTTPPipeline: (URLCache) -> ImagePipeline

  /// The HTTP cache in use. Internal for tests.
  var urlCache: URLCache { httpTierLock.withLock { httpTier.cache } }

  /// A non-original memory entry of a cache key (per processor and size).
  private struct Variant: Hashable {
    /// Nuke's processor identifier; empty if unprocessed.
    let processorID: String
    let thumbnail: ImageRequest.ThumbnailOptions?
  }

  // Variants per cache key, since Nuke's memory cache can't be enumerated.
  // Used by `removeCachedImage` and the `memoryCacheKey` placeholder. Locked:
  // read from any thread. Bounded by sweeping out entries Nuke evicted.
  private let variantsLock = NSLock()
  private var variants: [String: Set<Variant>] = [:]
  /// Total variants across keys. Read by tests.
  private(set) var variantCount = 0
  /// Sweep past this; reset to twice the survivors (amortized O(1) per load).
  private var sweepThreshold: Int
  private let minimumSweepThreshold: Int

  /// Must equal `DISK_CACHE_BYTES` on Android (CoilLoaderSetup.kt).
  static let diskCacheBytes = 150 * 1024 * 1024

  /// The app's HTTP cache folder.
  static let defaultHTTPCacheRoot = FileManager.default.urls(
    for: .cachesDirectory, in: .userDomainMask
  ).first?.appendingPathComponent("com.turboimage.URLCache", isDirectory: true)

  @objc public override convenience init() {
    self.init(minimumSweepThreshold: 512)
  }

  /// Only tests change these. They lower `minimumSweepThreshold`. They give a
  /// loader its own `httpCacheRoot`, because every loader deletes the older
  /// folders under its root and test suites run in parallel.
  init(minimumSweepThreshold: Int, httpCacheRoot: URL? = defaultHTTPCacheRoot) {
    self.minimumSweepThreshold = minimumSweepThreshold
    sweepThreshold = minimumSweepThreshold
    // Own pipelines and caches, not Nuke's shared ones, so the host app's Nuke
    // use can't interfere (RFC rule 3, mirrors Coil): disk stores original
    // bytes, no HTTP caching, requests coalesced. Both pipelines share one
    // memory cache.
    let maxMemoryCost = TIImageLoaderRegistry.cacheMaxMemoryCost
    let diskBytes =
      TIImageLoaderRegistry.cacheMaxDiskSize > 0
      ? TIImageLoaderRegistry.cacheMaxDiskSize : Self.diskCacheBytes
    let imageCache =
      maxMemoryCost > 0 ? ImageCache(costLimit: maxMemoryCost) : ImageCache()
    // Nuke's default (0.1) silently refuses an entry costing a tenth of the
    // limit or more: under a 64 MB `maxMemoryCost` a full-screen 3x image
    // (14 MB) was decoded again on every mount. Coil keeps an entry up to the
    // whole limit, so this does too (RFC rule 3).
    imageCache.entryCostLimit = 1
    // Shared too: a key names one image whatever the policy.
    let animations = AnimationSources()
    pipeline = Self.makePipeline(
      .withDataCache(name: "com.turboimage.DataCache", sizeLimit: diskBytes),
      imageCache: imageCache, animations: animations)

    // `urlCache` policy: a separate pipeline whose disk tier is a private
    // HTTP cache that honours `Cache-Control` (`DataCache` ignores freshness).
    makeHTTPPipeline = { urlCache in
      let sessionConfiguration = URLSessionConfiguration.default
      sessionConfiguration.urlCache = urlCache
      return Self.makePipeline(
        ImagePipeline.Configuration(dataLoader: DataLoader(configuration: sessionConfiguration)),
        imageCache: imageCache, animations: animations)
    }
    // Continue the generation the last launch used. Folders it left behind
    // (and 2.0 betas' cache, kept in the root itself) are deleted.
    self.httpCacheRoot = httpCacheRoot
    httpGeneration = Self.latestHTTPGeneration(in: httpCacheRoot)
    let cache = Self.makeURLCache(generation: httpGeneration, in: httpCacheRoot)
    httpTier = HTTPTier(cache: cache, pipeline: makeHTTPPipeline(cache))
    super.init()
    Self.removeHTTPCaches(in: httpCacheRoot, olderThan: httpGeneration)
  }

  /// No memory capacity (`imageCache` has it). Responses over 5% of capacity
  /// are not stored.
  private static func makeURLCache(generation: Int, in root: URL?) -> URLCache {
    URLCache(
      memoryCapacity: 0,
      // Not sized by `configureCache`.
      // TODO: an option of its own if apps need to size it.
      diskCapacity: diskCacheBytes,
      directory: root?.appendingPathComponent(String(generation), isDirectory: true))
  }

  private static func latestHTTPGeneration(in root: URL?) -> Int {
    guard let root, let names = try? FileManager.default.contentsOfDirectory(atPath: root.path)
    else { return 1 }
    return names.compactMap { Int($0) }.max() ?? 1
  }

  /// Off the main thread. Only older folders: a clear right after this one
  /// may already have made a newer one.
  private static func removeHTTPCaches(in root: URL?, olderThan generation: Int) {
    guard let root else { return }
    DispatchQueue.global(qos: .utility).async {
      let fileManager = FileManager.default
      for name in (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
      where Int(name).map({ $0 < generation }) ?? true {
        try? fileManager.removeItem(at: root.appendingPathComponent(name))
      }
    }
  }

  /// Shared setup; the pipelines differ only in disk tier.
  private static func makePipeline(
    _ base: ImagePipeline.Configuration, imageCache: ImageCache, animations: AnimationSources
  ) -> ImagePipeline {
    var configuration = base
    configuration.imageCache = imageCache
    configuration.isTaskCoalescingEnabled = true
    // Content-sniffed decoders (NukeDecoders.swift).
    configuration.makeImageDecoder = { TurboImageDecoders.make($0, animations: animations) }
    // `ContentDecoder` attaches animations itself (see `AnimationSources`).
    configuration.isAnimatedImageParsingEnabled = false
    // Skips decompression for SVG images (NukeDecoders.swift).
    return ImagePipeline(configuration: configuration, delegate: TurboImagePipelineDelegate())
  }

  private func pipeline(for request: TIImageRequest) -> ImagePipeline {
    request.httpCache ? httpTierLock.withLock { httpTier.pipeline } : pipeline
  }

  public func loadImage(
    with request: TIImageRequest,
    progress: TIImageLoadProgress?,
    completion: @escaping TIImageLoadCompletion
  ) -> any TIImageLoadTask {
    let nukeRequest = Self.makeNukeRequest(from: request)
    // Read back from the Nuke request so the index matches Nuke's key.
    let processorID = nukeRequest.processors.first?.identifier ?? ""
    let variant =
      !processorID.isEmpty || nukeRequest.thumbnail != nil
      ? Variant(processorID: processorID, thumbnail: nukeRequest.thumbnail) : nil
    let cacheKey = request.cacheKey
    if let variant {
      // Before the load, so a concurrent `dispose` still finds it.
      remember(variant, of: cacheKey)
    }
    let pipeline = pipeline(for: request)

    // Complete memory hits synchronously, or a recycled cell flashes blank
    // for a frame. Previews don't count.
    if request.memoryCacheRead,
      let cached = pipeline.cache.cachedImage(for: nukeRequest, caches: .memory),
      !cached.isPreview
    {
      let animation = cached.animation.map {
        PlayableAnimation(source: $0, fitsView: nukeRequest.thumbnail != nil)
      }
      completion(cached.image, animation, true, .memory, nil)
      return FinishedTask()
    }

    let imageTask = pipeline.imageTask(with: nukeRequest)

    // Cancelled before completion on the same actor, so no progress lands after it.
    let progressTask: Task<Void, Never>? = progress.map { callback in
      let progressBox = UncheckedSendable(callback)
      return Task { @MainActor in
        for await update in imageTask.progress {
          if Task.isCancelled { break }
          progressBox.value(update.completed, update.total)
        }
      }
    }

    // Boxed: the ObjC block isn't provably Sendable; it only runs on main.
    let completionBox = UncheckedSendable(completion)
    let httpCache = request.httpCache
    let task = Task { @MainActor in
      do {
        let response = try await imageTask.response
        progressTask?.cancel()
        // Re-remember: a sweep during the load may have dropped it.
        // After cancel, drop the result (seam contract).
        if let variant { self.remember(variant, of: cacheKey) }
        guard !Task.isCancelled else { return }
        let animation = response.container.animation.map {
          PlayableAnimation(source: $0, fitsView: nukeRequest.thumbnail != nil)
        }
        // Not `response.cacheType == .memory`: Nuke reports that for a
        // variant it just processed from the plain image in memory, which
        // must still fade in. A hit on this exact entry completed above,
        // synchronously, so nothing that gets here was one. Coil keeps each
        // variant in its own entry and builds a missing one from the disk
        // (`CacheTest.eachProcessingIsItsOwnMemoryEntryOverOneOriginal`),
        // so it fades the same variant in too.
        completionBox.value(
          response.image, animation, false, Self.cacheType(of: response, httpCache: httpCache), nil)
      } catch {
        progressTask?.cancel()
        guard !Task.isCancelled else { return }
        completionBox.value(nil, nil, false, .uncached, Self.classify(error))
      }
    }
    return NukeLoadTask(imageTask: imageTask, task: task, progressTask: progressTask)
  }

  // MARK: - Display

  /// NukeUI's `AnimatedImageView`: shares frames across views and respects
  /// visibility and Reduce Motion.
  @MainActor
  public func makeImageView() -> UIImageView {
    let imageView = AnimatedImageView()
    // Loop forever like Android, whatever the file says.
    imageView.playerOptions.loopCount = .infinite
    // NukeUI opts every image out of Smart Invert, which the app could not
    // undo. `accessibilityIgnoresInvertColors` on the TurboImage view decides
    // instead (true unless the app says otherwise); it covers this subview.
    imageView.accessibilityIgnoresInvertColors = false
    return imageView
  }

  @MainActor
  public func display(_ image: UIImage, animation: Any?, in imageView: UIImageView) {
    // The still first (also stops any playing animation).
    imageView.image = image
    guard let animation = animation as? PlayableAnimation,
      let imageView = imageView as? AnimatedImageView
    else { return }
    // Downsample frames only if the still was.
    imageView.isAutomaticDownsamplingEnabled = animation.fitsView
    imageView.animation = animation.source
  }

  @MainActor
  @objc(setPlaybackEnabled:inImageView:)
  public func setPlaybackEnabled(_ enabled: Bool, in imageView: UIImageView) {
    // NukeUI keeps it for later animations, and still follows the user's
    // Reduce Motion and Auto-Play settings when it is on.
    (imageView as? AnimatedImageView)?.isPlaybackEnabled = enabled
  }

  // MARK: - Cache management (TurboImageModule)

  @objc(cachedFilePathForRequest:completion:)
  public func cachedFilePath(
    for request: TIImageRequest, completion: @escaping (String?) -> Void
  ) {
    // The key `removeCachedImage` removes, so the two agree.
    let key = pipeline.cache.makeDataCacheKey(for: Self.keyOnlyRequest(request.cacheKey))
    let dataCache = pipeline.configuration.dataCache as? DataCache
    let completionBox = UncheckedSendable(completion)
    Task {
      var path: String?
      if let dataCache {
        // `DataCache` stages writes in memory and drains them later, so the
        // file of an image that just loaded may not exist yet.
        await dataCache.flush()
        if let url = dataCache.url(for: key), FileManager.default.fileExists(atPath: url.path) {
          path = url.path
        }
      }
      await MainActor.run { completionBox.value(path) }
    }
  }

  @objc(imageSizeForRequest:completion:)
  public func imageSize(
    for request: TIImageRequest,
    completion: @escaping (CGSize, (any Error)?) -> Void
  ) -> any TIImageLoadTask {
    let nukeRequest = Self.makeNukeRequest(from: request)
    let pipeline = pipeline(for: request)
    let completionBox = UncheckedSendable(completion)
    let task = Task { @MainActor in
      do {
        // Bytes through the same caches as a load.
        let (data, _) = try await pipeline.data(for: nukeRequest)
        let size: CGSize
        if let header = Self.headerPixelSize(of: data) {
          size = header
        } else {
          // SVG: decode; a vector reports its canvas at screen scale, as on Android.
          let image = try await pipeline.image(for: nukeRequest)
          let scale = image.cgImage == nil ? UITraitCollection.current.displayScale : image.scale
          size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        }
        guard !Task.isCancelled else { return }
        completionBox.value(size, nil)
      } catch {
        guard !Task.isCancelled else { return }
        completionBox.value(.zero, Self.classify(error))
      }
    }
    return AsyncTask(task: task)
  }

  /// `onSuccess`'s `cacheType`. Nuke's `nil` is a download or a local file.
  /// `urlCache` goes through `URLCache`, whose hits Nuke can't tell from a
  /// download, so its memory hits are the only ones it reports; Android
  /// reports its HTTP-cache hits as uncached too.
  static func cacheType(of response: ImageResponse, httpCache: Bool) -> TIImageCacheType {
    switch response.cacheType {
    case .memory: return .memory
    case .disk: return httpCache ? .uncached : .disk
    case nil: return .uncached
    }
  }

  /// First frame's oriented pixel size from the header, or nil.
  static func headerPixelSize(of data: Data) -> CGSize? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0
    else { return nil }
    // Orientations 5-8 swap the axes.
    let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
    return orientation >= 5
      ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
  }

  public func prefetchRequest(
    _ request: TIImageRequest,
    completion: @escaping (Bool) -> Void
  ) -> any TIImageLoadTask {
    var nukeRequest = Self.makeNukeRequest(from: request)
    // Prefetches yield to on-screen loads.
    nukeRequest.priority = .low
    let completionBox = UncheckedSendable(completion)
    // Disk-only prefetch: fetch bytes, decode nothing.
    guard request.memoryCacheWrite else {
      let pipeline = pipeline(for: request)
      // The keyed tier, under the key `getCachePath` and `dispose` use; not
      // for `urlCache` (its HTTP cache) or a policy that writes no disk.
      let dataCache =
        request.httpCache || !request.diskCacheWrite ? nil : pipeline.configuration.dataCache
      let key = pipeline.cache.makeDataCacheKey(for: Self.keyOnlyRequest(request.cacheKey))
      let task = Task { @MainActor in
        let data = try? await pipeline.data(for: nukeRequest).0
        // With a pipeline delegate set (ours skips decompressing SVGs), Nuke
        // stores the bytes from a task of its own. From iOS 26 that task runs
        // inline and stores them before `data(for:)` returns; before iOS 26
        // it runs after (Nuke's `willCache(data:image:for:then:)`). Stage
        // them now, so a prefetch that reports success is in the disk cache
        // for `getCachePath` on every version. The same bytes staged twice
        // are written once.
        if let data, let dataCache, !dataCache.containsData(for: key) {
          dataCache.storeData(data, for: key)
        }
        guard !Task.isCancelled else { return }
        completionBox.value(data != nil)
      }
      return AsyncTask(task: task)
    }
    let imageTask = pipeline(for: request).imageTask(with: nukeRequest)
    let task = Task { @MainActor in
      let succeeded = (try? await imageTask.response) != nil
      guard !Task.isCancelled else { return }
      completionBox.value(succeeded)
    }
    return NukeLoadTask(imageTask: imageTask, task: task, progressTask: nil)
  }

  private func remember(_ variant: Variant, of cacheKey: String) {
    variantsLock.withLock { rememberLocked(variant, of: cacheKey) }
  }

  private func rememberLocked(_ variant: Variant, of cacheKey: String) {
    if variants[cacheKey, default: []].insert(variant).inserted {
      variantCount += 1
    }
    guard variantCount > sweepThreshold else { return }
    let cache = pipeline.cache
    for (key, seen) in variants {
      let live = seen.filter {
        cache.containsCachedImage(for: Self.request(for: $0, of: key), caches: .memory)
      }
      variants[key] = live.isEmpty ? nil : live
    }
    variantCount = variants.values.reduce(0) { $0 + $1.count }
    sweepThreshold = max(minimumSweepThreshold, 2 * variantCount)
  }

  public func removeCachedImage(for request: TIImageRequest) {
    let cacheKey = request.cacheKey
    let original = Self.keyOnlyRequest(cacheKey)
    // The original's image entries, then its bytes on disk.
    pipeline.cache.removeCachedImage(for: original, caches: .all)
    pipeline.cache.removeCachedData(for: original)
    // Variants are memory-only; the memory cache is shared by both pipelines.
    let seen =
      variantsLock.withLock {
        let removed = variants.removeValue(forKey: cacheKey) ?? []
        variantCount -= removed.count
        return removed
      }
    for variant in seen {
      pipeline.cache.removeCachedImage(
        for: Self.request(for: variant, of: cacheKey), caches: .memory)
    }
    // Keyed by URL alone; headers never key caches.
    urlCache.removeCachedResponse(for: URLRequest(url: request.url))
  }

  public func clearMemoryCache() {
    pipeline.cache.removeAll(caches: .memory)
    variantsLock.withLock {
      variants.removeAll()
      variantCount = 0
    }
  }

  public func clearDiskCache() {
    pipeline.cache.removeAll(caches: .disk)
    // A new, empty HTTP cache rather than `removeAllCachedResponses`, which
    // lands after it returns (up to 26 ms on the simulator); a `URLSession`
    // hit before then writes the entry back for good, so a load right after
    // the clear could keep the image it cleared. Loads already running
    // finish on the old cache, whose folder is deleted under them.
    // The old pipeline's `URLSession` is invalidated when its `DataLoader` is
    // freed (Nuke's `DataLoader.deinit`); a slow load cleared mid-body still
    // finished with its image. Foundation then keeps a session that ran a
    // request, and so its cache's three database files, open for about 10 s;
    // a bare `URLSession` does the same (iOS 27.2 simulator, 2026-12-20).
    // Nothing accumulates.
    let generation = httpTierLock.withLock {
      httpGeneration += 1
      // Made now, not at the new cache's first write: until the old folders
      // are deleted, the newest folder is how the next launch knows of the
      // clear. An app killed right after it would otherwise reopen the old
      // cache. One empty folder; the deletes stay off the main thread.
      let folder = httpCacheRoot?.appendingPathComponent(String(httpGeneration))
      if let folder {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      }
      let cache = Self.makeURLCache(generation: httpGeneration, in: httpCacheRoot)
      httpTier = HTTPTier(cache: cache, pipeline: makeHTTPPipeline(cache))
      return httpGeneration
    }
    Self.removeHTTPCaches(in: httpCacheRoot, olderThan: generation)
  }

  public func memoryCachedImage(forKey cacheKey: String) -> UIImage? {
    let cache = pipeline.cache
    if let image = cache.cachedImage(for: Self.keyOnlyRequest(cacheKey), caches: .memory)?.image {
      return image
    }
    // Any unprocessed size will do for a placeholder; processed ones won't.
    let unprocessed = variantsLock.withLock {
      variants[cacheKey]?.filter { $0.processorID.isEmpty } ?? []
    }
    for variant in unprocessed {
      let request = Self.request(for: variant, of: cacheKey)
      if let image = cache.cachedImage(for: request, caches: .memory)?.image {
        return image
      }
    }
    return nil
  }

  /// Addresses `variant`'s memory entry; Nuke matches processors by id only.
  private static func request(for variant: Variant, of cacheKey: String) -> ImageRequest {
    var request = keyOnlyRequest(cacheKey)
    request.thumbnail = variant.thumbnail
    if !variant.processorID.isEmpty {
      request.processors = [ImageProcessors.Anonymous(id: variant.processorID) { $0 }]
    }
    return request
  }

  /// Parsed once; sweeps build many requests.
  private static let keyOnlyURL = URL(string: "turboimage://cache-key")

  /// Nuke keys caches by `imageID`, so this addresses a load's entries. The
  /// URL is never fetched. Internal, not private, so the adapter tests can
  /// fill the disk tier under a load's key.
  static func keyOnlyRequest(_ cacheKey: String) -> ImageRequest {
    var request = ImageRequest(url: keyOnlyURL)
    request.imageID = cacheKey
    return request
  }

  /// Nuke errors to `LoadErrorCode`. Keep in step with Android's `classify`.
  /// Internal, not private, so the adapter tests can map Nuke's errors.
  static func classify(_ error: any Error) -> NSError {
    // Narrowed here: do/catch doesn't infer typed throws yet.
    guard let error = error as? ImagePipeline.Error else {
      return NSError(
        domain: TIImageLoadErrorDomain,
        code: TIImageLoadError.Code.unknown.rawValue,
        userInfo: [NSLocalizedDescriptionKey: String(describing: error)]
      )
    }
    let code: TIImageLoadError.Code
    switch error {
    case .dataMissingInCache:
      code = .notCached
    case .dataLoadingFailed(let underlying):
      // An error status is the server's answer and would come again; a
      // gateway timeout (504) may pass, as a dropped connection may.
      if case .statusCodeUnacceptable(let status) = underlying as? DataLoader.Error, status != 504 {
        code = .http
      } else {
        code = .network
      }
    case .dataIsEmpty, .dataDownloadExceededMaximumSize:
      code = .network
    case .decoderNotRegistered, .decodingFailed, .processingFailed:
      code = .decode
    case .imageRequestMissing, .pipelineInvalidated, .cancelled:
      code = .unknown
    @unknown default:
      code = .unknown
    }
    return NSError(
      domain: TIImageLoadErrorDomain,
      code: code.rawValue,
      // Nuke's `description` is readable; the bridged NSError text isn't.
      userInfo: [NSLocalizedDescriptionKey: error.description]
    )
  }

  /// Maps a resolved request to Nuke; the core made every policy decision.
  private static func makeNukeRequest(from request: TIImageRequest) -> ImageRequest {
    var options: ImageRequest.Options = []
    if !request.memoryCacheRead { options.insert(.disableMemoryCacheReads) }
    if !request.memoryCacheWrite { options.insert(.disableMemoryCacheWrites) }
    if !request.diskCacheRead { options.insert(.disableDiskCacheReads) }
    if !request.diskCacheWrite { options.insert(.disableDiskCacheWrites) }
    if !request.allowNetwork { options.insert(.returnCacheDataDontLoad) }

    // Headers never key caches; `imageID` does.
    var urlRequest = URLRequest(url: request.url)
    for pair in request.headers where pair.count == 2 {
      urlRequest.addValue(pair[1], forHTTPHeaderField: pair[0])
    }
    // On the HTTP tier's pipeline the default policy honours
    // `Cache-Control`. URLSession can't skip storing per request; the core
    // never asks for that.
    if request.httpCache && !request.diskCacheRead {
      urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
    }
    var nukeRequest: ImageRequest
    if let bundledImage = request.bundledImage {
      // Compiled into the app, not at `url` (TIImageRequest.h): nothing to
      // download or decode, so no thumbnail. The id keys memory as `imageID`
      // would; a local source has no disk tier.
      let provider = UncheckedSendable(bundledImage)
      nukeRequest = ImageRequest(
        id: request.cacheKey,
        image: {
          guard let image = provider.value() else { throw BundledImageMissing() }
          return ImageContainer(image: image)
        }, options: options)
    } else {
      nukeRequest = ImageRequest(urlRequest: urlRequest, options: options)
      // `imageID` keys both Nuke's memory and data caches.
      nukeRequest.imageID = request.cacheKey
      nukeRequest.thumbnail = thumbnail(for: request)
    }
    // One opaque step. Its id keys memory; disk keeps the original (like
    // Coil). A nil result fails as `decode`.
    if let processor = request.processor, !request.processorKey.isEmpty {
      let processorBox = UncheckedSendable(processor)
      // Rasterise vectors at the vector target first, or they'd be drawn at 1x.
      nukeRequest.processors = [
        CoreProcessor(
          identifier: processorID(for: request), processor: processorBox,
          vectorTarget: VectorTarget(
            size: request.vectorDecodeSize, fill: request.vectorDecodeFill,
            displayScale: request.displayScale))
      ]
    }
    return nukeRequest
  }

  /// The decode bound as Nuke thumbnail options (ImageIO, no full bitmap).
  /// Keys memory per size; disk keeps the original.
  private static func thumbnail(for request: TIImageRequest) -> ImageRequest.ThumbnailOptions? {
    let size = request.decodeSize
    guard size.width > 0 else { return nil }
    guard size.height > 0 else {
      // Width only: a box too tall to bind.
      return .init(
        size: CGSize(width: size.width, height: unboundedPixels), unit: .pixels,
        contentMode: .aspectFit)
    }
    return .init(
      size: size, unit: .pixels, contentMode: request.decodeFill ? .aspectFill : .aspectFit)
  }

  /// Taller than any image; exact as a `Float`.
  private static let unboundedPixels = CGFloat(1 << 30)

  /// Processor id for the memory key: the core's key plus the vector draw
  /// size when it differs from the decode bound, so different-size views of
  /// a processed SVG don't share an entry. Vector-ness is unknown before
  /// decode, so bitmaps get duplicate entries in that rare case.
  /// TODO: share those (remember vector-ness per key, or own a memory cache).
  private static func processorID(for request: TIImageRequest) -> String {
    let base = "com.turboimage.\(request.processorKey)"
    let vector = request.vectorDecodeSize
    let sameAsDecodeBound =
      vector == request.decodeSize && request.vectorDecodeFill == request.decodeFill
    guard !sameAsDecodeBound else { return base }
    // Zero is the image's own size; with a view-sized decode bound that is
    // `scale-down`, which must not share a `contain` view's drawing.
    guard vector.width > 0 else { return "\(base)@vector=own" }
    // Same rounding as `VectorTarget.draw`.
    let size = "\(Int(vector.width.rounded()))x\(Int(vector.height.rounded()))"
    return "\(base)@vector=\(size)\(request.vectorDecodeFill ? ",fill" : "")"
  }
}

/// The seam's processor for Nuke. Needs the container to detect vectors.
private struct CoreProcessor: ImageProcessing {
  /// `processorID(for:)`; the memory entry is addressed by it alone.
  let identifier: String
  let processor: UncheckedSendable<TIImageProcessor>
  let vectorTarget: VectorTarget

  func process(_ image: PlatformImage) -> PlatformImage? {
    processor.value(image)
  }

  func process(_ container: ImageContainer, context: ImageProcessingContext) throws
    -> ImageContainer
  {
    var image = container.image
    if container.type == SVGDecoder.assetType {
      // No area: leave it to the processor to fail.
      image = vectorTarget.draw(image) ?? image
    }
    guard let processed = process(image) else {
      throw ImageProcessingError.unknown
    }
    var result = container
    result.image = processed
    // Processed animations become stills (ADR 0007).
    result.animation = nil
    result.data = nil
    return result
  }
}

/// The opaque `animation`: a source and how to size its frames.
private final class PlayableAnimation: NSObject, Sendable {
  let source: AnimatedImageSource
  /// Whether the still was decoded for the view.
  let fitsView: Bool

  init(source: AnimatedImageSource, fitsView: Bool) {
    self.source = source
    self.fitsView = fitsView
  }
}

/// A bundled image the app does not have (RN logs the name). Classified
/// like a missing local file, which is `network` on both platforms.
struct BundledImageMissing: Error {}

/// For values made safe by contract rather than by the type system.
private struct UncheckedSendable<Value>: @unchecked Sendable {
  let value: Value
  init(_ value: Value) { self.value = value }
}
