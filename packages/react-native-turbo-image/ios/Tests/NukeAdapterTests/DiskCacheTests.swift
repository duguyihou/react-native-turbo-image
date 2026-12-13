// `clearDiskCache` over both disk tiers: Nuke's `DataCache` (keyed bytes) and
// the `urlCache` policy's `URLCache`.
//
// `URLCache.removeAllCachedResponses` lands after it returns (up to 26 ms on
// the simulator), and a `URLSession` cache hit inside that window writes the
// entry back for good. These tests load right after the clear to catch that.
//
// Loading over HTTP needs a server (the smoke suite), so responses are
// written straight into the caches, under URLs no request can reach: a hit
// returns the image, a miss fails. Not `allowNetwork: false`: Nuke then never
// asks `URLSession`, so the `urlCache` tier would always miss.

import TINuke
import Testing
import TurboImageLoaderAPI
import UIKit

@testable import TurboImageNuke

@MainActor
@Suite(.serialized)
struct DiskCacheTests {
  /// This test's own HTTP cache folder. Loaders in other suites use the
  /// app's folder and delete old folders in it, and these tests count and
  /// move the folders under their root. Not deleted after the test.
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString, isDirectory: true)
  let adapter: Adapter

  init() {
    adapter = Adapter(loader: NukeImageLoader(minimumSweepThreshold: 512, httpCacheRoot: root))
  }

  /// A loader on the same folder, as at the app's next launch.
  func relaunch() -> Adapter {
    Adapter(loader: NukeImageLoader(minimumSweepThreshold: 512, httpCacheRoot: root))
  }

  /// A request under a fresh key, for a host that does not resolve.
  func request(httpCache: Bool) -> TIImageRequest {
    let cacheKey = UUID().uuidString
    return TIImageRequest(
      url: URL(string: "https://example.invalid/\(cacheKey).png")!, cacheKey: cacheKey,
      memoryCacheRead: false, memoryCacheWrite: false,
      diskCacheRead: true, diskCacheWrite: true, allowNetwork: true,
      processorKey: "", processor: nil, headers: [], httpCache: httpCache,
      decode: .zero, decodeFill: false, vectorDecode: .zero, vectorDecodeFill: false,
      displayScale: 1, bundledImage: nil)
  }

  /// Stores `request`'s response in `loader`'s HTTP cache, fresh for an hour.
  func storeResponse(for request: TIImageRequest, in loader: NukeImageLoader) throws {
    let bytes = try Data(contentsOf: try Fixture.png())
    let response = try #require(
      HTTPURLResponse(
        url: request.url, statusCode: 200, httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "image/png", "Cache-Control": "max-age=3600"]))
    loader.urlCache.storeCachedResponse(
      CachedURLResponse(response: response, data: bytes), for: URLRequest(url: request.url))
  }

  /// Stores `request`'s bytes in the keyed disk tier.
  func storeData(for request: TIImageRequest) throws {
    adapter.loader.pipeline.cache.storeCachedData(
      try Data(contentsOf: try Fixture.png()),
      for: NukeImageLoader.keyOnlyRequest(request.cacheKey))
  }

  /// How long to wait for background disk work: `URLCache`'s write, which
  /// nothing signals, and the clear's deletes. A passing test waits only
  /// as long as the work takes. On CI runners the write took from 0.3 s to
  /// 6.8 s, slower when the whole run was slow, and once more than 11 s, in
  /// a run where loading one stored response took 34 s.
  static let diskWorkDeadline = Duration.seconds(60)

  /// Whether a loader opened later, as at the app's next launch, serves
  /// `request` from the HTTP cache. `URLCache` writes to disk after
  /// `storeCachedResponse` returns, and no call waits for the write, so this
  /// asks again until `diskWorkDeadline` instead of sleeping.
  ///
  /// It asks a bare `URLCache` on the folder in use, then a relaunched loader
  /// once. Not a loader per poll: a dropped loader keeps its cache's database
  /// open (about 6 descriptors each), and a minute of polls on a slow runner
  /// can run the process out of descriptors (2000 loaders did on an M4 Pro
  /// simulator), after which no loader can open the cache at all.
  func reachesDisk(_ request: TIImageRequest) async throws -> Bool {
    let deadline = ContinuousClock.now + Self.diskWorkDeadline
    while ContinuousClock.now < deadline {
      if let folder = try FileManager.default.contentsOfDirectory(atPath: root.path)
        .compactMap({ Int($0) }).max()
      {
        let onDisk = URLCache(
          memoryCapacity: 0, diskCapacity: NukeImageLoader.diskCacheBytes,
          directory: root.appendingPathComponent(String(folder), isDirectory: true))
        if onDisk.cachedResponse(for: URLRequest(url: request.url)) != nil {
          return await relaunch().load(request).image != nil
        }
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    return false
  }

  func cachedFilePath(_ request: TIImageRequest) async -> String? {
    await withCheckedContinuation { continuation in
      adapter.loader.cachedFilePath(for: request) { continuation.resume(returning: $0) }
    }
  }

  @Test func aStoredResponseIsServed() async throws {
    let cached = request(httpCache: true)
    try storeResponse(for: cached, in: adapter.loader)

    #expect(await adapter.load(cached).image != nil)
  }

  /// `clearDiskCache` promises that an entry cached before the clear is not
  /// served after it, at once or later. `cachedFilePath` flushes
  /// `DataCache`, so the entry is on disk first, as one cached in an
  /// earlier session would be. A load running during the clear may cache
  /// its result afterwards. The promise allows that, so no test checks it.
  @Test func clearDiskCacheEmptiesTheKeyedTier() async throws {
    let cached = request(httpCache: false)
    try storeData(for: cached)
    #expect(await cachedFilePath(cached) != nil)

    adapter.loader.clearDiskCache()

    #expect(await adapter.load(cached).image == nil)
    #expect(await cachedFilePath(cached) == nil)
    try await Task.sleep(for: .milliseconds(300))
    #expect(await adapter.load(cached).image == nil, "written back")
  }

  /// The race: a load the moment the clear returns, then the same load later.
  /// The entry need not be on disk first: a clear by
  /// `removeAllCachedResponses` failed this test in 20 of 20 rounds either
  /// way.
  @Test(arguments: 0..<5) func aUrlCacheLoadRightAfterTheClearMisses(round: Int) async throws {
    let cached = request(httpCache: true)
    try storeResponse(for: cached, in: adapter.loader)
    try #require(await adapter.load(cached).image != nil)

    adapter.loader.clearDiskCache()

    #expect(await adapter.load(cached).image == nil)
    try await Task.sleep(for: .milliseconds(300))
    #expect(await adapter.load(cached).image == nil, "written back")
  }

  /// A clear deletes the HTTP cache it replaced, or each one would leave up
  /// to 150 MB behind.
  @Test func aClearLeavesOneHttpCacheFolder() async throws {
    let cached = request(httpCache: true)
    try storeResponse(for: cached, in: adapter.loader)
    // Settled first. A write still pending at the clear lands later and
    // makes its folder again after the delete; the next launch deletes it.
    try #require(try await reachesDisk(cached))

    adapter.loader.clearDiskCache()
    adapter.loader.clearDiskCache()
    // `URLCache` makes its folder on its first write.
    try storeResponse(for: request(httpCache: true), in: adapter.loader)

    // The deletes run on a background queue. Poll for them: a fixed 300 ms
    // wait was too short on a CI runner, which left all three folders, and
    // so, once, was 10 s.
    var folders = try FileManager.default.contentsOfDirectory(atPath: root.path)
    let deadline = ContinuousClock.now + Self.diskWorkDeadline
    while folders.count != 1, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
      folders = try FileManager.default.contentsOfDirectory(atPath: root.path)
    }
    #expect(folders.count == 1, "\(folders)")
  }

  /// A clear is on disk when it returns: an app killed at that moment does
  /// not serve the cleared image at its next launch. The kill is simulated:
  /// the folders as they were before the clear, plus any it made before
  /// returning, are put back after the deletes that follow it.
  @Test func aClearSurvivesAKillRightAfterIt() async throws {
    let cached = request(httpCache: true)
    try storeResponse(for: cached, in: adapter.loader)
    try #require(try await reachesDisk(cached))
    let fileManager = FileManager.default
    let before = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fileManager.copyItem(at: root, to: before)
    let namesBefore = Set(try fileManager.contentsOfDirectory(atPath: root.path))

    adapter.loader.clearDiskCache()
    let made = Set(try fileManager.contentsOfDirectory(atPath: root.path)).subtracting(namesBefore)

    try await Task.sleep(for: .milliseconds(500))
    try fileManager.removeItem(at: root)
    try fileManager.moveItem(at: before, to: root)
    for name in made {
      try fileManager.createDirectory(
        at: root.appendingPathComponent(name), withIntermediateDirectories: true)
    }

    let relaunched = relaunch()
    #expect(await relaunched.load(cached).image == nil)
  }

  /// What the app stores after a clear is still there at its next launch.
  @Test func aNewLoaderReadsWhatWasCachedAfterTheLastClear() async throws {
    adapter.loader.clearDiskCache()
    let cached = request(httpCache: true)
    try storeResponse(for: cached, in: adapter.loader)

    #expect(try await reachesDisk(cached))
  }
}
