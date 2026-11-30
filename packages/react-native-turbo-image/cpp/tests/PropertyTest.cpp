// Property tests for the core: each test states an invariant the headers
// promise (or the code relies on) and checks it against many generated
// inputs. A failure prints the seed; rerun one case with
// TURBOIMAGE_PROPERTY_SEED=<seed>, or scale up with
// TURBOIMAGE_PROPERTY_CASES=<n> (default 400 per property).
//
// Generators use raw `std::mt19937_64` output only, so a seed reproduces the
// same case with any standard library.

#include <gtest/gtest.h>

#include <algorithm>
#include <array>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <limits>
#include <optional>
#include <random>
#include <set>
#include <sstream>
#include <string>
#include <vector>

#include "turboimage/ImageRequest.h"
#include "turboimage/Placeholder.h"
#include "turboimage/Processing.h"
#include "turboimage/Progress.h"
#include "turboimage/ViewLifecycle.h"

namespace turboimage {
namespace {

// --- harness ------------------------------------------------------------------

class Gen {
 public:
  explicit Gen(std::uint64_t seed) : rng_(seed) {}

  // Uniform in [lo, hi], by rejection on raw output (portable).
  std::int64_t range(std::int64_t lo, std::int64_t hi) {
    const auto span = static_cast<std::uint64_t>(hi - lo) + 1;
    if (span == 0) {
      return static_cast<std::int64_t>(rng_());
    }
    const std::uint64_t limit = std::numeric_limits<std::uint64_t>::max() / span * span;
    std::uint64_t value = 0;
    do {
      value = rng_();
    } while (value >= limit);
    return lo + static_cast<std::int64_t>(value % span);
  }
  int integer(int lo, int hi) { return static_cast<int>(range(lo, hi)); }
  bool chance(int percent) { return range(0, 99) < percent; }
  double unit() { return static_cast<double>(rng_() >> 11) / 9007199254740992.0; }
  template <typename T>
  const T& pick(const std::vector<T>& items) {
    return items[static_cast<std::size_t>(range(0, static_cast<std::int64_t>(items.size()) - 1))];
  }
  std::string text(std::string_view alphabet, int maxLength) {
    std::string out;
    const int length = integer(0, maxLength);
    for (int i = 0; i < length; ++i) {
      out += alphabet[static_cast<std::size_t>(
          range(0, static_cast<std::int64_t>(alphabet.size()) - 1))];
    }
    return out;
  }
  std::string bytes(int maxLength) {
    std::string out;
    const int length = integer(0, maxLength);
    for (int i = 0; i < length; ++i) {
      out += static_cast<char>(range(0, 255));
    }
    return out;
  }
  // Awkward doubles first: NaN, infinities, signed zero, denormals, .5s.
  double awkwardDouble() {
    static const std::vector<double> specials = {std::numeric_limits<double>::quiet_NaN(),
                                                 std::numeric_limits<double>::infinity(),
                                                 -std::numeric_limits<double>::infinity(),
                                                 0.0,
                                                 -0.0,
                                                 1e-300,
                                                 0.49,
                                                 0.5,
                                                 0.51,
                                                 1.5,
                                                 2.5,
                                                 -1,
                                                 1e12,
                                                 65535.4,
                                                 65535.6,
                                                 250.5,
                                                 251};
    if (chance(30)) {
      return pick(specials);
    }
    return unit() * (chance(50) ? 4 : 3000);
  }

