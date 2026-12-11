// libFuzzer target for the request parsing in ImageRequest.h. URIs, cache
// keys and headers are app data, often from a server, and `sameOrigin`
// decides whether a placeholder gets the source's headers, so a wrong answer
// leaks credentials to another host. The checks below are the documented
// invariants the property tests also hold (PropertyTest.cpp), here driven by
// coverage instead of random generation.
//
// Input: newline-separated fields, so a seed in corpus/request/ is readable:
//
//   uri
//   other uri (for sameOrigin)
//   cacheKey (empty line: none)
//   cache policy, in its JS spelling
//   header name
//   header value
//   ...more name/value pairs

#include <turboimage/ImageRequest.h>

#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <set>
#include <string>
#include <string_view>
#include <vector>

namespace {

void require(bool holds) {
  if (!holds) std::abort();
}

std::vector<std::string_view> splitLines(std::string_view input) {
  std::vector<std::string_view> lines;
  while (true) {
    const auto newline = input.find('\n');
    lines.push_back(input.substr(0, newline));
    if (newline == std::string_view::npos) return lines;
    input.remove_prefix(newline + 1);
  }
}

}  // namespace

extern "C" int LLVMFuzzerTestOneInput(const std::uint8_t* data, std::size_t size) {
  const auto lines = splitLines({reinterpret_cast<const char*>(data), size});
  const auto field = [&](std::size_t i) {
    return i < lines.size() ? lines[i] : std::string_view{};
  };
  const auto uri = field(0);
  const auto other = field(1);

  // Canonicalising is idempotent and keeps the origin.
  const auto canonical = turboimage::canonicalCacheKey(uri);
  require(turboimage::canonicalCacheKey(canonical) == canonical);
  require(turboimage::sameOrigin(uri, other) == turboimage::sameOrigin(other, uri));
  require(turboimage::sameOrigin(uri, uri) == turboimage::sameOrigin(uri, canonical));
  (void)turboimage::isRemoteSource(uri);

  const auto candidates = turboimage::memoryCacheKeyCandidates(field(2));
  require(std::set<std::string>(candidates.begin(), candidates.end()).size() == candidates.size());
  require(candidates.empty() == field(2).empty());

  turboimage::ImageRequest request;
  request.uri = std::string(uri);
  if (!field(2).empty()) request.cacheKey = std::string(field(2));
  request.cachePolicy =
      turboimage::parseCachePolicy(field(3)).value_or(turboimage::CachePolicy::Default);
  for (std::size_t i = 4; i + 1 < lines.size(); i += 2) {
    request.headers.push_back({std::string(lines[i]), std::string(lines[i + 1])});
  }
  // The first byte, if any, picks the purpose and allowDownscaling, so both
  // branches of each are reached without a field of their own.
  const bool flag = size > 0 && (data[0] & 1);
  request.allowDownscaling = flag;
  const auto purpose =
      flag ? turboimage::RequestPurpose::Prefetch : turboimage::RequestPurpose::Display;

  const auto result = turboimage::resolveRequest(request, purpose);
  require(result.ok() == (result.error == turboimage::RequestError::None));
  if (result.ok()) {
    // Headers are validated, never dropped or rewritten.
    require(result.request->headers == request.headers);
    // A header that reached a loader carries no line break or NUL.
    for (const auto& header : result.request->headers) {
      require(header.value.find_first_of(std::string_view("\r\n\0", 3)) == std::string::npos);
    }
  }
  return 0;
}
