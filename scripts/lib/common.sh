# shellcheck shell=bash
# Shared by build.sh, scripts/stage-components.sh, the scripts/build-*.sh builds and the
# scripts/check-*-pin.sh checks. Source it with ROOT set to the tree to work in. Runs under macOS's
# /bin/bash 3.2, where $(...) doesn't inherit set -e, so functions made to be called that way return
# their failures themselves.

# --- Pins, checksums and downloads

pin_val() { # <file> <name>: the value of the file's first NAME=value line, without quotes
  sed -n "/^$2=/{s/^$2=//;s/\"//g;p;q;}" "$1"
}

file_sha256() { # <file>: a failing shasum gives nothing; only a missing one falls back to Linux's
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    sha256sum "$1" | cut -d' ' -f1
  fi
}

check_sha256() { # <file> <sha256>
  local got
  got="$(file_sha256 "$1")" || got=""
  [ -n "$got" ] && [ "$got" = "$2" ] ||
    { echo "SHA-256 mismatch for $1 (expected $2, got ${got:-none})" >&2; return 1; }
}

fetch() { # <url> <sha256> [local copy]: prints the path of the verified download in the
  # cache, SWG_ON_MAC_CACHE_DIR or .cache/
  local url=$1 sha=$2 dir="${SWG_ON_MAC_CACHE_DIR:-$ROOT/.cache}/$2" file
  file="$dir/$(basename "$url")"
  if [ -f "$file" ]; then
    check_sha256 "$file" "$sha" || return 1
  else
    mkdir -p "$dir" || return 1
    if [ -n "${3:-}" ] && [ -f "$3" ] && check_sha256 "$3" "$sha"; then
      echo "Using $3" >&2
      cp -c "$3" "$file.part" || return 1
    else
      echo "Downloading $url" >&2
      curl -fL --progress-bar -o "$file.part" "$url" || { rm -f "$file.part"; return 1; }
    fi
    check_sha256 "$file.part" "$sha" || { rm -f "$file.part"; return 1; }
    mv "$file.part" "$file" || return 1
  fi
  echo "$file"
}

patch_lines() { # <patch name...>: the lines that record these patches in a prebuilt VERSION
  local p sha
  for p in "$@"; do
    sha="$(shasum -a 256 "$ROOT/patches/$p.patch" | cut -d' ' -f1)" || return 1
    [ -n "$sha" ] || return 1
    echo "  patches/$p.patch sha256 $sha"
  done
}

# --- Wine component builds (build-winemac.sh, build-ntdll.sh): W is the work dir, TAG the log
# prefix, PATCHES the patches; the WINE_*, MINGW_* and ENGINE_* pins are set.

# What both configure like the engine (athei's build-wine.sh)
# shellcheck disable=SC2034 # read by the build scripts
WINE_CONFIGURE="--host=x86_64-apple-darwin --enable-archs=i386,x86_64 --with-mingw --with-coreaudio
  --without-alsa --without-capi --without-cups --without-dbus --without-ffmpeg --without-fontconfig
  --without-freetype --without-gettext --without-gnutls --without-gphoto --without-gssapi
  --without-gstreamer --without-hwloc --without-inotify --without-krb5 --without-netapi --without-oss
  --without-pcap --without-pcsclite --without-pulse --without-sane --without-sdl --without-udev
  --without-usb --without-v4l2 --without-vulkan --without-wayland --without-x"

unpack() { # <dir> <archive> <sha256> [members]: unless dir already has all of exactly that
  local dir=$1 archive=$2 sha=$3
  shift 3
  [ "$(cat "$dir/.unpacked" 2>/dev/null)" != "$sha $*" ] || return 0
  echo "[$TAG] unpacking ${archive##*/}"
  rm -rf "$dir"
  mkdir -p "$dir"
  tar -xf "$archive" -C "$dir" --strip-components 1 ${1+"$@"} || return 1
  echo "$sha $*" >"$dir/.unpacked"
}

wine_sources() { # <engine members>: W/src-stock, W/src-patched, W/mingw and W/engine
  local src mingw engine v p
  src="$(fetch "https://github.com/jdrly/wine-engine/releases/download/$ENGINE_NAME/wine-$WINE_COMMIT-source.tar.gz" \
    "$WINE_SRC_SHA256" "${WINE_SRC_CACHE:-}")"
  mingw="$(fetch "$MINGW_URL" "$MINGW_SHA256")"
  engine="$(fetch "$ENGINE_URL" "$ENGINE_SHA256")"
  unpack "$W/src-pristine" "$src" "$WINE_SRC_SHA256"
  unpack "$W/mingw" "$mingw" "$MINGW_SHA256"
  unpack "$W/engine" "$engine" "$ENGINE_SHA256" "$@"
  # APFS clones of the pristine tree
  for v in stock patched; do
    rm -rf "$W/src-$v"
    cp -c -R "$W/src-pristine" "$W/src-$v"
  done
  for p in $PATCHES; do
    patch -d "$W/src-patched" -p1 --quiet --posix <"$ROOT/patches/$p.patch"
  done
}

check_engine_file() { # <path in the engine> <name of its SHA-256 in src/swg.sh>
  check_sha256 "$W/engine/$1" "${!2}" ||
    { echo "The engine's $1 is not the one src/swg.sh expects ($2)" >&2; exit 1; }
}

