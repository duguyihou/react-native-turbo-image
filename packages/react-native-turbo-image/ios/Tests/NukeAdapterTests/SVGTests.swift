// SVG decodes via private CoreSVG to a vector `UIImage` (ADR 0008); a
// processor gets it rasterized at `vectorDecodeSize`. If iOS drops a CoreSVG
// symbol, these all fail with `decode`.

import Testing
import TurboImageLoaderAPI
import UIKit

@testable import TurboImageNuke

@MainActor
@Suite(.serialized)
struct SVGTests {
  let adapter = Adapter()
  /// The fixture's canvas (its `viewBox`).
  let canvas = CGSize(width: 120, height: 80)

  @Test func anSVGIsDetectedFromItsBytes() async throws {
    let loaded = await adapter.load(adapter.request(for: try Fixture.svg()))

    #expect(loaded.error == nil)
    #expect(loaded.image?.size == canvas)
    #expect(loaded.animation == nil)
  }

  /// An arc's flags may run into the next number, as SVGO writes them:
  /// `a8 8 0 018-8` is flags 0 and 1, then x 8. CoreSVG alone misreads such
  /// a run of arcs under one command letter, and draws nothing here (#382).
  @Test func arcsWithRunTogetherFlagsAreDrawnAsSpelledOut() async throws {
    // A disc of radius 8 at (10, 10): four quarter arcs under one `a`.
    let runTogether = "M2 10a8 8 0 018-8 8 8 0 018 8 8 8 0 01-8 8 8 8 0 01-8-8z"
    let spelledOut = "M2 10a8 8 0 0 1 8 -8 8 8 0 0 1 8 8 8 8 0 0 1 -8 8 8 8 0 0 1 -8 -8z"
    func drawn(_ path: String) async throws -> UIImage {
      let file = try Fixture.svg(
        """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20">
          <path fill="#000" d="\(path)"/>
        </svg>
        """)
      return try #require(await adapter.load(adapter.request(for: file)).image)
    }

    let image = try await drawn(runTogether)

    for (point, label) in [
      (CGPoint(x: 10, y: 3), "top"), (CGPoint(x: 17, y: 10), "right"),
      (CGPoint(x: 10, y: 17), "bottom"), (CGPoint(x: 3, y: 10), "left"),
    ] {
      #expect(alpha(of: image, at: point) > 0.9, "the disc's \(label)")
    }
    #expect(alpha(of: image, at: CGPoint(x: 1, y: 1)) < 0.1, "outside the disc")
    // Not just a disc: the same pixels as the spelled-out path.
    #expect(pixels(of: image) == pixels(of: try await drawn(spelledOut)))
  }

  /// The decode bound is for bitmaps; a vector stays a vector.
  @Test func aDecodeBoundLeavesTheVectorAlone() async throws {
    let loaded = await adapter.load(
      adapter.request(for: try Fixture.svg(), decodeSize: CGSize(width: 30, height: 20)))

    #expect(loaded.image?.size == canvas)
  }

  @Test func aProcessorGetsTheVectorDrawnAtTheRequestedSize() async throws {
    let seen = Recorded<CGSize>()
    _ = await adapter.load(
      adapter.request(
        for: try Fixture.svg(), vectorSize: CGSize(width: 60, height: 40), processorKey: "record",
        processor: { image in
          seen.value = CGSize(
            width: image.size.width * image.scale, height: image.size.height * image.scale)
          return image
        }))

    #expect(seen.value == CGSize(width: 60, height: 40))
  }

  /// No view size: own size at screen scale, same size in points.
  @Test func withoutASizeAProcessorGetsTheVectorAtScreenScale() async throws {
    let seen = Recorded<[CGFloat]>()
    _ = await adapter.load(
      adapter.request(
        for: try Fixture.svg(), vectorSize: .zero, displayScale: 2, processorKey: "record",
        processor: { image in
          seen.value = [image.size.width, image.size.height, image.scale]
          return image
        }))

    #expect(seen.value == [canvas.width, canvas.height, 2])
  }

  /// Different drawn sizes must not share a cache entry.
  @Test func aProcessedSVGIsCachedPerDrawnSize() async throws {
    let file = try Fixture.svg()
    let key = UUID().uuidString
    func request(drawnAt size: CGSize) -> TIImageRequest {
      adapter.request(
        for: file, cacheKey: key, vectorSize: size, processorKey: "tint", processor: { $0 })
    }
    _ = await adapter.load(request(drawnAt: CGSize(width: 60, height: 40)))

    let other = await adapter.load(request(drawnAt: CGSize(width: 30, height: 20)))
    let same = await adapter.load(request(drawnAt: CGSize(width: 60, height: 40)))

    #expect(other.fromMemoryCache == false)
    #expect(other.pixelSize == CGSize(width: 30, height: 20))
    #expect(same.fromMemoryCache)
  }

  /// `scale-down` draws a vector at its own size for a view-sized decode.
  /// A `contain` view of that size must not hand it its view-sized drawing.
  @Test func anOwnSizeDrawingIsCachedApartFromAViewSizedOne() async throws {
    let file = try Fixture.svg()
    let key = UUID().uuidString
    let view = CGSize(width: 300, height: 200)
    func request(vectorSize: CGSize) -> TIImageRequest {
      adapter.request(
        for: file, cacheKey: key, decodeSize: view, vectorSize: vectorSize,
        processorKey: "tint", processor: { $0 })
    }
    _ = await adapter.load(request(vectorSize: view))

    let ownSize = await adapter.load(request(vectorSize: .zero))

    #expect(ownSize.fromMemoryCache == false)
    #expect(ownSize.pixelSize == canvas)
  }

  /// The alpha of `image`, drawn at its point size and 1x, at `point`.
  private func alpha(of image: UIImage, at point: CGPoint) -> CGFloat {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = false
    let bitmap = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
      image.draw(in: CGRect(origin: .zero, size: image.size))
    }
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(
      data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Draw so that `point` (top-left origin) lands on the context's only pixel.
    context.draw(
      bitmap.cgImage!,
      in: CGRect(
        x: -point.x, y: point.y - image.size.height + 1, width: image.size.width,
        height: image.size.height))
    return CGFloat(pixel[3]) / 255
  }

  /// `image` drawn at its point size and 1x, as PNG data.
  private func pixels(of image: UIImage) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = false
    return UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in
      image.draw(in: CGRect(origin: .zero, size: image.size))
    }
  }
}