 private:
  std::mt19937_64 rng_;
};

int caseCount() {
  if (const char* env = std::getenv("TURBOIMAGE_PROPERTY_CASES")) {
    return std::max(1, std::atoi(env));
  }
  return 400;
}

// Runs `property` for each seed; stops at the first failing case.
void forAll(const std::function<void(Gen&)>& property, int cases = caseCount()) {
  if (const char* env = std::getenv("TURBOIMAGE_PROPERTY_SEED")) {
    const auto seed = std::strtoull(env, nullptr, 10);
    SCOPED_TRACE("seed " + std::to_string(seed));
    Gen gen(seed);
    property(gen);
    return;
  }
  for (int i = 0; i < cases; ++i) {
    const auto seed = static_cast<std::uint64_t>(i) * 0x9E3779B97F4A7C15ULL + 1;
    SCOPED_TRACE("seed " + std::to_string(seed));
    Gen gen(seed);
    property(gen);
    if (::testing::Test::HasFailure()) {
      return;
    }
  }
}

// --- URIs -----------------------------------------------------------------------

// URIs built from the pieces that parsers disagree on: scheme case, extra
// slashes and backslashes, userinfo with '@' and ':', IPv6, ports, and
// path/query/fragment delimiters.
std::string arbitraryUri(Gen& gen) {
  if (gen.chance(10)) {
    return gen.bytes(24);
  }
  static const std::vector<std::string> schemes = {
      "http", "https", "HTTP", "HtTpS", "file", "content", "android.resource", "ftp", "", "data"};
  static const std::vector<std::string> separators = {"://", "://", "://",   ":///", "://\\",
                                                      ":/",  ":",   ":\\\\", "://"};
  static const std::vector<std::string> hosts = {"example.com",     "EXAMPLE.com",
                                                 "cdn.Example.COM", "evil.test",
                                                 "[::1]",           "[2001:DB8::1]",
                                                 "127.0.0.1",       "",
                                                 "\xc3\x89vil",     "a"};
  static const std::vector<std::string> ports = {"", "", ":80", ":443", ":8080", ":", ":080"};
  std::string uri = gen.pick(schemes) + gen.pick(separators);
  if (gen.chance(30)) {
    uri += gen.text("aB:@%\\", 5) + "@";
  }
  uri += gen.pick(hosts) + gen.pick(ports);
  uri += gen.text("/?#\\@:aB%.", 8);
  return uri;
}

// Independent oracle: the origin a WHATWG URL parser (and OkHttp, which
// follows it for http/https) connects to, or nullopt if the URL would not
// load or is not http(s). Written from the spec, not from the core, so the
// two can be compared.
std::optional<std::string> referenceOrigin(std::string_view raw) {
  std::string uri;
  for (const char c : raw) {
    if (c != '\t' && c != '\n' && c != '\r') {
      uri += c;
    }
  }
  const auto notSpace = [](char c) { return static_cast<unsigned char>(c) > 0x20; };
  const auto first = std::find_if(uri.begin(), uri.end(), notSpace);
  const auto last = std::find_if(uri.rbegin(), uri.rend(), notSpace).base();
  uri = first < last ? std::string(first, last) : std::string();

  const auto colon = uri.find(':');
  if (colon == std::string::npos || colon == 0) {
    return std::nullopt;
  }
  std::string scheme = uri.substr(0, colon);
  std::transform(scheme.begin(), scheme.end(), scheme.begin(),
                 [](char c) { return c >= 'A' && c <= 'Z' ? static_cast<char>(c + 32) : c; });
  if (scheme != "http" && scheme != "https") {
    return std::nullopt;
  }
  // Special schemes skip any run of '/' and '\' before the authority.
  std::size_t start = colon + 1;
  while (start < uri.size() && (uri[start] == '/' || uri[start] == '\\')) {
    ++start;
  }
  std::size_t end = uri.find_first_of("/\\?#", start);
  if (end == std::string::npos) {
    end = uri.size();
  }
  std::string hostPort = uri.substr(start, end - start);
  if (const auto at = hostPort.rfind('@'); at != std::string::npos) {
    hostPort = hostPort.substr(at + 1);
  }
  std::string host = hostPort;
  std::string port;
  const auto bracket = hostPort.rfind(']');
  const auto portColon = hostPort.rfind(':');
  if (portColon != std::string::npos && (bracket == std::string::npos || portColon > bracket)) {
    host = hostPort.substr(0, portColon);
    port = hostPort.substr(portColon + 1);
  }
  if (host.empty()) {
    return std::nullopt;  // no host: the URL fails to parse
  }
  std::transform(host.begin(), host.end(), host.begin(),
                 [](char c) { return c >= 'A' && c <= 'Z' ? static_cast<char>(c + 32) : c; });
  long number = scheme == "http" ? 80 : 443;
  if (!port.empty()) {
    if (port.size() > 5 ||
        !std::all_of(port.begin(), port.end(), [](char c) { return c >= '0' && c <= '9'; })) {
      return std::nullopt;
    }
    number = std::stol(port);
    if (number > 65535) {
      return std::nullopt;
    }
  }
  return scheme + "://" + host + ":" + std::to_string(number);
}

TEST(Property, CanonicalCacheKeyIsIdempotent) {
  forAll([](Gen& gen) {
    const auto uri = arbitraryUri(gen);
    const auto once = canonicalCacheKey(uri);
    EXPECT_EQ(canonicalCacheKey(once), once) << uri;
  });
}

TEST(Property, CanonicalisingKeepsTheOrigin) {
  forAll([](Gen& gen) {
    const auto uri = arbitraryUri(gen);
    const auto canonical = canonicalCacheKey(uri);
    EXPECT_EQ(sameOrigin(uri, uri), sameOrigin(uri, canonical)) << uri;
    EXPECT_EQ(isRemoteSource(uri), isRemoteSource(canonical)) << uri;
  });
}

TEST(Property, SameOriginIsAnEquivalenceOnURIsThatHaveOne) {
  forAll([](Gen& gen) {
    const auto a = arbitraryUri(gen);
    const auto b = gen.chance(30) ? a : arbitraryUri(gen);
    const auto c = gen.chance(30) ? b : arbitraryUri(gen);
    EXPECT_EQ(sameOrigin(a, b), sameOrigin(b, a)) << a << " | " << b;
    if (sameOrigin(a, b) && sameOrigin(b, c)) {
      EXPECT_TRUE(sameOrigin(a, c)) << a << " | " << b << " | " << c;
    }
    if (sameOrigin(a, b)) {
      EXPECT_TRUE(sameOrigin(a, a)) << a;
    }
  });
}

// The security property behind `sameOrigin`: `placeholder.uri` gets the
// source's headers only if a real loader would connect to the same origin.
TEST(Property, SameOriginNeverSendsHeadersToAnotherHost) {
  forAll(
      [](Gen& gen) {
        const auto a = arbitraryUri(gen);
        const auto b = arbitraryUri(gen);
        if (!sameOrigin(a, b)) {
          return;
        }
        const auto originA = referenceOrigin(a);
        const auto originB = referenceOrigin(b);
        if (originA && originB) {
          EXPECT_EQ(*originA, *originB) << "sameOrigin(\"" << a << "\", \"" << b << "\")";
        }
      },
      caseCount() * 10);
}

// Same key means the same cached bytes, so two URIs a loader fetches from
// different origins must never share one.
TEST(Property, ACacheKeyNeverSpansTwoOrigins) {
  forAll(
      [](Gen& gen) {
        const auto a = arbitraryUri(gen);
        const auto b = gen.chance(50) ? arbitraryUri(gen) : a;
        if (canonicalCacheKey(a) != canonicalCacheKey(b)) {
          return;
        }
        const auto originA = referenceOrigin(a);
        const auto originB = referenceOrigin(b);
        if (originA && originB) {
          EXPECT_EQ(*originA, *originB) << a << " | " << b;
        }
      },
      caseCount() * 10);
}

TEST(Property, MemoryCacheKeyCandidatesAreTheKeyThenItsCanonicalForm) {
  forAll([](Gen& gen) {
    const auto key = gen.chance(50) ? arbitraryUri(gen) : gen.bytes(12);
    const auto candidates = memoryCacheKeyCandidates(key);
    if (key.empty()) {
      EXPECT_TRUE(candidates.empty());
      return;
    }
    ASSERT_FALSE(candidates.empty());
    ASSERT_LE(candidates.size(), 2U);
    EXPECT_EQ(candidates.front(), key);
    EXPECT_EQ(candidates.back(), canonicalCacheKey(key));
    EXPECT_EQ(std::set<std::string>(candidates.begin(), candidates.end()).size(),
              candidates.size());
  });
}

// --- resolveRequest -------------------------------------------------------------

Header arbitraryHeader(Gen& gen) {
  if (gen.chance(80)) {
    static const std::vector<std::string> names = {"Authorization", "X-Token", "accept", "x_y.z~",
                                                   "If-None-Match"};
    return {gen.pick(names), gen.text("abc XYZ\t09-_=;/", 10)};
  }
  return {gen.bytes(6), gen.bytes(6)};
}

bool referenceHeaderValid(const Header& header) {
  const std::string_view tchar = "!#$%&'*+-.^_`|~";
  const auto isToken = [&](char c) {
    const auto byte = static_cast<unsigned char>(c);
    return (byte < 0x80 && std::isalnum(byte) != 0) || tchar.find(c) != std::string_view::npos;
  };
  if (header.name.empty() || !std::all_of(header.name.begin(), header.name.end(), isToken)) {
    return false;
  }
  return std::all_of(header.value.begin(), header.value.end(), [](char c) {
    const auto byte = static_cast<unsigned char>(c);
    return byte == '\t' || (byte >= 0x20 && byte < 0x7f);
  });
}

ImageRequest arbitraryRequest(Gen& gen) {
  ImageRequest request;
  request.uri = arbitraryUri(gen);
  if (gen.chance(20)) {
    request.cacheKey = gen.text("abcK:/", 8);
  }
  request.cachePolicy = static_cast<CachePolicy>(gen.integer(0, 4));
  request.processing.resize = gen.chance(30) ? gen.awkwardDouble() : 0;
  request.processing.blur = gen.chance(20) ? gen.awkwardDouble() : 0;
  if (gen.chance(15)) {
    request.processing.monochrome = static_cast<std::uint32_t>(gen.range(0, 0xffffffff));
  }
  if (gen.chance(15)) {
    request.processing.tint = static_cast<std::uint32_t>(gen.range(0, 0xffffffff));
  }
  request.pixelRatio =
      gen.chance(80) ? gen.pick(std::vector<double>{1, 2, 3, 2.625}) : gen.awkwardDouble();
  const int headers = gen.chance(50) ? 0 : gen.integer(1, 3);
  for (int i = 0; i < headers; ++i) {
    request.headers.push_back(arbitraryHeader(gen));
  }
  request.allowDownscaling = gen.chance(80);
  request.resizeMode = static_cast<ResizeMode>(gen.integer(0, 4));
  return request;
}

TEST(Property, ResolveRejectsExactlyTheInvalidRequests) {
  forAll([](Gen& gen) {
    const auto request = arbitraryRequest(gen);
    const auto result = resolveRequest(request);
    const auto schemeEnd = request.uri.find("://");
    std::string scheme = schemeEnd == std::string::npos ? "" : request.uri.substr(0, schemeEnd);
    std::transform(scheme.begin(), scheme.end(), scheme.begin(),
                   [](char c) { return c >= 'A' && c <= 'Z' ? static_cast<char>(c + 32) : c; });
    const bool supported = scheme == "http" || scheme == "https" || scheme == "file" ||
                           scheme == "content" || scheme == "android.resource";
    const bool headersValid =
        std::all_of(request.headers.begin(), request.headers.end(), referenceHeaderValid);
    // First failing check wins.
    const RequestError expected = request.uri.empty() ? RequestError::EmptyUri
                                  : !supported        ? RequestError::UnsupportedScheme
                                  : !headersValid     ? RequestError::InvalidHeader
                                                      : RequestError::None;
    EXPECT_EQ(result.error, expected) << request.uri;
    EXPECT_EQ(result.ok(), expected == RequestError::None);
  });
}

TEST(Property, ResolvedTiersFollowThePolicy) {
  forAll([](Gen& gen) {
    auto request = arbitraryRequest(gen);
    request.headers.clear();
    const auto display = resolveRequest(request, RequestPurpose::Display);
    const auto prefetch = resolveRequest(request, RequestPurpose::Prefetch);
    ASSERT_EQ(display.ok(), prefetch.ok());
    if (!display.ok()) {
      return;
    }
    const auto& r = *display.request;
    const bool remote = isRemoteSource(request.uri);

    // Always loadable from somewhere.
    EXPECT_TRUE(r.allowNetwork || r.memory.read || r.disk.read);
    // The HTTP cache needs the network, and only remote sources have one.
    if (r.httpCache) {
      EXPECT_TRUE(r.allowNetwork && remote);
    }
    // Local sources: never on disk, always readable.
    if (!remote) {
      EXPECT_EQ(r.disk, (TierAccess{false, false}));
      EXPECT_TRUE(r.allowNetwork);
    }
    // A tier is never written unless it can also be read back.
    EXPECT_TRUE(r.memory.read || !r.memory.write);
    EXPECT_TRUE(r.disk.read || !r.disk.write);
    // Key: the explicit one, else the canonical URI; headers never matter.
    EXPECT_EQ(r.cacheKey, request.cacheKey.value_or(canonicalCacheKey(request.uri)));
    EXPECT_EQ(r.url, request.uri);
    // The processor key always parses back to the resolved spec.
    if (!r.processorKey.empty()) {
      const auto spec = parseProcessorKey(r.processorKey);
      ASSERT_TRUE(spec.has_value()) << r.processorKey;
      EXPECT_EQ(*spec, resolveProcessing(request.processing, request.pixelRatio));
    }

    // Prefetch differs from display only in memory writes, and only when a
    // disk tier keeps the bytes.
    auto expected = r;
    if (r.disk.write) {
      expected.memory.write = false;
    }
    EXPECT_EQ(*prefetch.request, expected);
  });
}

TEST(Property, HeadersNeverChangeWhatIsCached) {
  forAll([](Gen& gen) {
    auto request = arbitraryRequest(gen);
    request.headers.clear();
    auto withHeaders = request;
    withHeaders.headers = {{"Authorization", "Bearer " + gen.text("abc123", 12)}};
    const auto a = resolveRequest(request);
    const auto b = resolveRequest(withHeaders);
    ASSERT_EQ(a.ok(), b.ok());
    if (a.ok()) {
      auto stripped = *b.request;
      stripped.headers.clear();
      EXPECT_EQ(*a.request, stripped);
    }
  });
}

TEST(Property, DecodeTargetsFollowTheirPrecedence) {
  forAll([](Gen& gen) {
    auto request = arbitraryRequest(gen);
    request.uri = "https://example.com/a.png";
    request.headers.clear();
    const auto r = *resolveRequest(request).request;
    const auto spec = resolveProcessing(request.processing, request.pixelRatio);
    // A vector ignores only `allowDownscaling`.
    if (request.allowDownscaling) {
      EXPECT_EQ(r.decode, r.vectorDecode);
    } else {
      EXPECT_EQ(r.decode.kind, DecodeSize::Kind::Original);
    }
    const auto& v = r.vectorDecode;
    if (spec.resizeWidth > 0) {
      EXPECT_EQ(v, (DecodeSize{DecodeSize::Kind::Width, spec.resizeWidth, false}));
    } else if (spec.blurRadius > 0 || request.resizeMode == ResizeMode::Center) {
      EXPECT_EQ(v.kind, DecodeSize::Kind::Original);
    } else {
      EXPECT_EQ(v.kind, DecodeSize::Kind::View);
      EXPECT_EQ(v.fill, request.resizeMode == ResizeMode::Cover ||
                            request.resizeMode == ResizeMode::Stretch);
    }
    // Only Width carries a width; only View carries fill.
    for (const auto& d : {r.decode, r.vectorDecode}) {
      EXPECT_EQ(d.width > 0, d.kind == DecodeSize::Kind::Width);
      EXPECT_TRUE(d.kind == DecodeSize::Kind::View || !d.fill);
    }
  });
}

// --- geometry -------------------------------------------------------------------

PixelSize arbitrarySize(Gen& gen) {
  if (gen.chance(5)) {
    return {gen.awkwardDouble() - 1, gen.awkwardDouble()};
  }
  return {0.5 + gen.unit() * 4000, 0.5 + gen.unit() * 4000};
}

// Equal counts as near even when both are infinite (a 1e12 x 1e-300 image).
bool near(double a, double b) {
  return a == b || std::abs(a - b) <= 1e-9 * std::max({1.0, std::abs(a), std::abs(b)});
}

TEST(Property, PlacedImagesFitCoverAndKeepTheirShape) {
  forAll(
      [](Gen& gen) {
        const auto image = arbitrarySize(gen);
        const auto box = arbitrarySize(gen);
        const auto mode = static_cast<ResizeMode>(gen.integer(0, 4));
        const ContentPosition position{gen.chance(80) ? gen.unit() : gen.awkwardDouble() - 2,
                                       gen.chance(80) ? gen.unit() : gen.awkwardDouble() - 2};
        const auto rect = placeImage(image, box, mode, position);

        const auto known = [](PixelSize s) {
          return s.width > 0 && s.height > 0 && std::isfinite(s.width) && std::isfinite(s.height);
        };
        if (!known(image) || !known(box) || mode == ResizeMode::Stretch) {
          // Bitwise: a NaN box must come back as given.
          const PlacedRect whole{0, 0, box.width, box.height};
          EXPECT_EQ(std::memcmp(&rect, &whole, sizeof rect), 0);
          return;
        }
        // Never distorted.
        EXPECT_TRUE(near(rect.width / rect.height, image.width / image.height))
            << image.width << "x" << image.height << " in " << box.width << "x" << box.height
            << " -> " << rect.width << "x" << rect.height;
        const bool fits = image.width <= box.width && image.height <= box.height;
        const bool touches = near(rect.width, box.width) || near(rect.height, box.height);
        switch (mode) {
          case ResizeMode::Contain:
            EXPECT_TRUE(rect.width <= box.width * (1 + 1e-12) &&
                        rect.height <= box.height * (1 + 1e-12));
            EXPECT_TRUE(touches);
            break;
          case ResizeMode::Cover:
            EXPECT_TRUE(rect.width >= box.width * (1 - 1e-12) &&
                        rect.height >= box.height * (1 - 1e-12));
            EXPECT_TRUE(touches);
            break;
          case ResizeMode::Center:
            EXPECT_EQ(rect.width, image.width);
            EXPECT_EQ(rect.height, image.height);
            break;
          case ResizeMode::ScaleDown:
            EXPECT_EQ(rect, placeImage(image, box, fits ? ResizeMode::Center : ResizeMode::Contain,
                                       position));
            break;
          case ResizeMode::Stretch:
            break;
        }
        // The origin stays within the free space, whatever the position.
        for (const auto& [origin, free] : {std::pair{rect.x, box.width - rect.width},
                                           std::pair{rect.y, box.height - rect.height}}) {
          EXPECT_GE(origin, std::min(0.0, free) - 1e-9);
          EXPECT_LE(origin, std::max(0.0, free) + 1e-9);
        }
      },
      caseCount() * 5);
}

TEST(Property, ALargerViewNeverCancelsAnUpgrade) {
  forAll(
      [](Gen& gen) {
        const auto decoded = arbitrarySize(gen);
        const auto loadedFor = gen.chance(50) ? decoded : arbitrarySize(gen);
        const auto now = arbitrarySize(gen);
        const bool fill = gen.chance(50);
        const double k = 1 + gen.unit() * 3;
        if (needsLargerDecode(decoded, loadedFor, now, fill)) {
          EXPECT_TRUE(needsLargerDecode(decoded, loadedFor, {now.width * k, now.height * k}, fill));
        }
        // Growth within 1.5x never reloads.
        const PixelSize small{decoded.width * 1.5 * gen.unit(), decoded.height * 1.5 * gen.unit()};
        EXPECT_FALSE(needsLargerDecode(decoded, loadedFor, small, fill));
      },
      caseCount() * 5);
}

// --- processing -----------------------------------------------------------------

ProcessingSpec arbitrarySpec(Gen& gen) {
  ProcessingSpec spec;
  if (gen.chance(50)) spec.resizeWidth = gen.integer(1, gen.chance(10) ? 65535 : 64);
  if (gen.chance(50)) spec.blurRadius = gen.integer(1, gen.chance(10) ? kMaxBlurRadius : 12);
  if (gen.chance(40)) spec.monochrome = static_cast<std::uint32_t>(gen.range(0, 0xffffffff));
  if (gen.chance(40)) {
    spec.tint = gen.chance(30) ? 0xff000000u | static_cast<std::uint32_t>(gen.range(0, 0xffffff))
                               : static_cast<std::uint32_t>(gen.range(0, 0xffffffff));
  }
  return spec;
}

RgbaImage arbitraryImage(Gen& gen, int maxSide = 24) {
  RgbaImage image{
      .width = gen.integer(1, maxSide), .height = gen.integer(1, maxSide), .pixels = {}};
  const bool opaque = gen.chance(30);
  for (int i = 0; i < image.width * image.height; ++i) {
    const auto a = static_cast<std::uint8_t>(opaque ? 255 : gen.integer(0, 255));
    for (int c = 0; c < 3; ++c) {
      image.pixels.push_back(static_cast<std::uint8_t>(gen.integer(0, a)));
    }
    image.pixels.push_back(a);
  }
  return image;
}

bool premultiplied(const RgbaImage& image) {
  for (std::size_t i = 0; i < image.pixels.size(); i += 4) {
    for (std::size_t c = 0; c < 3; ++c) {
      if (image.pixels[i + c] > image.pixels[i + 3]) return false;
    }
  }
  return true;
}

TEST(Property, ProcessorKeysRoundTrip) {
  forAll([](Gen& gen) {
    const auto spec = arbitrarySpec(gen);
    const auto key = processorKey(spec);
    EXPECT_EQ(key.empty(), spec.empty());
    if (!key.empty()) {
      EXPECT_EQ(parseProcessorKey(key), spec) << key;
    }
  });
}

TEST(Property, OnlyCanonicalProcessorKeysParse) {
  forAll(
      [](Gen& gen) {
        std::string key = gen.chance(70) ? "ti1" : "";
        key += gen.text(";;;wbmt==0123456789abcdefABCDEF-+ x", 30);
        if (const auto spec = parseProcessorKey(key)) {
          EXPECT_EQ(processorKey(*spec), key);
          EXPECT_LE(spec->resizeWidth, 65535);
          EXPECT_LE(spec->blurRadius, kMaxBlurRadius);
        }
      },
      caseCount() * 10);
}

TEST(Property, ResolvedProcessingIsInRangeWhateverTheProps) {
  forAll([](Gen& gen) {
    ProcessingOptions options;
    options.resize = gen.awkwardDouble() * (gen.chance(10) ? 1e9 : 1);
    options.blur = gen.awkwardDouble();
    if (gen.chance(50)) options.monochrome = static_cast<std::uint32_t>(gen.range(0, 0xffffffff));
    if (gen.chance(50)) options.tint = static_cast<std::uint32_t>(gen.range(0, 0xffffffff));
    const auto spec = resolveProcessing(options, gen.awkwardDouble());
    EXPECT_GE(spec.resizeWidth, 0);
    EXPECT_LE(spec.resizeWidth, 65535);
    EXPECT_GE(spec.blurRadius, 0);
    EXPECT_LE(spec.blurRadius, kMaxBlurRadius);
    // A positive resize never collapses to "none".
    EXPECT_EQ(spec.resizeWidth > 0, std::isfinite(options.resize) && options.resize > 0);
    for (const auto& colour : {spec.monochrome, spec.tint}) {
      if (colour) EXPECT_NE(*colour >> 24, 0U);
    }
  });
}

TEST(Property, ProcessingKeepsPixelsPremultipliedAndSizesPredictable) {
  forAll([](Gen& gen) {
    const auto image = arbitraryImage(gen);
    const auto spec = arbitrarySpec(gen);
    const auto out = processImage(image, processorKey(spec));
    if (spec.empty()) {
      EXPECT_FALSE(out.has_value());  // "" is not a key
      return;
    }
    ASSERT_TRUE(out.has_value());
    ASSERT_EQ(out->pixels.size(), static_cast<std::size_t>(out->width * out->height * 4));
    EXPECT_TRUE(premultiplied(*out));
    if (spec.resizeWidth > 0 && spec.resizeWidth < image.width) {
      EXPECT_EQ(out->width, spec.resizeWidth);
      const auto expectedHeight = std::max<std::int64_t>(
          1, (std::int64_t{image.height} * spec.resizeWidth + image.width / 2) / image.width);
      EXPECT_EQ(out->height, expectedHeight);
    } else {
      EXPECT_EQ(out->width, image.width);
      EXPECT_EQ(out->height, image.height);
    }
  });
}

TEST(Property, ColourStagesNeverTouchAlpha) {
  forAll([](Gen& gen) {
    const auto image = arbitraryImage(gen, 12);
    for (const auto stage : {&monochrome, &tint}) {
      auto out = image;
      stage(out, static_cast<std::uint32_t>(gen.range(0, 0xffffffff)));
      for (std::size_t i = 0; i < out.pixels.size(); i += 4) {
        ASSERT_EQ(out.pixels[i + 3], image.pixels[i + 3]);
        if (image.pixels[i + 3] == 0) {
          ASSERT_EQ(out.pixels[i] | out.pixels[i + 1] | out.pixels[i + 2], 0);
        }
      }
    }
  });
}

TEST(Property, ResizeAndBlurKeepAFlatImageFlat) {
  forAll([](Gen& gen) {
    const auto a = static_cast<std::uint8_t>(gen.integer(0, 255));
    const std::array<std::uint8_t, 4> px = {static_cast<std::uint8_t>(gen.integer(0, a)),
                                            static_cast<std::uint8_t>(gen.integer(0, a)),
                                            static_cast<std::uint8_t>(gen.integer(0, a)), a};
    RgbaImage image{.width = gen.integer(1, 40), .height = gen.integer(1, 40), .pixels = {}};
    for (int i = 0; i < image.width * image.height; ++i) {
      image.pixels.insert(image.pixels.end(), px.begin(), px.end());
    }
    ProcessingSpec spec;
    spec.resizeWidth = gen.integer(1, 40);
    spec.blurRadius = gen.integer(0, gen.chance(10) ? kMaxBlurRadius : 20);
    const auto out = applyProcessing(image, spec);
    for (std::size_t i = 0; i < out.pixels.size(); ++i) {
      ASSERT_EQ(out.pixels[i], px[i % 4]) << "at byte " << i;
    }
  });
}

// "Options that give the same pixels give the same spec" (Processing.h):
// an opaque tint replaces every colour channel, so a monochrome before it
// cannot show and must not split the cache.
TEST(Property, AnOpaqueTintHidesMonochromeSoTheSpecDropsIt) {
  forAll([](Gen& gen) {
    ProcessingOptions options;
    options.monochrome = 0x01000000u | static_cast<std::uint32_t>(gen.range(0, 0xfeffffff));
    options.tint = 0xff000000u | static_cast<std::uint32_t>(gen.range(0, 0xffffff));
    auto withoutMonochrome = options;
    withoutMonochrome.monochrome.reset();
    const auto image = arbitraryImage(gen, 8);
    const auto spec = resolveProcessing(options, 1);
    const auto plain = resolveProcessing(withoutMonochrome, 1);
    ASSERT_EQ(applyProcessing(image, spec).pixels, applyProcessing(image, plain).pixels);
    EXPECT_EQ(spec, plain);
  });
}

TEST(Property, ProcessingRejectsBuffersThatDoNotMatchTheirSize) {
  forAll([](Gen& gen) {
    auto image = arbitraryImage(gen, 6);
    switch (gen.integer(0, 3)) {
      case 0:
        image.pixels.pop_back();
        break;
      case 1:
        image.pixels.push_back(0);
        break;
      case 2:
        image.width = -image.width;
        break;
      default:
        image.height = 0;
        break;
    }
    EXPECT_FALSE(processImage(image, "ti1;w=1;b=3;m=ff00ff00;t=80123456").has_value());
  });
}

// --- placeholders ---------------------------------------------------------------

constexpr std::string_view kBase83 =
    "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~";

TEST(Property, BlurhashesDecodeToTheAskedSizeOrNothing) {
  forAll([](Gen& gen) {
    std::string hash;
    if (gen.chance(80)) {
      const int sizeFlag = gen.integer(0, 80);
      hash += kBase83[static_cast<std::size_t>(sizeFlag)];
      const int components = (sizeFlag / 9 + 1) * (sizeFlag % 9 + 1);
      const int length = 4 + 2 * components + (gen.chance(80) ? 0 : gen.integer(-2, 2));
      while (static_cast<int>(hash.size()) < length) {
        hash += kBase83[static_cast<std::size_t>(gen.integer(0, 82))];
      }
      if (gen.chance(5) && !hash.empty())
        hash[static_cast<std::size_t>(gen.integer(0, static_cast<int>(hash.size()) - 1))] = '!';
    } else {
      hash = gen.bytes(20);
    }
    const int width = gen.chance(90) ? gen.integer(1, 16) : gen.integer(-2, 130);
    const int height = gen.chance(90) ? gen.integer(1, 16) : gen.integer(-2, 130);
    const auto image = decodeBlurhash(hash, width, height);
    if (width < 1 || width > 128 || height < 1 || height > 128) {
      EXPECT_FALSE(image.has_value());
    }
    if (image) {
      EXPECT_EQ(image->width, width);
      EXPECT_EQ(image->height, height);
      ASSERT_EQ(image->pixels.size(), static_cast<std::size_t>(width * height * 4));
      for (std::size_t i = 3; i < image->pixels.size(); i += 4) {
        ASSERT_EQ(image->pixels[i], 255);
      }
    }
  });
}

TEST(Property, ThumbhashesDecodeWithin32PixelsOrNothing) {
  forAll(
      [](Gen& gen) {
        static constexpr std::string_view kBase64 =
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        std::string hash = gen.chance(90) ? gen.text(kBase64, 40) : gen.bytes(40);
        if (gen.chance(20)) hash += gen.chance(50) ? "=" : "==";
        const auto image = decodeThumbhash(hash);
        if (image) {
          EXPECT_GE(std::min(image->width, image->height), 1);
          EXPECT_EQ(std::max(image->width, image->height), 32);
          ASSERT_EQ(image->pixels.size(),
                    static_cast<std::size_t>(image->width * image->height * 4));
          auto premultipliedImage = *image;
          premultiplyAlpha(premultipliedImage);
          EXPECT_TRUE(premultiplied(premultipliedImage));
          EXPECT_EQ(decodePlaceholder("", hash)->pixels, premultipliedImage.pixels);
        }
      },
      caseCount() * 5);
}

// --- progress -------------------------------------------------------------------

TEST(Property, ProgressIsMonotonicCompleteAndNeverSkipsAPercent) {
  forAll([](Gen& gen) {
    const std::int64_t total = gen.chance(20)
                                   ? gen.integer(-1, 0)
                                   : gen.range(1, gen.chance(50) ? 300 : (std::int64_t{1} << 40));
    ProgressThrottle throttle;
    std::int64_t lastPercent = -1;
    std::int64_t lastBytes = -1;
    int completions = 0;
    int reports = 0;
    std::int64_t completed = 0;
    const int steps = gen.integer(1, 300);
    for (int i = 0; i < steps; ++i) {
      if (gen.chance(5)) {
        completed = gen.range(-2, 3);  // a retry starts over
      } else {
        const std::int64_t span = total > 0 ? total / 20 + 2 : 200000;
        completed += gen.range(0, span);
      }
      const bool reported = throttle.shouldReport(completed, total);
      if (total > 0) {
        const std::int64_t percent = completed < 0        ? -1
                                     : completed >= total ? 100
                                                          : completed * 100 / total;
        // Reported exactly when it is news: a higher percent, or completion
        // not yet reported.
        const bool news = completed >= total ? completions == 0 : percent > lastPercent;
        EXPECT_EQ(reported, completed >= 0 && news) << completed << "/" << total;
        if (reported) {
          lastPercent = percent;
          completions += completed >= total ? 1 : 0;
        }
      } else {
        const bool news =
            completed >= 0 &&
            (lastBytes < 0 || completed - lastBytes >= ProgressThrottle::kUnknownTotalStepBytes);
        EXPECT_EQ(reported, news) << completed;
        if (reported) lastBytes = completed;
      }
      reports += reported ? 1 : 0;
    }
    if (total > 0) {
      EXPECT_LE(reports, 101);
      // A success always ends at 100%, exactly once.
      EXPECT_EQ(throttle.finish(total), completions == 0);
      EXPECT_FALSE(throttle.finish(total));
      EXPECT_FALSE(throttle.shouldReport(total, total));
    } else {
      EXPECT_FALSE(throttle.finish(total));
    }
  });
}

// --- view lifecycle -------------------------------------------------------------

// A model of one view as both platforms drive it: a transaction calls
// `reload` and then `applyPlaceholder`, adapters call back with any token
// (stale ones included), and placeholder decodes finish late. After every
// step it checks the lifecycle's promises against what JS saw and what is
// on screen.
class ViewModel {
 public:
  enum class Screen { Blank, Placeholder, Image };

