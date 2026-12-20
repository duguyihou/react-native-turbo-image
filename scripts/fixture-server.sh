#!/usr/bin/env bash
# Starts fixture-server.ts. Sourced by the smoke, bench and test scripts.
#
# Usage: start_fixture_server
# Env:   FIXTURE_SERVER_HOST  address to bind (default 127.0.0.1). A physical
#                             iPhone has no tunnel to the Mac and needs
#                             0.0.0.0.
#        FIXTURE_SERVER_PORT  default 8765, which the apps assume.
# Sets:  fixture_server_pid  pid of the started server; empty if one was
#                            already running (it is reused)
#        fixture_server_log  its request log (empty with the pid)
# The caller kills ${fixture_server_pid} in its EXIT trap.
#
# A running server is reused only if it serves the current fixture-server.ts
# and fixtures (both are read once at startup). One started by hand before an
# edit would otherwise answer with old routes or old bytes, and the run would
# fail on something unrelated to the change under test.

# The apps and adapter tests assume this port; check-native-versions.sh
# checks they agree.
fixture_server_port="${FIXTURE_SERVER_PORT:-8765}"
fixture_server_pid=""
fixture_server_log=""

# Prints a hash of fixture-server.ts and every fixture, the server's
# --fingerprint. serve-fixtures.sh passes it too, so a server started by
# hand is reused while it is current.
fixture_server_fingerprint() {
  # Relative paths, so two checkouts of the same tree agree.
  (
    cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
    find scripts/fixture-server.ts apps/example/fixtures -type f -print0 \
      | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -d' ' -f1
  )
}

start_fixture_server() {
  local script_dir v2_root url fingerprint
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  v2_root="$(cd "${script_dir}/.." && pwd)"
  url="http://127.0.0.1:${fixture_server_port}/__ping"
  fingerprint="$(fixture_server_fingerprint)"
  # A call that reuses a running server must not keep the pid of a server an
  # earlier call started and the caller has since stopped (bench `offline`):
  # the caller would think it may stop the reused one, and kill a dead pid.
  fixture_server_pid=""
  fixture_server_log=""

  # Only the fixture server answers /__ping with "ok"; fail on anything else.
  local reply
  reply="$(curl -s -m 2 "${url}" || true)"
  if [[ "${reply}" == "ok" ]]; then
    local served
    served="$(curl -s -m 2 "http://127.0.0.1:${fixture_server_port}/__fingerprint" || true)"
    if [[ "${served}" == "${fingerprint}" ]]; then
      return 0
    fi
    echo "FAIL: the fixture server on port ${fixture_server_port} serves an older fixture-server.ts or fixtures; stop it (lsof -ti tcp:${fixture_server_port} | xargs kill) and rerun" >&2
    return 1
  fi
  if [[ -n "${reply}" ]] || curl -s -o /dev/null -m 2 "${url}"; then
    echo "FAIL: port ${fixture_server_port} is taken by something that is not the fixture server" >&2
    return 1
  fi

  fixture_server_log="${v2_root}/tmp/fixture-server.log"
  bun "${script_dir}/fixture-server.ts" \
    --host "${FIXTURE_SERVER_HOST:-127.0.0.1}" \
    --port "${fixture_server_port}" --log "${fixture_server_log}" \
    --fingerprint "${fingerprint}" &
  fixture_server_pid=$!
  # So the caller's `kill` does not print "Terminated".
  disown "${fixture_server_pid}"

  local attempt
  for ((attempt = 0; attempt < 50; attempt++)); do
    if [[ "$(curl -s -m 2 "${url}" || true)" == "ok" ]]; then
      return 0
    fi
    # Stop waiting if the server already exited.
    kill -0 "${fixture_server_pid}" 2> /dev/null || break
    sleep 0.1
  done
  echo "FAIL: fixture server did not start on port ${fixture_server_port}" >&2
  return 1
}
