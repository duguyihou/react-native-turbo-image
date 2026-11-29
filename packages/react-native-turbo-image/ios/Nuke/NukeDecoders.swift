// Decoders picked by content:
//   * animated GIF/APNG/WebP: Nuke's still plus an attached animation,
//   * SVG: private CoreSVG (App Review risk accepted, see migration-plan.md),
//   * everything else: Nuke's default.

import Foundation
import ImageIO
import TINuke
import UIKit

enum TurboImageDecoders {
  /// `makeImageDecoder`. Nuke picks a task's decoder from the first chunk and
  /// keeps it, so return a dispatcher that decides on the complete bytes.
  static func make(_ context: ImageDecodingContext, animations: AnimationSources) -> (
    any ImageDecoding
  )? {
    ContentDecoder(
      fallback: ImageDecoders.Default(context: context),
      // The adapter sets `imageID` to the request's cache key.
      cacheKey: context.request.imageID,
      animations: animations)
  }
}

/// Picks a decoder by content on complete data; partial previews use Nuke's.
struct ContentDecoder: ImageDecoding {
  /// Nuke's decoder, if it recognised the data (holds preview state and `thumbnail`).
  let fallback: ImageDecoders.Default?
  let cacheKey: String?
  let animations: AnimationSources

  func decode(_ data: Data) throws -> ImageContainer {
    if SVGDecoder.isSVG(data) {
      return try SVGDecoder().decode(data)
    }
    // The still (first frame if animated), within the decode bound.
    var container = try (fallback ?? ImageDecoders.Default()).decode(data)
    if let animation = animations.source(in: data, cacheKey: cacheKey) {
      container.animation = animation
      // So the memory cache counts the animation's bytes.
      container.data = animation.data
    }
    return container
  }

  func decodePartiallyDownloadedData(_ data: Data) -> ImageContainer? {
    fallback?.decodePartiallyDownloadedData(data)
  }
}

/// Skips Nuke's decompression for SVG, which would rasterise the vector.
final class TurboImagePipelineDelegate: ImagePipeline.Delegate {
  func shouldDecompress(response: ImageResponse, for request: ImageRequest, pipeline: ImagePipeline)
    -> Bool
  {
    guard pipeline.configuration.isDecompressionEnabled else { return false }
    return response.container.type != SVGDecoder.assetType
  }
}

// MARK: - Animated images

/// Finds the animation in a complete image. Replaces Nuke's parsing, which
/// skips `thumbnail` requests and also animates HEIC/AVIF (stills on Android).
/// Hands out one source per image, so all view sizes share frames.
final class AnimationSources: @unchecked Sendable {
  // Only the documented animated formats (TIFF/ICO/HEIC can be multi-image too).
  private static let animatedTypes: Set<String> = [
    "com.compuserve.gif", "public.png", "org.webmproject.webp",
  ]

  // Weak, so evicted images' bytes are freed. Locked: decodes run concurrently.
  private let lock = NSLock()
  private let live = NSMapTable<NSString, AnimatedImageSource>.strongToWeakObjects()

  /// Nil for a still, including a single-frame GIF and a plain PNG.
  func source(in data: Data, cacheKey: String?) -> AnimatedImageSource? {
    // Cheap header check first; `AnimatedImageSource` reads every frame delay.
    guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
      let type = CGImageSourceGetType(imageSource) as String?,
      Self.animatedTypes.contains(type),
      CGImageSourceGetCount(imageSource) > 1
    else { return nil }

    guard let key = cacheKey.map({ $0 as NSString }) else {
      return AnimatedImageSource(data: data)
    }
    if let existing = existing(for: key, matching: data) {
      return existing
    }
    // Parsed outside the lock (slow). Delays <= 10 ms become 100 ms, as browsers do.
    guard let source = AnimatedImageSource(data: data) else { return nil }
    return lock.withLock {
      // Re-check: two sizes may decode at once; the second takes the first's.
      if let existing = live.object(forKey: key), existing.data == data {
        return existing
      }
      live.setObject(source, forKey: key)
      return source
    }
  }

  /// Compares bytes too: a key's image can change (dispose, revalidation).
  private func existing(for key: NSString, matching data: Data) -> AnimatedImageSource? {
    guard let existing = lock.withLock({ live.object(forKey: key) }), existing.data == data else {
      return nil
    }
    return existing
  }
}

// MARK: - SVG (private CoreSVG)

struct SVGDecoder: ImageDecoding {
  static let assetType = AssetType(rawValue: "public.svg-image")

