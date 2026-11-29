#!/usr/bin/env bash
# Formats the native sources: C, C++ and Objective-C(++) with clang-format
# (style in .clang-format), Swift with Xcode's `swift format` (its default
# style). oxfmt covers JS, TS and JSON; Kotlin has no formatter yet.
# TODO: add Kotlin (ktlint) once it is pinned somewhere CI can install it.
#
# Usage: scripts/format-native.sh [--check]
#   --check   change nothing; exit 1 listing every file that would change.
#
# Only tracked files, so Pods, vendored frameworks and build output are
# never touched.

set -euo pipefail

# Formatters change their output between versions, so CI and every machine
# must run the same ones. clang-format is pinned here (CI installs it from
# PyPI); `swift format` comes with the Xcode that CI pins (XCODE_VERSION).
clang_format_version=23.1.4

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/.." && pwd)"
cd "${repo_root}"

check=false
case "${1:-}" in
  "") ;;
  --check) check=true ;;
  *)
    echo "usage: $0 [--check]" >&2
    exit 2
    ;;
esac

installed="$(clang-format --version 2> /dev/null || true)"
if [[ "${installed}" != *"clang-format version ${clang_format_version}"* ]]; then
  echo "FAIL: need clang-format ${clang_format_version}, found: ${installed:-none}" >&2
  echo "      pip install clang-format==${clang_format_version}" >&2
  exit 1
fi

c_files=()
while IFS= read -r file; do c_files+=("${file}"); done < <(git ls-files '*.c' '*.cc' '*.cpp' '*.h' '*.hpp' '*.m' '*.mm')
swift_files=()
while IFS= read -r file; do swift_files+=("${file}"); done < <(git ls-files '*.swift')

if [[ "${check}" == false ]]; then
  clang-format -i "${c_files[@]}"
  swift format --in-place "${swift_files[@]}"
  echo "formatted ${#c_files[@]} C-family and ${#swift_files[@]} Swift files"
  exit 0
fi

# Each tool prints its formatting of a file; any difference from the file
# is a failure. One loop for both, so the two report alike.
unformatted=()
for file in "${c_files[@]}"; do
  cmp -s "${file}" <(clang-format "${file}") || unformatted+=("${file}")
done
for file in "${swift_files[@]}"; do
  cmp -s "${file}" <(swift format "${file}") || unformatted+=("${file}")
done

if ((${#unformatted[@]} > 0)); then
  echo "FAIL: ${#unformatted[@]} file(s) not formatted; run \`bun run format:native\`:" >&2
  printf '  %s\n' "${unformatted[@]}" >&2
  exit 1
fi
echo "native format: ok (${#c_files[@]} C-family, ${#swift_files[@]} Swift files)"
