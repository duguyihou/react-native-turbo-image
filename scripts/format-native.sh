#!/usr/bin/env bash
# Formats the native sources: C, C++ and Objective-C(++) with clang-format
# (style in .clang-format), Swift with Xcode's `swift format` (its default
# style), Kotlin with ktlint (style in .editorconfig). oxfmt covers JS, TS
# and JSON.
#
# Usage: scripts/format-native.sh [--check]
#   --check   change nothing; exit 1 listing every file that would change.
#
# Only tracked files, so Pods, vendored frameworks and build output are
# never touched.

set -euo pipefail

# Formatters change their output between versions, so CI and every machine
# must run the same ones. clang-format is pinned here (CI installs it from
# PyPI); `swift format` comes with the Xcode that CI pins (XCODE_VERSION);
# ktlint is fetched below at this version and these exact bytes. The
# release publishes no checksum, so the hash is of the asset as first
# downloaded (2026-11-29).
clang_format_version=23.1.4
ktlint_version=1.8.0
ktlint_sha256=a3fd620207d5c40da6ca789b95e7f823c54e854b7fade7f613e91096a3706d75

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

# ktlint is a self-running jar (it needs `java`), kept in the gitignored
# tmp/ and downloaded once; a file whose hash differs is never run.
ktlint="${repo_root}/tmp/ktlint/ktlint-${ktlint_version}"
if [[ ! -f "${ktlint}" ]]; then
  mkdir -p "$(dirname "${ktlint}")"
  curl -fsSL -o "${ktlint}.part" \
    "https://github.com/ktlint/ktlint/releases/download/${ktlint_version}/ktlint"
  mv "${ktlint}.part" "${ktlint}"
fi
actual_sha256="$(shasum -a 256 "${ktlint}" | cut -d' ' -f1)"
if [[ "${actual_sha256}" != "${ktlint_sha256}" ]]; then
  echo "FAIL: ${ktlint} has SHA-256 ${actual_sha256}, expected ${ktlint_sha256}; delete it to download again" >&2
  exit 1
fi
chmod +x "${ktlint}"

c_files=()
while IFS= read -r file; do c_files+=("${file}"); done < <(git ls-files '*.c' '*.cc' '*.cpp' '*.h' '*.hpp' '*.m' '*.mm')
swift_files=()
while IFS= read -r file; do swift_files+=("${file}"); done < <(git ls-files '*.swift')
kotlin_files=()
while IFS= read -r file; do kotlin_files+=("${file}"); done < <(git ls-files '*.kt' '*.kts')

counts="${#c_files[@]} C-family, ${#swift_files[@]} Swift, ${#kotlin_files[@]} Kotlin files"

if [[ "${check}" == false ]]; then
  clang-format -i "${c_files[@]}"
  swift format --in-place "${swift_files[@]}"
  # Fails, listing them, on findings ktlint cannot fix by itself.
  "${ktlint}" --format --relative "${kotlin_files[@]}"
  echo "formatted ${counts}"
  exit 0
fi

# clang-format and `swift format` print their formatting of a file; any
# difference from the file is a failure.
unformatted=()
for file in "${c_files[@]}"; do
  cmp -s "${file}" <(clang-format "${file}") || unformatted+=("${file}")
done
for file in "${swift_files[@]}"; do
  cmp -s "${file}" <(swift format "${file}") || unformatted+=("${file}")
done
# ktlint checks rather than prints, so its findings (`path:line:col: …`)
# name the files. A failure that names none (a crash) is reported whole.
kotlin_report="$("${ktlint}" --relative "${kotlin_files[@]}" 2>&1)" && kotlin_status=0 || kotlin_status=$?
if ((kotlin_status != 0)); then
  flagged="$(grep -oE '^[^:]+\.kts?:[0-9]+' <<< "${kotlin_report}" | cut -d: -f1 | sort -u || true)"
  if [[ -z "${flagged}" ]]; then
    echo "FAIL: ktlint exited ${kotlin_status}:" >&2
    echo "${kotlin_report}" >&2
    exit 1
  fi
  while IFS= read -r file; do unformatted+=("${file}"); done <<< "${flagged}"
fi

if ((${#unformatted[@]} > 0)); then
  echo "FAIL: ${#unformatted[@]} file(s) not formatted; run \`bun run format:native\`:" >&2
  printf '  %s\n' "${unformatted[@]}" >&2
  exit 1
fi
echo "native format: ok (${counts})"
