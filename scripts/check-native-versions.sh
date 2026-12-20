#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
#
# Checks every manifest pins the versions in native-versions.env
# (RFC rules 6 and 7), and that the apps and tests use the fixture server's
# port. Runs first in CI so a partial bump fails fast.
#
# Usage: scripts/check-native-versions.sh
# Exit: 1 on any mismatch.

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
v2_root="$(cd "${script_dir}/.." && pwd)"
pkg="${v2_root}/packages/react-native-turbo-image"
source "${script_dir}/native-versions.env"

failures=0

# expect <file> <fixed-string> <description>
expect() {
  local file="$1" needle="$2" what="$3"
  if grep -qF -- "${needle}" "${file}"; then
    echo "ok   ${what}"
  else
    echo "FAIL ${what}: expected '${needle}' in ${file#"${v2_root}"/}"
    failures=$((failures + 1))
  fi
}

expect "${pkg}/android/build.gradle" "def coilVersion = \"${COIL_VERSION}\"" "build.gradle Coil ${COIL_VERSION}"
expect "${pkg}/android/build.gradle" "def apng4AndroidVersion = \"${APNG4ANDROID_VERSION}\"" "build.gradle APNG4Android ${APNG4ANDROID_VERSION}"
expect "${pkg}/android/build.gradle" "def androidxTestVersion = \"${ANDROIDX_TEST_VERSION}\"" "build.gradle androidx.test ${ANDROIDX_TEST_VERSION}"
expect "${pkg}/android/build.gradle" "def androidxTestJunitVersion = \"${ANDROIDX_TEST_JUNIT_VERSION}\"" "build.gradle androidx.test.ext:junit ${ANDROIDX_TEST_JUNIT_VERSION}"
expect "${pkg}/android/build.gradle" "def junitVersion = \"${JUNIT_VERSION}\"" "build.gradle JUnit ${JUNIT_VERSION}"
expect "${pkg}/android/build.gradle" "kotlinVersion    : \"${KOTLIN_VERSION}\"" "build.gradle default Kotlin ${KOTLIN_VERSION}"
expect "${pkg}/android/build.gradle" "def minimumReactNative = \"${MIN_REACT_NATIVE_VERSION}\"" "build.gradle minimum React Native ${MIN_REACT_NATIVE_VERSION}"
expect "${pkg}/TurboImage.podspec" "minimum_react_native = \"${MIN_REACT_NATIVE_VERSION}\"" "podspec minimum React Native ${MIN_REACT_NATIVE_VERSION}"
expect "${pkg}/android/build.gradle" "ndkVersion       : \"${ANDROID_NDK_VERSION}\"" "build.gradle default NDK ${ANDROID_NDK_VERSION}"
expect "${pkg}/cpp/CMakeLists.txt" "googletest/archive/refs/tags/v${GOOGLETEST_VERSION}.tar.gz" "CMake GoogleTest ${GOOGLETEST_VERSION}"
expect "${v2_root}/apps/example/package.json" "\"react-native\": \"${REACT_NATIVE_VERSION}\"" "example react-native ${REACT_NATIVE_VERSION}"
expect "${v2_root}/apps/example/android/build.gradle" "kotlinVersion = \"${KOTLIN_VERSION}\"" "example Kotlin ${KOTLIN_VERSION}"
expect "${v2_root}/apps/bench/android/build.gradle" "kotlinVersion = \"${KOTLIN_VERSION}\"" "bench Kotlin ${KOTLIN_VERSION}"

# The core reports its own version (in the Android loader's User-Agent),
# so it must move with the package's on every release.
package_version="$(sed -n 's/^  "version": "\(.*\)",$/\1/p' "${pkg}/package.json")"
expect "${pkg}/cpp/src/ImageRequest.cpp" "coreVersion() { return \"${package_version}\"; }" \
  "core version ${package_version} (package.json)"

# Package.swift and the podspec both link the vendored xcframeworks, so
# their build is the one Nuke pin to check, when built locally.
vendored="${pkg}/ios/vendor/Nuke.version"
if [[ -f "${vendored}" ]]; then
  expect "${vendored}" "${NUKE_VERSION}" "vendored TINuke.xcframework ${NUKE_VERSION}"
fi

# The fixture server's port: the apps and the Android adapter tests load
# from it by a fixed address, and a server on another port is not reused
# but simply never reached. fixture-server.sh's default is the reference.
# shellcheck disable=SC2016 # sed matches the literal `${FIXTURE_SERVER_PORT:-...}`.
fixture_port="$(sed -n 's/^fixture_server_port="\${FIXTURE_SERVER_PORT:-\([0-9]*\)}"$/\1/p' "${script_dir}/fixture-server.sh")"
if [[ -z "${fixture_port}" ]]; then
  echo "FAIL fixture-server.sh: no default port found"
  failures=$((failures + 1))
else
  expect "${script_dir}/fixture-server.ts" "port: { type: 'string', default: '${fixture_port}' }" "fixture-server.ts port ${fixture_port}"
  expect "${v2_root}/apps/example/src/fixtures.ts" "const DEFAULT_BASE = 'http://localhost:${fixture_port}';" "example DEFAULT_BASE port ${fixture_port}"
  expect "${v2_root}/apps/bench/App.tsx" "const DEFAULT_BASE = 'http://localhost:${fixture_port}';" "bench DEFAULT_BASE port ${fixture_port}"
  expect "${pkg}/android/src/androidTest/java/com/turboimage/loader/Support.kt" "const val BASE = \"http://localhost:${fixture_port}\"" "Android adapter tests BASE port ${fixture_port}"
fi

if (( failures > 0 )); then
  echo "${failures} version mismatch(es)." >&2
  exit 1
fi
