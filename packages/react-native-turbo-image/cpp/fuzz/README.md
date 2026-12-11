# Core fuzzers

libFuzzer targets for the core functions that parse app data:

- `PlaceholderFuzzer`: `decodeBlurhash`, `decodeThumbhash`, `decodePlaceholder`.
- `RequestFuzzer`: `canonicalCacheKey`, `sameOrigin`, `isRemoteSource`, `memoryCacheKeyCandidates`, `parseCachePolicy`, `resolveRequest`.

Each target runs under ASan and UBSan and also checks the invariants its header promises. The input format is described at the top of each file. `corpus/<name>/` holds the seeds, which are plain text.

CI's `C++ core fuzzers` job runs each target for 60 s on every pull request.

## Run locally

This needs a Clang that ships libFuzzer. Apple Clang doesn't, so on macOS use Homebrew's `llvm`:

```sh
cd packages/react-native-turbo-image
cmake -S cpp -B build/fuzz -DCMAKE_CXX_COMPILER="$(brew --prefix llvm)/bin/clang++" \
  -DCMAKE_BUILD_TYPE=Debug -DTURBOIMAGE_BUILD_FUZZERS=ON -DTURBOIMAGE_SANITIZE=ON
cmake --build build/fuzz -j
mkdir -p ../../tmp/fuzz/placeholder
build/fuzz/PlaceholderFuzzer -max_total_time=300 -artifact_prefix=../../tmp/fuzz/ \
  ../../tmp/fuzz/placeholder cpp/fuzz/corpus/placeholder
```

libFuzzer writes the inputs it discovers to the first directory, so keep that directory under `tmp/` and the committed seeds stay small. To replay a crash, pass the crash file as the only argument. Once it's fixed, add the input to the matching test in `cpp/tests/` as a regression case.