  /// Cheap sniff for an `<svg` element near the start.
  static func isSVG(_ data: Data) -> Bool {
    // Lossy: the cut may split a UTF-8 character.
    let text = String(decoding: data.prefix(4096), as: UTF8.self)
    let trimmed = text.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
    return trimmed.hasPrefix("<") && text.contains("<svg")
  }

  func decode(_ data: Data) throws -> ImageContainer {
    guard let image = CoreSVG.image(from: SVGArcSpelling.separated(data)) else {
      throw ImageDecodingError.unknown
    }
    // The original bytes, as served, are what the caches keep.
    return ImageContainer(image: image, type: Self.assetType, data: data)
  }
}

/// Respells path data that CoreSVG would misread.
///
/// An arc's two flags may run into the next number: `a8 8 0 018-8` is flags
/// 0 and 1, then x 8. SVGO writes arcs this way. In a run of arcs that share
/// one command letter, CoreSVG misreads that spelling and draws the rest of
/// the path wrong (#382: a logo lost a letter). The exact trigger is
/// CoreSVG's; every failing case seen had three or more arcs in the run.
/// Android's renderer reads them correctly. This puts a space between every
/// number and flag of each path that has an arc: the same drawing in a
/// spelling CoreSVG reads.
///
/// Only `d` attributes are rewritten.
/// TODO: paths given in CSS (`d: path(...)`) keep their spelling.
enum SVGArcSpelling {
  private static let pathAttribute = try! NSRegularExpression(
    pattern: #"(\sd\s*=\s*)(["'])([^"']*)\2"#)

  /// `svg` with its arc paths respelled; unchanged if none needed it.
  static func separated(_ svg: Data) -> Data {
    guard let text = String(data: svg, encoding: .utf8) else { return svg }
    let source = text as NSString
    let result = NSMutableString(string: text)
    var changed = false
    // Backwards, so earlier ranges stay valid as the text changes length.
    for match in pathAttribute.matches(in: text, range: NSRange(location: 0, length: source.length))
      .reversed()
    {
      let pathRange = match.range(at: 3)
      let path = source.substring(with: pathRange)
      guard path.contains(where: { $0 == "a" || $0 == "A" }), let spaced = separated(path: path)
      else { continue }
      result.replaceCharacters(in: pathRange, with: spaced)
      changed = true
    }
    guard changed else { return svg }
    return Data((result as String).utf8)
  }

  /// `path` with one space between all its numbers and flags, or nil if it
  /// does not parse (left for CoreSVG to judge as it is). Path syntax is
  /// ASCII, so this walks bytes: a `Character` walk took as long as CoreSVG's
  /// whole decode on a 250 KB path.
  static func separated(path: String) -> String? {
    let bytes = Array(path.utf8)
    var out: [UInt8] = []
    out.reserveCapacity(bytes.count + bytes.count / 4)
    func emit(_ token: ArraySlice<UInt8>) {
      if !out.isEmpty { out.append(UInt8(ascii: " ")) }
      out.append(contentsOf: token)
    }
    var isArc = false
    // Index in the current command's arguments; an arc's are 7 per segment,
    // repeated without the letter, and its 4th and 5th are one-digit flags.
    var argument = 0
    var index = 0
    while index < bytes.count {
      let byte = bytes[index]
      switch byte {
      case UInt8(ascii: " "), UInt8(ascii: ","), UInt8(ascii: "\t"), UInt8(ascii: "\n"),
        UInt8(ascii: "\r"):
        index += 1
      case UInt8(ascii: "e"), UInt8(ascii: "E"):
        return nil  // an exponent with no number before it
      case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"):
        isArc = byte == UInt8(ascii: "a") || byte == UInt8(ascii: "A")
        argument = 0
        emit(bytes[index...index])
        index += 1
      default:
        if isArc && (argument % 7 == 3 || argument % 7 == 4) {
          guard byte == UInt8(ascii: "0") || byte == UInt8(ascii: "1") else { return nil }
          emit(bytes[index...index])
          index += 1
        } else {
          guard let end = numberEnd(in: bytes, from: index) else { return nil }
          emit(bytes[index..<end])
          index = end
        }
        argument += 1
      }
    }
    return String(decoding: out, as: UTF8.self)
  }

  /// The end of the number starting at `start`: sign, digits, one point,
  /// exponent. nil if no digit is there.
  private static func numberEnd(in bytes: [UInt8], from start: Int) -> Int? {
    var index = start
    func isDigit(_ at: Int) -> Bool {
      at < bytes.count && bytes[at] >= UInt8(ascii: "0") && bytes[at] <= UInt8(ascii: "9")
    }
    func skipDigits() -> Bool {
      let before = index
      while isDigit(index) { index += 1 }
      return index != before
    }
    if bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") { index += 1 }
    var digits = skipDigits()
    if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
      index += 1
      digits = skipDigits() || digits
    }
    guard digits else { return nil }
    if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
      let exponent = index
      index += 1
      if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-")
      {
        index += 1
      }
      if !skipDigits() { index = exponent }
    }
    return index
  }
}

