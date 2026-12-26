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

# Leftovers of one prefix, run from the engine's loader and from the Game Mode bundle, and a process
# of another prefix. The engine path goes through a symlink, and the bootstrap Wine call is killed.
hold_launcher_reaps() {
  local t="$SBOX/reap" rc=0 engine_rc=0 gamemode_rc=0 other_rc=0 engine_pid gamemode_pid other_pid
  local loader="$t/engine/lib/wine/x86_64-unix/wine" gamemode="$t/Game.app/Contents/MacOS/SWGGame"
  mkdir -p "$t/engine/bin" "${loader%/*}" "${gamemode%/*}" "$t/mine/drive_c" "$t/other/drive_c"
  printf '#include <unistd.h>\nint main(void) { return write(1, "up\\n", 3) != 3 || sleep(60); }\n' >"$t/idle.c"
  "$CC_BIN" -o "$loader" "$t/idle.c" && cp "$loader" "$gamemode" || return 1
  printf '#!/bin/sh\nexit 0\n' >"$t/engine/bin/wineserver"
  printf '#!/bin/sh\nkill -9 $$\n' >"$t/engine/bin/wine"
  chmod 755 "$t/engine/bin/wineserver" "$t/engine/bin/wine"
  ln -s engine "$t/engine-link"

  : >"$t/up"
  (cd "$t/mine/drive_c" && exec "$loader") >>"$t/up" &
  engine_pid=$!
  (cd "$t/mine/drive_c" && exec "$gamemode") >>"$t/up" &
  gamemode_pid=$!
  (cd "$t/other/drive_c" && exec "$gamemode") >>"$t/up" &
  other_pid=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ "$(wc -l <"$t/up")" -lt 3 ] || break
    sleep 1
  done

  SWG_ENGINE="$t/engine-link/" SWG_GAMEMODE_APP="$t/Game.app" WINEPREFIX="$t/mine" \
    "$SBOX/bin/hold-launcher" --start-session "$t/wineserver.log" 2>"$t/hold.log" || rc=$?
  rm -f "$(printf '/tmp/.wine-%d/swg-on-mac-%x-%x.lock' "$(id -u)" "$(stat -f %d "$t/mine")" "$(stat -f %i "$t/mine")")"

  # SIGTERM ends only what hold-launcher left running: 143 instead of SIGKILL's 137
  kill "$engine_pid" "$gamemode_pid" "$other_pid" 2>/dev/null
  wait "$engine_pid" 2>/dev/null || engine_rc=$?
  wait "$gamemode_pid" 2>/dev/null || gamemode_rc=$?
  wait "$other_pid" 2>/dev/null || other_rc=$?
  [ "$rc $engine_rc $gamemode_rc $other_rc" = "3 137 137 143" ] &&
    grep -q "bootstrap ended by signal 9" "$t/hold.log" && return 0
  echo "  start-session $rc, engine $engine_rc, Game Mode $gamemode_rc, other prefix $other_rc"
  cat "$t/hold.log"
  return 1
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
check "setsid_exec.c compiles cleanly (-Wall -Wextra -Werror)" \
  "$CC_BIN" -O2 -Wall -Wextra -Werror -o "$SBOX/bin/setsid-exec" "$REPO/src/helpers/setsid-exec/setsid_exec.c"

if [ -x "$SBOX/bin/setsid-exec" ]; then
  check "setsid-exec runs command and preserves exit status 0" \
    "$SBOX/bin/setsid-exec" /bin/sh -c 'exit 0'
  check "setsid-exec propagates non-zero exit status" \
    bash -c '"$1" /bin/sh -c "exit 42"; [ "$?" -eq 42 ]' _ "$SBOX/bin/setsid-exec"
  # A caller's fd above 1024, with the open file limit above setsid-exec's own cap of 4096
  check "setsid-exec closes a caller's high fd" \
    bash -c '
      ulimit -n 8192 && exec 2000</dev/null || exit 1
      /bin/sh -c "[ -e /dev/fd/2000 ]" && "$1" /bin/sh -c "[ ! -e /dev/fd/2000 ]"
    ' _ "$SBOX/bin/setsid-exec"
  # A process-group leader makes setsid-exec fork, and an ignored SIGCHLD can make its waitpid fail
  check "setsid-exec reports no success when it can't wait for the program" \
    bash -c '
      perl -e "\$SIG{CHLD} = q(IGNORE); setpgrp(0, 0); exec @ARGV" "$1" /bin/sh -c "exit 5" 2>/dev/null
      rc=$?
      [ "$rc" -eq 1 ] || [ "$rc" -eq 5 ]
    ' _ "$SBOX/bin/setsid-exec"
fi

check "the Mac driver's app icon and name, and their controls fail" env CC="$CC_BIN" /bin/bash "$REPO/scripts/test-app-icon.sh"

if [ "$(uname -s)" = "Darwin" ]; then
  check "hold_launcher.c compiles cleanly on macOS (-Wall -Wextra -Werror)" \
    "$CC_BIN" -O2 -Wall -Wextra -Werror -o "$SBOX/bin/hold-launcher" "$REPO/src/helpers/hold-launcher/hold_launcher.c"
  if [ -x "$SBOX/bin/hold-launcher" ]; then
    check "hold-launcher --start-session ends only its own prefix's leftover processes" hold_launcher_reaps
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

echo "== sandbox summary: $pass passed, $fail failed"
if [ -z "${KEEP:-}" ] && [ "$fail" -eq 0 ]; then
  chmod -R u+w "$SBOX" 2>/dev/null || true
  rm -rf "$SBOX"
else
  echo "(sandbox kept at $SBOX)"
fi
[ "$fail" -eq 0 ]