  explicit ViewModel(Gen& gen) : gen_(gen) {}

  // One random step; false once the view is dropped.
  bool step() {
    switch (gen_.integer(0, 9)) {
      case 0:
      case 1:
        transaction();
        break;
      case 2:
      case 3:
        callback();
        break;
      case 4:
        finishDecode();
        break;
      case 5:
        changeProps();
        break;
      case 6:
        retry();
        break;
      case 7:
        upgrade();
        break;
      case 8:
        if (gen_.chance(15)) {
          trace("recycle");
          perform(lifecycle_.recycle(), /*expectEvents=*/false);
          jsOpen_ = false;
          handles_ = 0;
          retryCredit_ = false;
        }
        break;
      default:
        if (gen_.chance(5)) {
          trace("drop");
          perform(lifecycle_.drop(), /*expectEvents=*/false);
          EXPECT_EQ(handles_, 0) << log_.str();
          return false;
        }
        break;
    }
    checkInvariants();
    return !::testing::Test::HasFailure();
  }

 private:
  void trace(const std::string& what) { log_ << what << "\n"; }

  void transaction() {
    const bool keyChanged = gen_.chance(30);
    const bool valid = gen_.chance(85);
    const bool synchronous = gen_.chance(25);
    trace("transaction key=" + std::to_string(keyChanged) + " valid=" + std::to_string(valid) +
          " sync=" + std::to_string(synchronous));
    placeholderRequests_ = 0;
    retryCredit_ = false;
    perform(lifecycle_.reload(keyChanged, screen_ == Screen::Image, valid, props_));
    // A memory-cache hit (or an early error) calls back inside StartLoad.
    if (synchronous && lifecycle_.inFlight != 0) {
      const auto token = lifecycle_.inFlight;
      if (gen_.chance(70)) {
        perform(lifecycle_.loadSucceeded(token));
      } else {
        perform(lifecycle_.loadFailed(token, props_, LoadErrorCode::Decode, true));
      }
      handles_ -= 1;
      syncFailure_ = lifecycle_.showingState() == Showing::Failed;
    } else {
      syncFailure_ = false;
    }
    perform(lifecycle_.applyPlaceholder(props_));
    // One transaction asks for its placeholder once (a load that fails
    // inside StartLoad is the documented re-entrant exception).
    if (!syncFailure_) {
      EXPECT_LE(placeholderRequests_, 1) << log_.str();
    }
  }

