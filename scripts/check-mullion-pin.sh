#!/bin/bash
# Checks the Mullion pin (MULLION_* in src/swg.sh) against jdrly/mullion's CI, so a build
# can't bundle a Mullion commit that never passed it:
#   1. MULLION_COMMIT is 40 hex, and MULLION_URL, MULLION_API_URL, MULLION_SIZE and
#      MULLION_SHA256 are well-formed and name that commit;
#   2. the commit is on jdrly/mullion's swtor-on-mac branch;
#   3. MULLION_API_URL is the asset of that URL, with MULLION_SIZE and MULLION_SHA256 (GitHub's
#      digest of it);
#   4. the fork's SWTOR workflow has a green push run of exactly that commit (the run that built
#      and published the asset). A pull request's run or one by hand doesn't count.
#
#   scripts/check-mullion-pin.sh [--wait <minutes>]
#
# --wait: while a run of the pin is still going, ask again every 30 s for that long (CI, where
# the pin may have been merged minutes ago). Without it a run in progress is exit status 2.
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
PIN_LABEL="Mullion pin"
REPO=jdrly/mullion
BRANCH=swtor-on-mac
WAIT_MIN=0

usage() { echo "usage: $0 [--wait <minutes>]" >&2; exit 64; }
while [ $# -gt 0 ]; do
  case "$1" in
    --wait)
      [ $# -ge 2 ] || usage
      case "$2" in ''|*[!0-9]*) usage ;; esac
      WAIT_MIN=$2
      shift 2
      ;;
    *) usage ;;
  esac
done

# 1. the pin's own lines agree
val() { pin_val "$ROOT/src/swg.sh" "$1"; }
pin="$(val MULLION_COMMIT)"
case "$pin" in
  *[!0-9a-f]*|"") fail "src/swg.sh has no MULLION_COMMIT=<40 hex> line (got '$pin')" ;;
esac
[ "${#pin}" = 40 ] || fail "MULLION_COMMIT is not 40 hex ('$pin')"
name="mullion-swtor-$pin.tar.xz"
url="$(val MULLION_URL)"
[ "$url" = "https://github.com/$REPO/releases/download/swtor-builds/$name" ] ||
  fail "MULLION_URL is not the swtor-builds asset of MULLION_COMMIT ($url)"
api_url="$(val MULLION_API_URL)" size="$(val MULLION_SIZE)" sha="$(val MULLION_SHA256)"
case "${api_url#"https://api.github.com/repos/$REPO/releases/assets/"}" in
  "$api_url"|""|*[!0-9]*) fail "MULLION_API_URL is not an asset of $REPO's releases ($api_url)" ;;
esac
case "$size" in
  ""|*[!0-9]*|0) fail "MULLION_SIZE is not a positive integer ('$size')" ;;
esac
case "$sha" in
  *[!0-9a-f]*|"") fail "MULLION_SHA256 is not 64 hex ('$sha')" ;;
esac
[ "${#sha}" = 64 ] || fail "MULLION_SHA256 is not 64 hex ('$sha')"
say "pin $pin"

# 2. on the branch
check_pin_on_branch "$BRANCH"

# 3. the asset is the one pinned
if ! api '"\(.name) \(.size) \(.digest) \(.browser_download_url)"' "${api_url#https://api.github.com/}"; then
  case "$API_HTTP" in
    404) fail "MULLION_API_URL names no asset ($API_ERROR)" ;;
    *) no_verdict "GitHub didn't answer for the pin's asset ($API_ERROR)" ;;
  esac
fi
[ "$API_OUT" = "$name $size sha256:$sha $url" ] ||
  fail "the asset at MULLION_API_URL is '$API_OUT', not '$name $size sha256:$sha $url' (MULLION_SIZE, MULLION_SHA256, MULLION_URL)"
say "the asset is $name, $size bytes, sha256 $sha"

# 4. a green push run of exactly this commit
check_pin_runs swtor.yml '.event == "push"' "the fork's SWTOR workflow" "$WAIT_MIN"

say "FAIL: the fork's SWTOR workflow has no green push run of the pin."
if [ -n "$RUNS" ]; then
  printf '%s\n' "$RUNS" | awk 'NF { print "[Mullion pin]   " $3 ": " $2 " " $4 }'
else
  say "  It has no push run of that commit at all."
fi
say "Pin a commit of $BRANCH whose push run built and published it."
exit 1
