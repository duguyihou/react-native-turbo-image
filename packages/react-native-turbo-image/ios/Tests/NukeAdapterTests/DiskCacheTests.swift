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
  let adapter = Adapter()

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
    try await Task.sleep(for: .milliseconds(300))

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
    try await Task.sleep(for: .milliseconds(300))

    adapter.loader.clearDiskCache()
    adapter.loader.clearDiskCache()
    // `URLCache` makes its folder on its first write.
    try storeResponse(for: request(httpCache: true), in: adapter.loader)
    try await Task.sleep(for: .milliseconds(300))

    let root = try #require(
      FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    ).appendingPathComponent("com.turboimage.URLCache")
    let folders = try FileManager.default.contentsOfDirectory(atPath: root.path)
    #expect(folders.count == 1, "\(folders)")
  }

  /// What the app stores after a clear is still there at its next launch.
  @Test func aNewLoaderReadsWhatWasCachedAfterTheLastClear() async throws {
    adapter.loader.clearDiskCache()
    let cached = request(httpCache: true)
    try storeResponse(for: cached, in: adapter.loader)
    // `URLCache` writes to disk later; a new instance reads only the disk.
    try await Task.sleep(for: .seconds(1))

    let relaunched = Adapter()

    #expect(await relaunched.load(cached).image != nil)
  }
}
