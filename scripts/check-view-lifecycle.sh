#!/usr/bin/env bash
# Model-checks the <TurboImage> view lifecycle
# (verification/view-lifecycle/ViewLifecycle.tla) with TLC. What the model
# covers and how to keep it in step with the code:
# .claude/skills/verify-view-lifecycle/SKILL.md.
#
#   check-view-lifecycle.sh       run every config, compare with the expected results
#   check-view-lifecycle.sh Ios   run only Ios.cfg
#
# Exit status 0: every config did what is expected of it. The configs named
# Finding-* document known findings and are expected to FAIL; one of them
# passing is reported as an error, so that a fixed finding gets promoted to
# the main configs instead of being forgotten.
set -u

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/.." && pwd)
model=$repo/verification/view-lifecycle

# TLC, pinned. The hash pins the bytes: a release asset can be replaced.
tlc_version=v1.7.4
tlc_sha256=936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88
# `tmp/` is gitignored, so the jar and TLC's state files stay out of git.
work=$repo/tmp/tlc
jar=$work/tla2tools-$tlc_version.jar

mkdir -p "$work"
if [ ! -f "$jar" ]; then
  echo "Downloading TLC $tlc_version ..."
  curl -fsSL -o "$jar.part" \
    "https://github.com/tlaplus/tlaplus/releases/download/$tlc_version/tla2tools.jar" ||
    { echo "error: could not download TLC" >&2; exit 2; }
  mv "$jar.part" "$jar"
fi
actual=$(shasum -a 256 "$jar")
actual=${actual%% *}
if [ "$actual" != "$tlc_sha256" ]; then
  echo "error: $jar has sha256 $actual, expected $tlc_sha256. Delete it and rerun." >&2
  exit 2
fi
command -v java > /dev/null ||
  { echo "error: java not found (any JDK 11+; the Android build already needs 17)" >&2; exit 2; }

# Config name, then what TLC must report for it.
expected_for() {
  case $1 in
    Android | Ios) echo pass ;;
    Finding-*) echo violation ;;
    *) echo pass ;;
  esac
}

if [ $# -gt 0 ]; then
  configs=("$@")
else
  # No Finding-* config at present: add each new one here.
  configs=(Android Ios)
fi

status=0
for config in "${configs[@]}"; do
  out=$work/$config.out
  # -metadir: TLC otherwise writes its state files next to the spec.
  java -XX:+UseParallelGC -cp "$jar" tlc2.TLC -workers auto \
    -metadir "$work/states/$config" \
    -config "$model/$config.cfg" "$model/ViewLifecycle.tla" > "$out" 2>&1
  rc=$?
  # TLC exit codes: 0 no error, 12 a rule (invariant) is violated. Anything
  # else is TLC failing to run the model (parse error, bad config, ...).
  case $rc in
    0) got=pass ;;
    12) got=violation ;;
    *) got="tlc-error($rc)" ;;
  esac
  want=$(expected_for "$config")
  broken=$(grep -E '^Error: Invariant .* is violated' "$out")
  states=$(grep -E 'distinct states found' "$out")
  states=${states##*generated, }
  states=${states%% found*}
  if [ "$got" = "$want" ]; then
    case $got in
      pass) echo "ok       $config: all rules hold ($states)" ;;
      *) echo "ok       $config: known finding still present: $broken" ;;
    esac
  else
    status=1
    case $got in
      pass) echo "CHANGED  $config: expected a violation, but every rule holds now ($states)" ;;
      violation) echo "FAILED   $config: $broken" ;;
      *) echo "ERROR    $config: TLC could not run the model ($got)" ;;
    esac
    echo "         output and counterexample: $out"
  fi
done
exit $status
