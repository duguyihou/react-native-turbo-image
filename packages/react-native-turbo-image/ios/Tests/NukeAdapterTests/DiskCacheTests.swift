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

  /// Whether a loader opened later, as at the app's next launch, serves
  /// `request` from the HTTP cache. `URLCache` writes to disk after
  /// `storeCachedResponse` returns: a loader opened at once missed in 3 of
  /// 5 runs on a Mac, and a fixed 1 s wait was too short on a CI runner.
  /// So this asks again until a deadline instead of sleeping.
  func reachesDisk(_ request: TIImageRequest) async throws -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    let start = ContinuousClock.now  // PROBE
    var attempts = 0  // PROBE
    while ContinuousClock.now < deadline {
      attempts += 1  // PROBE
      let t0 = ContinuousClock.now  // PROBE
      let relaunched = relaunch()  // PROBE
      let inRelaunched = relaunched.loader.urlCache.cachedResponse(for: URLRequest(url: request.url)) != nil  // PROBE
      let inWriter = adapter.loader.urlCache.cachedResponse(for: URLRequest(url: request.url)) != nil  // PROBE
      let hit = await relaunched.load(request).image != nil  // PROBE
      print("PROBE attempt \(attempts) hit=\(hit) inRelaunched=\(inRelaunched) inWriter=\(inWriter) took=\(ContinuousClock.now - t0) since=\(ContinuousClock.now - start) folders=\((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []) db=\(FileManager.default.fileExists(atPath: root.appendingPathComponent("1/Cache.db").path))")  // PROBE
      if hit { return true }
      try await Task.sleep(for: .milliseconds(50))
    }
    // PROBE: late or never? Ask the disk directly, without loads, for 120 s.
    let generation = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).compactMap { Int($0) }.max() ?? 1  // PROBE
    while ContinuousClock.now - start < .seconds(120) {  // PROBE
      let onDisk = URLCache(memoryCapacity: 0, diskCapacity: 50_000_000, directory: root.appendingPathComponent(String(generation))).cachedResponse(for: URLRequest(url: request.url)) != nil  // PROBE
      if onDisk { print("PROBE late landed since=\(ContinuousClock.now - start)"); return false }  // PROBE
      try await Task.sleep(for: .milliseconds(500))  // PROBE
    }  // PROBE
    print("PROBE never landed within 120 s; inWriter=\(adapter.loader.urlCache.cachedResponse(for: URLRequest(url: request.url)) != nil) folders=\((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])")  // PROBE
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

  @Test func clearDiskCacheEmptiesTheKeyedTier() async throws {
    let cached = request(httpCache: false)
    try storeData(for: cached)
    #expect(await cachedFilePath(cached) != nil)

    adapter.loader.clearDiskCache()

    #expect(await cachedFilePath(cached) == nil)
    #expect(await adapter.load(cached).image == nil)
  }

  /// The race: a load the moment the clear returns, then the same load later.
  /// Settled first, as an entry cached in an earlier session would be.
  @Test(arguments: 0..<5) func aUrlCacheLoadRightAfterTheClearMisses(round: Int) async throws {
    let cached = request(httpCache: true)
    try storeResponse(for: cached, in: adapter.loader)
    try #require(try await reachesDisk(cached))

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
    // wait was too short on a CI runner, which left all three folders.
    var folders = try FileManager.default.contentsOfDirectory(atPath: root.path)
    let deadline = ContinuousClock.now + .seconds(10)
    while folders.count != 1, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
      folders = try FileManager.default.contentsOfDirectory(atPath: root.path)
    }
    if folders.count != 1 {  // PROBE: late or never?
      let lateStart = ContinuousClock.now  // PROBE
      var late = folders  // PROBE
      while late.count != 1, ContinuousClock.now - lateStart < .seconds(110) {  // PROBE
        try await Task.sleep(for: .milliseconds(500))  // PROBE
        late = try FileManager.default.contentsOfDirectory(atPath: root.path)  // PROBE
      }  // PROBE
      print("PROBE folders after deadline=\(folders) then=\(late) extra=\(ContinuousClock.now - lateStart)")  // PROBE
    }  // PROBE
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