  void callback() {
    if (tokens_.empty()) return;
    const auto token = gen_.pick(tokens_);
    const bool live = lifecycle_.isInFlight(token);
    const bool liveUpgrade = lifecycle_.isUpgrading(token);
    const ViewLifecycle before = lifecycle_;
    bool consumed = false;  // the callback ended the adapter's load
    switch (gen_.integer(0, 3)) {
      case 0: {
        trace("succeeded " + std::to_string(token));
        const auto effects = lifecycle_.loadSucceeded(token);
        EXPECT_EQ(effects.empty(), !live) << log_.str();
        consumed = live;
        perform(effects);
        break;
      }
      case 1: {
        const auto code = static_cast<LoadErrorCode>(gen_.integer(0, 5));
        const bool remote = gen_.chance(70);
        trace("failed " + std::to_string(token));
        const auto effects = lifecycle_.loadFailed(token, props_, code, remote);
        EXPECT_EQ(effects.empty(), !live) << log_.str();
        if (live) retryCredit_ = code == LoadErrorCode::Network && remote;
        consumed = live;
        perform(effects);
        break;
      }
      case 2:
        trace("upgrade succeeded " + std::to_string(token));
        EXPECT_EQ(lifecycle_.upgradeSucceeded(token), liveUpgrade) << log_.str();
        if (liveUpgrade) screen_ = Screen::Image;
        consumed = liveUpgrade;
        break;
      default:
        trace("upgrade failed " + std::to_string(token));
        lifecycle_.upgradeFailed(token);
        consumed = liveUpgrade;
        break;
    }
    if (consumed) {
      handles_ -= 1;
    } else {
      // A stale callback changes nothing.
      EXPECT_EQ(lifecycle_.showing, before.showing);
      EXPECT_EQ(lifecycle_.inFlight, before.inFlight);
      EXPECT_EQ(lifecycle_.upgrading, before.upgrading);
      EXPECT_EQ(lifecycle_.retryable, before.retryable);
    }
  }

