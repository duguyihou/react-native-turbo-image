// libFuzzer target for the placeholder decoders. Blurhash and thumbhash
// strings come from app data, usually a server, so Placeholder.h promises
// that malformed input returns nullopt and never reads out of bounds. The
// sanitizers check the second half; the checks below check the shape of
// every image the decoders do return.
//
// Input: two bytes that pick the blurhash size, then the blurhash, a
// newline, and the thumbhash. A plain-text format, so a seed in
// corpus/placeholder/ is readable and a crash file can be pasted into a
// test.

#include <turboimage/Placeholder.h>

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <string_view>

namespace {

void require(bool holds) {
  if (!holds) std::abort();
}

void requireShape(const turboimage::RgbaImage& image) {
  require(image.width > 0 && image.height > 0);
  require(image.pixels.size() == static_cast<std::size_t>(image.width) * image.height * 4);
}

}  // namespace

extern "C" int LLVMFuzzerTestOneInput(const std::uint8_t* data, std::size_t size) {
  if (size < 2) return 0;
  // [1, 128], the range decodeBlurhash accepts.
  const int width = 1 + data[0] % 128;
  const int height = 1 + data[1] % 128;
  const std::string_view rest(reinterpret_cast<const char*>(data + 2), size - 2);
  const auto newline = rest.find('\n');
  const auto blurhash = rest.substr(0, newline);
  const auto thumbhash =
      newline == std::string_view::npos ? std::string_view{} : rest.substr(newline + 1);

  if (const auto image = turboimage::decodeBlurhash(blurhash, width, height)) {
    requireShape(*image);
    require(image->width == width && image->height == height);
  }

  if (const auto image = turboimage::decodeThumbhash(thumbhash)) {
    requireShape(*image);
    // Long edge 32 px.
    require(std::max(image->width, image->height) == 32);
  }

  if (const auto image = turboimage::decodePlaceholder(blurhash, thumbhash)) {
    requireShape(*image);
    // Premultiplied: no channel exceeds alpha.
    for (std::size_t i = 0; i < image->pixels.size(); i += 4) {
      const auto alpha = image->pixels[i + 3];
      require(image->pixels[i] <= alpha && image->pixels[i + 1] <= alpha &&
              image->pixels[i + 2] <= alpha);
    }
  }
  return 0;
}
