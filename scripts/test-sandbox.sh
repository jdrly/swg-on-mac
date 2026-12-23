#!/bin/bash
# Sandbox integration test runner for SWG on Mac.
#
# Runs all fixture test groups inside an isolated SWG_ON_MAC_ROOT, compiles and exercises
# the C launch helpers in a temporary sandbox directory (setsid-exec everywhere; hold-launcher
# and plutil Info.plist validation on macOS), tests the Mac driver's app icon and name
# (scripts/test-app-icon.sh), and never touches a real install or launches
# a real game window.
#
# Usage:
#   scripts/test-sandbox.sh [fixture-group...]
#
# Env:
#   SANDBOX_ROOT=/abs/new/dir   use a specific non-existent directory for the sandbox
#   KEEP=1                      keep the sandbox directory after a passing run
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
CC_BIN="${CC:-cc}"

if [ -n "${SANDBOX_ROOT:-}" ]; then
  [ ! -e "$SANDBOX_ROOT" ] && [ ! -L "$SANDBOX_ROOT" ] || { echo "SANDBOX_ROOT=$SANDBOX_ROOT already exists" >&2; exit 2; }
  mkdir -p "$SANDBOX_ROOT"
  SBOX="$(cd "$SANDBOX_ROOT" && pwd -P)"
else
  SBOX="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/swg-sandbox.XXXXXX")" && pwd -P)"
fi

pass=0
fail=0
ok() { echo "  ok   $*"; pass=$((pass + 1)); }
bad() { echo "  FAIL $*"; fail=$((fail + 1)); }
check() {
  local what=$1
  shift
  if "$@"; then ok "$what"; else bad "$what"; fi
}

echo "== SWG on Mac sandbox suite in $SBOX"

# 1. Run fixture suite inside a dedicated subdirectory of the sandbox
if FIXTURE_ROOT="$SBOX/fixtures" KEEP="${KEEP:-}" /bin/bash "$REPO/scripts/test-fixtures.sh" ${1+"$@"}; then
  ok "fixture suite passed"
else
  bad "fixture suite failed"
fi

# 2. Compile and exercise C launch helpers inside sandbox
echo "== helpers"
mkdir -p "$SBOX/bin"
if command -v "$CC_BIN" >/dev/null 2>&1; then
  check "setsid_exec.c compiles cleanly (-Wall -Wextra -Werror)" \
    "$CC_BIN" -O2 -Wall -Wextra -Werror -o "$SBOX/bin/setsid-exec" "$REPO/src/helpers/setsid-exec/setsid_exec.c"

  if [ -x "$SBOX/bin/setsid-exec" ]; then
    check "setsid-exec runs command and preserves exit status 0" \
      "$SBOX/bin/setsid-exec" /bin/sh -c 'exit 0'
    check "setsid-exec propagates non-zero exit status" \
      bash -c '"$1" /bin/sh -c "exit 42"; [ "$?" -eq 42 ]' _ "$SBOX/bin/setsid-exec"
    check "setsid-exec --daemon detaches and logs stderr" \
      bash -c '
        SWG_DETACH_WAIT=2 SWG_GAME_STDERR="$2/daemon.err" "$1" --daemon /bin/sh -c "echo detached-ok >&2"
        grep -q "detached-ok" "$2/daemon.err"
      ' _ "$SBOX/bin/setsid-exec" "$SBOX"
  fi

  check "the Mac driver's app icon and name, and their controls fail" env CC="$CC_BIN" /bin/bash "$REPO/scripts/test-app-icon.sh"

  if [ "$(uname -s)" = "Darwin" ]; then
    check "hold_launcher.c compiles cleanly on macOS (-Wall -Wextra -Werror)" \
      "$CC_BIN" -O2 -Wall -Wextra -Werror -o "$SBOX/bin/hold-launcher" "$REPO/src/helpers/hold-launcher/hold_launcher.c"
    if [ -x "$SBOX/bin/hold-launcher" ]; then
      check "hold-launcher --paths prints process list" \
        bash -c '"$1" --paths | grep -q "^[0-9][0-9]* /"' _ "$SBOX/bin/hold-launcher"
      check "hold-launcher --run-game logs session end and mirrors exit code" \
        bash -c '
          "$1" --run-game "$2/hold.log" "sandbox-test" /bin/sh -c "exit 7"
          rc=$?
          [ "$rc" -eq 7 ] && grep -q "session ended after .* (sandbox-test): exit code 7" "$2/hold.log"
        ' _ "$SBOX/bin/hold-launcher" "$SBOX"
    fi
  else
    echo "  skip hold_launcher.c compile/run (macOS-only libproc/mach APIs)"
  fi
else
  echo "  skip helper compile checks (no C compiler found)"
fi

echo "== sandbox summary: $pass passed, $fail failed"
if [ -z "${KEEP:-}" ] && [ "$fail" -eq 0 ]; then
  chmod -R u+w "$SBOX" 2>/dev/null || true
  rm -rf "$SBOX"
else
  echo "(sandbox kept at $SBOX)"
fi
[ "$fail" -eq 0 ]