  void finishDecode() {
    if (decodes_.empty()) return;
    const auto index =
        static_cast<std::size_t>(gen_.integer(0, static_cast<int>(decodes_.size()) - 1));
    const auto generation = decodes_[index];
    decodes_.erase(decodes_.begin() + static_cast<std::ptrdiff_t>(index));
    trace("decoded " + std::to_string(generation));
    if (lifecycle_.placeholderDecoded(generation, props_)) {
      // A placeholder never replaces an image.
      const auto showing = lifecycle_.showingState();
      EXPECT_TRUE(showing == Showing::NoImage ||
                  (showing == Showing::Failed && props_.showPlaceholderOnFailure))
          << log_.str();
      screen_ = Screen::Placeholder;
    }
  }

  void changeProps() {
    const auto old = props_;
    props_.placeholder = static_cast<PlaceholderKind>(gen_.integer(0, 2));
    props_.showPlaceholderOnFailure = gen_.chance(50);
    trace("props placeholder=" + std::to_string(static_cast<int>(props_.placeholder)) +
          " keep=" + std::to_string(props_.showPlaceholderOnFailure));
    if (props_.placeholder != old.placeholder) {
      perform(lifecycle_.applyPlaceholder(props_));
    } else if (props_.showPlaceholderOnFailure != old.showPlaceholderOnFailure) {
      perform(lifecycle_.showPlaceholderOnFailureChanged(props_));
    }
  }

