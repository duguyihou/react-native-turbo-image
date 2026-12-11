#!/usr/bin/env bash
# Installs one Android SDK package with sdkmanager, retrying a broken install.
#
# GitHub's runners fetch the NDK, the emulator and the system image on every
# run, and those downloads fail now and then: a truncated zip ("Error reading
# Zip content"), an emulator missing a shared library (libprotobuf), a system
# image without its files (avdmanager then can't read hardware-properties.ini).
# sdkmanager has also reported success without installing anything, so a run
# counts only once the check command passes too. A failed attempt removes what
# it left behind, or the retry would see the package as installed and do
# nothing.
#
# The emulator action installs the emulator and system image itself, but it
# skips a package that is already installed, so installing them here first
# moves the retry out of the step that runs the tests: a failing test is never
# retried.
#
# Usage: install-android-package.sh <package> <install dir> <check command...>
#   install-android-package.sh 'ndk;28.2.13676358' \
#     "$ANDROID_HOME/ndk/28.2.13676358" test -f "$ANDROID_HOME/ndk/28.2.13676358/source.properties"
set -uo pipefail

package="$1"
installed="$2"
shift 2
sdkmanager="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"

for attempt in 1 2 3; do
  echo "::group::sdkmanager ${package}, attempt ${attempt}"
  # `yes` dies of SIGPIPE once sdkmanager exits; only sdkmanager's status counts.
  yes 2> /dev/null | "$sdkmanager" --install "$package" --channel=0 > /dev/null
  status="${PIPESTATUS[1]}"
  echo "::endgroup::"
  if [[ "$status" -eq 0 ]] && "$@"; then
    exit 0
  fi
  echo "Attempt ${attempt} failed (sdkmanager exit ${status}); left behind:"
  ls -la "$installed" 2>&1 || true
  # A full disk would look like a bad download, and retries would hide it.
  df -h "$ANDROID_HOME" 2>&1 || true
  rm -rf "$installed"
  sleep 15
done
echo "::error::could not install ${package} in 3 attempts"
exit 1
