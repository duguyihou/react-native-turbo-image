#!/usr/bin/env bash
# Builds TINuke and TINukeUI xcframeworks (Nuke and NukeUI, renamed) from
# the pinned Nuke tag.
# Nuke stopped publishing to CocoaPods trunk after 9.5, so we vendor it;
# Package.swift links the same xcframeworks (RFC rule 6).
#
# Usage: scripts/build-nuke-xcframework.sh [nuke-tag]
# Output: packages/react-native-turbo-image/ios/vendor/{TINuke,TINukeUI}.xcframework
# and LICENSE-Nuke
# (gitignored; built in CI and before publish).

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
v2_root="$(cd "${script_dir}/.." && pwd)"
# shellcheck source=./native-versions.env source-path=SCRIPTDIR
source "${script_dir}/native-versions.env"

nuke_tag="${1:-${NUKE_VERSION}}"
out_dir="${v2_root}/packages/react-native-turbo-image/ios/vendor"
work_dir="${v2_root}/tmp/nuke-xcframework"

rm -rf "${work_dir}"
# Also any xcframework left from before the rename, which `files` would pack.
rm -rf "${out_dir}"/*.xcframework
mkdir -p "${work_dir}" "${out_dir}"

git clone --quiet --depth 1 --branch "${nuke_tag}" \
  https://github.com/kean/Nuke.git "${work_dir}/src"

# The vendored binaries ship inside the npm package, so the pinned tag must
# still be the commit that was reviewed. A tag passed on the command line
# (trying another Nuke) has no recorded commit and is not checked.
if [ "${nuke_tag}" = "${NUKE_VERSION}" ]; then
  nuke_commit="$(git -C "${work_dir}/src" rev-parse HEAD)"
  if [ "${nuke_commit}" != "${NUKE_COMMIT}" ]; then
    echo "Nuke ${nuke_tag} is ${nuke_commit}, expected ${NUKE_COMMIT} (native-versions.env)." >&2
    exit 1
  fi
fi

# Rename the modules to TINuke and TINukeUI. An app may link Nuke itself
# (SwiftPM), statically into the executable that TurboImage's pod is also
# linked into; under the public name, TurboImage then bound to both copies
# at once and crashed at launch. Swift mangles symbols by module name, so
# private names share none. Bundle IDs change too, as two bundles with one
# ID fail App Store validation. Each edit must match exactly as often as on
# 14.0.0, so a tag that moves things fails here rather than half-renamed.
rename() { # <expected count> <perl substitution> <files...>
  local expected="$1" substitution="$2" count
  shift 2
  count="$(perl -0 -i -pe "\$n += ${substitution}; END { print STDERR \$n + 0 }" "$@" 2>&1 >/dev/null)"
  if [[ "${count}" != "${expected}" ]]; then
    echo "FAIL: ${substitution} matched ${count} times, expected ${expected}" >&2
    exit 1
  fi
}
project="${work_dir}/src/Nuke.xcodeproj/project.pbxproj"
rename 2 's/PRODUCT_BUNDLE_IDENTIFIER = com\.github\.kean\.nuke;\n(\s*)PRODUCT_NAME = Nuke;/PRODUCT_BUNDLE_IDENTIFIER = com.turboimage.nuke;\n$1PRODUCT_NAME = TINuke;/g' "${project}"
rename 2 's/PRODUCT_BUNDLE_IDENTIFIER = com\.github\.kean\.nukeui;\n(\s*)PRODUCT_NAME = "\$\(TARGET_NAME\)";/PRODUCT_BUNDLE_IDENTIFIER = com.turboimage.nukeui;\n$1PRODUCT_NAME = TINukeUI;/g' "${project}"
rename 2 's/path = (Nuke|NukeUI)\.framework; sourceTree = BUILT_PRODUCTS_DIR;/path = TI$1.framework; sourceTree = BUILT_PRODUCTS_DIR;/g' "${project}"
# NukeUI's imports (one `@_exported`), and Nuke's one module-qualified call.
# Strings naming Nuke (cache and log names) stay; TurboImage names its own.
nukeui_sources=()
while IFS= read -r source; do
  nukeui_sources+=("${source}")
done < <(grep -rl --include='*.swift' -E '^(@_exported )?import Nuke$' "${work_dir}/src/Sources/NukeUI")
rename 16 's/^(\@_exported )?import Nuke$/$1import TINuke/mg' "${nukeui_sources[@]}"
rename 1 's/\bNuke\.makeThumbnail\(/TINuke.makeThumbnail(/g' "${work_dir}/src/Sources/Nuke/ImageRequest.swift"

# Device and simulator slices for each podspec platform.
# TODO: add visionOS once the library targets it.
destinations=(
  "generic/platform=iOS"
  "generic/platform=iOS Simulator"
)
# The NukeUI scheme builds Nuke too, and SKIP_INSTALL=NO installs both
# into each archive.
archives=()
for destination in "${destinations[@]}"; do
  archive="${work_dir}/${destination//[^A-Za-z]/_}.xcarchive"
  xcodebuild archive \
    -project "${work_dir}/src/Nuke.xcodeproj" \
    -scheme NukeUI \
    -configuration Release \
    -destination "${destination}" \
    -archivePath "${archive}" \
    SKIP_INSTALL=NO \
    BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
    -quiet
  archives+=("${archive}")
done

# dSYMs for device slices only, so shipped crashes can be symbolicated.
# Simulator dSYMs would roughly double the tarball for no shipped benefit.
for framework in TINuke TINukeUI; do
  create_args=()
  for archive in "${archives[@]}"; do
    create_args+=(-framework "${archive}/Products/Library/Frameworks/${framework}.framework")
    case "${archive}" in
      *Simulator*) ;;
      *) create_args+=(-debug-symbols "${archive}/dSYMs/${framework}.framework.dSYM") ;;
    esac
  done
  rm -rf "${out_dir}/${framework}.xcframework"
  xcodebuild -create-xcframework "${create_args[@]}" -output "${out_dir}/${framework}.xcframework"
done

# Nothing may still be mangled under the public module names (`4Nuke`,
# `6NukeUI` in Swift's mangling), or an app's own Nuke can clash again.
for binary in "${out_dir}"/TINuke*.xcframework/*/TINuke*.framework/TINuke*; do
  # shellcheck disable=SC2016 # a literal $ in the mangled prefix
  leaked="$(nm -U "${binary}" | grep -cE '\$s(4Nuke|6NukeUI)[0-9A-Z]' || true)"
  if [[ "${leaked}" != "0" ]]; then
    echo "FAIL: ${binary} defines ${leaked} symbols under the public Nuke module names" >&2
    exit 1
  fi
done

# Nuke is MIT, so its notice ships beside the binaries; taken from the tag
# just built so it can never describe another version.
cp "${work_dir}/src/LICENSE" "${out_dir}/LICENSE-Nuke"
echo "${nuke_tag}" > "${out_dir}/Nuke.version"
echo "Built TINuke and TINukeUI (Nuke ${nuke_tag}) → ${out_dir}"