wine_toolchain() { # the environment both build in
  local t
  # The engine's own files say minos 26.0 (athei's build-wine.sh pins it).
  export MACOSX_DEPLOYMENT_TARGET=26.0
  # Reproducible: no object file times in debug map (same LC_UUID); PE link timestamp is 0.
  export ZERO_AR_DATE=1 SOURCE_DATE_EPOCH=0
  # Cross tools by target name (winegcc links through <target>-gcc on PATH) come first as shims
  # into llvm-mingw; llvm-mingw's own bin goes last so its clang does not shadow the host clang.
  rm -rf "$W/cross-bin"
  mkdir "$W/cross-bin"
  for t in "$W/mingw/bin/"x86_64-w64-mingw32-* "$W/mingw/bin/"i686-w64-mingw32-*; do
    printf '#!/bin/sh\nexec "%s" "$@"\n' "$t" >"$W/cross-bin/${t##*/}"
    chmod 755 "$W/cross-bin/${t##*/}"
  done
  PATH="$W/cross-bin:$(brew --prefix bison)/bin:$PATH:$W/mingw/bin"   # flex: /usr/bin's
  export PATH
}

# --- Driver pin checks (check-d9mt-pin.sh, check-mullion-pin.sh): PIN_LABEL, REPO and pin are set.
# Exit status: 1 the pin fails a check, 2 no verdict.

say() { echo "[$PIN_LABEL] $*"; }
fail() { say "FAIL: $*"; exit 1; }
no_verdict() {
  say "NO VERDICT: $*"
  say "This says nothing about the pin. Run the check again."
  exit 2
}

# api <jq filter> <path>: GitHub's answer through the filter, in API_OUT (never called in a
# subshell: it sets variables). On failure API_HTTP is the error's HTTP status, or 000 when no
# answer came, and API_ERROR its first line. A missing answer, a server error and a rate limit
# are asked again, 3 times in all.
API_OUT="" API_HTTP=000 API_ERROR=""
api() {
  local filter=$1 path=$2 try err rc
  err="$(mktemp "${TMPDIR:-/tmp}/driver-pin.XXXXXX")"
  for try in 1 2 3; do
    rc=0
    API_OUT="$("${GH:-gh}" api --jq "$filter" "$path" 2>"$err")" || rc=$?
    if [ "$rc" = 0 ]; then API_HTTP=200; rm -f "$err"; return 0; fi
    API_HTTP="$(sed -n 's/.*(HTTP \([0-9][0-9][0-9]\)).*/\1/p' "$err" | head -n 1)"
    [ -n "$API_HTTP" ] || API_HTTP=000
    API_ERROR="$(head -n 1 "$err")"
    case "$API_HTTP" in
      000|403|429|5??) [ "$try" = 3 ] || sleep "${PIN_RETRY_SLEEP:-10}" ;;
      *) break ;;
    esac
  done
  rm -f "$err"
  return 1
}

check_pin_on_branch() { # <branch>: it is ahead of the pin, or is the pin
  local branch=$1
  # shellcheck disable=SC2154 # pin: see above
  if ! api .status "repos/$REPO/compare/$pin...$branch"; then
    case "$API_HTTP" in
      404) fail "$REPO has no commit $pin, or it shares no history with $branch ($API_ERROR)" ;;
      *) no_verdict "GitHub didn't answer whether the pin is on $REPO's $branch ($API_ERROR)" ;;
    esac
  fi
  case "$API_OUT" in
    ahead|identical) say "the pin is on $REPO's $branch" ;;
    behind|diverged) fail "the pin is not on $REPO's $branch (compared with $branch: $API_OUT)" ;;
    *) no_verdict "GitHub's answer about the pin and $branch isn't one I know ('$API_OUT')" ;;
  esac
}

# check_pin_runs <workflow file> <jq condition on .event> <workflow's name> <minutes>: exits 0 on a
# green run of exactly the pin, waiting that long for one still going. Returns when there is none,
# with the runs in RUNS, one per line.
RUNS=""
check_pin_runs() {
  local workflow=$1 filter name=$3 deadline green going poll="${PIN_POLL_SLEEP:-30}"
  filter=".workflow_runs[] | select($2) | \"\\(.status) \\(.conclusion) \\(.event) \\(.html_url)\""
  deadline=$(( $(date +%s) + 10#$4 * 60 ))
  while :; do
    api "$filter" "repos/$REPO/actions/workflows/$workflow/runs?head_sha=$pin&per_page=100" ||
      no_verdict "GitHub didn't answer for the pin's runs of $name ($API_ERROR)"
    RUNS=$API_OUT
    green="$(printf '%s\n' "$RUNS" | awk '$1 == "completed" && $2 == "success" { print $4; exit }')"
    if [ -n "$green" ]; then
      say "OK: $name passed at the pin: $green"
      exit 0
    fi
    going="$(printf '%s\n' "$RUNS" | awk 'NF && $1 != "completed" { print $4; exit }')"
    [ -n "$going" ] || return 0
    [ "$(date +%s)" -lt "$deadline" ] || no_verdict "the pin's run of $name hasn't finished: $going"
    say "the pin's run of $name is still going ($going); asking again in $poll s"
    sleep "$poll"
  done
}