  void retry() {
    trace("retry");
    const auto effects = lifecycle_.retry(props_);
    // At most once per retryable failure, and always when one is owed.
    EXPECT_EQ(!effects.empty(), retryCredit_) << log_.str();
    retryCredit_ = false;
    perform(effects);
  }

  void upgrade() {
    const auto showing = lifecycle_.showingState();
    const bool allowed =
        showing == Showing::LoadedImage && lifecycle_.inFlight == 0 && lifecycle_.upgrading == 0;
    const auto token = lifecycle_.startUpgrade();
    trace("upgrade -> " + std::to_string(token));
    EXPECT_EQ(token != 0, allowed) << log_.str();
    if (token != 0) {
      EXPECT_GT(token, lastToken_);
      lastToken_ = token;
      tokens_.push_back(token);
      handles_ += 1;
    }
  }

  void perform(const LifecycleEffects& effects, bool expectEvents = true) {
    using Kind = LifecycleEffect::Kind;
    int starts = 0;
    for (std::size_t i = 0; i < effects.size(); ++i) {
      const auto& effect = effects[i];
      switch (effect.kind) {
        case Kind::CancelLoad:
          EXPECT_GT(handles_, 0) << "cancel with no load\n" << log_.str();
          handles_ -= 1;
          break;
        case Kind::ClearImage:
          screen_ = Screen::Blank;
          break;
        case Kind::EmitCancelled:
          EXPECT_TRUE(jsOpen_) << "cancelled with no start\n" << log_.str();
          jsOpen_ = false;
          break;
        case Kind::EmitCompleted:
          EXPECT_TRUE(jsOpen_ || invalidPending_) << "completed with no start\n" << log_.str();
          jsOpen_ = false;
          invalidPending_ = false;
          break;
        case Kind::DeliverInvalidRequest:
          EXPECT_FALSE(jsOpen_) << log_.str();
          invalidPending_ = true;
          break;
        case Kind::StartLoad:
          // Last, once, with a fresh token, and only after the previous load
          // was closed for JS.
          EXPECT_EQ(i + 1, effects.size()) << log_.str();
          EXPECT_FALSE(jsOpen_) << "start while another is open\n" << log_.str();
          EXPECT_GT(effect.value, lastToken_) << log_.str();
          lastToken_ = effect.value;
          tokens_.push_back(effect.value);
          jsOpen_ = true;
          handles_ += 1;
          ++starts;
          break;
        case Kind::DeliverSuccess:
          EXPECT_TRUE(jsOpen_) << log_.str();
          ASSERT_LT(i + 1, effects.size());
          EXPECT_EQ(effects[i + 1].kind, Kind::EmitCompleted);
          screen_ = Screen::Image;
          break;
        case Kind::DeliverFailure:
          EXPECT_TRUE(jsOpen_) << log_.str();
          break;
        case Kind::ShowCachedPlaceholder:
          ++placeholderRequests_;
          screen_ = gen_.chance(50) ? Screen::Placeholder : Screen::Blank;
          break;
        case Kind::DecodePlaceholder:
          ++placeholderRequests_;
          decodes_.push_back(effect.value);
          break;
      }
      if (!expectEvents) {
        EXPECT_TRUE(effect.kind == Kind::CancelLoad || effect.kind == Kind::ClearImage);
      }
    }
    EXPECT_LE(starts, 1);
  }