/// Rasterises a vector image for a processor (`vectorDecodeSize`).
struct VectorTarget: Sendable {
  /// In pixels. Zero: the image's own size. A zero height: width only.
  let size: CGSize
  let fill: Bool
  let displayScale: CGFloat

  private static let maxPixels: CGFloat = 4096

  /// `image` as a bitmap of the target's size, or nil if it has no area.
  func draw(_ image: UIImage) -> UIImage? {
    let canvas = image.size
    guard canvas.width > 0, canvas.height > 0 else { return nil }
    // At its own size, keep the point size; fitted to a view, 1x like Nuke's bitmaps.
    let pixelsPerPoint: CGFloat
    let bitmapScale: CGFloat
    if size.width > 0 {
      let horizontal = size.width / canvas.width
      let vertical = size.height > 0 ? size.height / canvas.height : horizontal
      pixelsPerPoint = fill ? max(horizontal, vertical) : min(horizontal, vertical)
      bitmapScale = 1
    } else {
      pixelsPerPoint = max(displayScale, 1)
      bitmapScale = pixelsPerPoint
    }
    // Cap at 4096 px (Coil's `maxBitmapSize`), or fill could ask for a huge bitmap.
    let largest = max(canvas.width, canvas.height) * pixelsPerPoint
    let capped = pixelsPerPoint * min(1, Self.maxPixels / largest)
    let pixels = CGSize(
      width: max((canvas.width * capped).rounded(), 1),
      height: max((canvas.height * capped).rounded(), 1))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = false
    let bitmap = UIGraphicsImageRenderer(size: pixels, format: format).image { _ in
      image.draw(in: CGRect(origin: .zero, size: pixels))
    }
    guard let cgImage = bitmap.cgImage else { return nil }
    return UIImage(cgImage: cgImage, scale: bitmapScale, orientation: .up)
  }
}

/// CoreSVG via dlsym plus private `+[UIImage _imageWithCGSVGDocument:]`.
/// Every symbol is checked, so a removed one fails as `decode`, not a crash.
private enum CoreSVG {
  private typealias CreateFromData = @convention(c) (CFData, CFDictionary?) -> OpaquePointer?
  private typealias Release = @convention(c) (OpaquePointer) -> Void
  private typealias GetCanvasSize = @convention(c) (OpaquePointer) -> CGSize
  private typealias ImageWithDocument =
    @convention(c) (AnyObject, Selector, OpaquePointer) -> UIImage?

  private struct Symbols: @unchecked Sendable {
    let create: CreateFromData
    let release: Release
    let canvasSize: GetCanvasSize
  }

  // Resolved once. `@unchecked Sendable`: C function pointers are immutable.
  private static let symbols: Symbols? = {
    guard
      let handle = dlopen("/System/Library/PrivateFrameworks/CoreSVG.framework/CoreSVG", RTLD_NOW),
      let create = dlsym(handle, "CGSVGDocumentCreateFromData"),
      let release = dlsym(handle, "CGSVGDocumentRelease"),
      let canvasSize = dlsym(handle, "CGSVGDocumentGetCanvasSize")
    else { return nil }
    return Symbols(
      create: unsafeBitCast(create, to: CreateFromData.self),
      release: unsafeBitCast(release, to: Release.self),
      canvasSize: unsafeBitCast(canvasSize, to: GetCanvasSize.self))
  }()

  private static let imageSelector = NSSelectorFromString("_imageWithCGSVGDocument:")

  static func image(from data: Data) -> UIImage? {
    guard let symbols, UIImage.responds(to: imageSelector),
      let document = symbols.create(data as CFData, nil)
    else { return nil }
    // The UIImage retains the document it renders from; this +1 is ours.
    defer { symbols.release(document) }
    guard symbols.canvasSize(document) != .zero else { return nil }
    let implementation = UIImage.method(for: imageSelector)
    let makeImage = unsafeBitCast(implementation, to: ImageWithDocument.self)
    return makeImage(UIImage.self, imageSelector, document)
  }
}
