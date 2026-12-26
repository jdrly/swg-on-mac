#!/bin/bash
# Checks the d9mt pin against d9mt's own CI, so a release can't ship a d9mt commit that never
# passed it:
#   1. scripts/build-d9mt.sh pins COMMIT=<40 hex>, and when prebuilt/d9mt is present (or
#      --require-prebuilt is given), prebuilt/d9mt/VERSION matches that commit;
#   2. the pin is a commit of jdrly/d9mt's main;
#   3. d9mt's Checks workflow has a green run of exactly that commit: a push, a nightly or a
#      run by hand. A pull request's run doesn't count: it tests the merge with main, another
#      tree.
#
#   scripts/check-d9mt-pin.sh [--wait <minutes>] [--require-prebuilt]
#
# --wait: while a run of the pin is still going, ask again every 30 s for that long (CI, where
# the pin may have been merged minutes ago). Without it a run in progress is exit status 2.
# --require-prebuilt: fail if prebuilt/d9mt/VERSION is missing (for release builds).
#
# Exit status: 0 the pin is green; 1 the pin fails a check; 2 no verdict: GitHub didn't answer
# (asked 3 times), or the run hasn't finished. 2 says nothing about the pin: run it again.
#
# Needs gh, logged in or with GH_TOKEN (any token can read a public repo).
# Env, for the fixtures: PIN_ROOT (the tree to read, default this repo), GH (default gh),
# PIN_RETRY_SLEEP and PIN_POLL_SLEEP (seconds, default 10 and 30).
set -u
cd "$(dirname "$0")/.." || exit 70
ROOT="${PIN_ROOT:-$PWD}"
. scripts/lib/common.sh || exit 70
PIN_LABEL="d9mt pin"
REPO=jdrly/d9mt
WAIT_MIN=0
REQUIRE_PREBUILT=0

usage() { echo "usage: $0 [--wait <minutes>] [--require-prebuilt]" >&2; exit 64; }
while [ $# -gt 0 ]; do
  case "$1" in
    --wait)
      [ $# -ge 2 ] || usage
      case "$2" in ''|*[!0-9]*) usage ;; esac
      WAIT_MIN=$2
      shift 2
      ;;
    --require-prebuilt)
      REQUIRE_PREBUILT=1
      shift
      ;;
    *) usage ;;
  esac
done

pin="$(pin_val "$ROOT/scripts/build-d9mt.sh" COMMIT)"
case "$pin" in
  *[!0-9a-f]*|"") fail "scripts/build-d9mt.sh has no COMMIT=<40 hex> line (got '$pin')" ;;
esac
[ "${#pin}" = 40 ] || fail "scripts/build-d9mt.sh's COMMIT is not 40 hex ('$pin')"

if [ -d "$ROOT/prebuilt/d9mt" ] || [ "$REQUIRE_PREBUILT" = 1 ]; then
  version="$(cat "$ROOT/prebuilt/d9mt/VERSION" 2>/dev/null || true)"
  case "$version" in
    *[!0-9a-f]*|"") fail "prebuilt/d9mt/VERSION is not a commit hash ('$version')" ;;
  esac
  if [ "${#version}" -lt 7 ] || [ "${pin#"$version"}" = "$pin" ]; then
    fail "prebuilt/d9mt/VERSION ($version) is not the pin ($pin): prebuilt/d9mt was built from another commit"
  fi
  say "pin $pin, prebuilt/d9mt/VERSION $version"
else
  say "pin $pin (prebuilt/d9mt not present yet; skipping VERSION check)"
fi

check_pin_on_branch main
check_pin_runs checks.yml '.event != "pull_request" and .event != "pull_request_target"' "d9mt's Checks" "$WAIT_MIN"

say "FAIL: d9mt's Checks has no green run of the pin."
if [ -n "$RUNS" ]; then
  printf '%s\n' "$RUNS" | awk 'NF { print "[d9mt pin]   " $3 ": " $2 " " $4 }'
else
  say "  It has no run of that commit at all (a pull request's run doesn't count)."
fi
say "Pin a commit of main that has one, or run Checks on that commit by hand in $REPO (a branch at the pin, then gh workflow run checks.yml --ref <branch>)."
exit 1