  void checkInvariants() {
    const auto& l = lifecycle_;
    const auto showing = l.showingState();
    EXPECT_FALSE(l.inFlight != 0 && l.upgrading != 0) << log_.str();
    EXPECT_TRUE(l.retryable == 0 || showing == Showing::Failed) << log_.str();
    if (showing == Showing::Failed) {
      EXPECT_EQ(l.inFlight, 0) << log_.str();
      EXPECT_EQ(l.upgrading, 0) << log_.str();
    }
    // JS has an open load exactly while one is in flight; no handle leaks.
    EXPECT_EQ(jsOpen_, l.inFlight != 0) << log_.str();
    EXPECT_EQ(handles_, (l.inFlight != 0 ? 1 : 0) + (l.upgrading != 0 ? 1 : 0)) << log_.str();
    // What is on screen matches what the lifecycle thinks it shows.
    if (showing == Showing::LoadedImage || showing == Showing::PreviousImage) {
      EXPECT_EQ(screen_, Screen::Image) << log_.str();
    } else {
      EXPECT_NE(screen_, Screen::Image) << log_.str();
    }
    if (showing == Showing::Failed && !props_.showPlaceholderOnFailure) {
      EXPECT_EQ(screen_, Screen::Blank) << log_.str();
    }
  }

  Gen& gen_;
  ViewLifecycle lifecycle_;
  LifecycleProps props_;
  Screen screen_ = Screen::Blank;
  bool jsOpen_ = false;
  bool invalidPending_ = false;
  bool retryCredit_ = false;
  bool syncFailure_ = false;
  int handles_ = 0;
  int placeholderRequests_ = 0;
  std::int64_t lastToken_ = 0;
  std::vector<std::int64_t> tokens_;
  std::vector<std::int64_t> decodes_;
  std::ostringstream log_;
};

TEST(Property, TheViewLifecycleKeepsItsPromisesUnderAnySchedule) {
  forAll([](Gen& gen) {
    ViewModel view(gen);
    const int steps = gen.integer(1, 80);
    for (int i = 0; i < steps && view.step(); ++i) {
    }
  });
}

}  // namespace
}  // namespace turboimage
