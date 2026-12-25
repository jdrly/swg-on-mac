#!/bin/bash
# SWG on Mac backend: engine setup, per-server instance & isolated prefix manager,
# graphics driver configuration (d9mt / Mullion), D3DX on-demand runtime, and launch orchestration.
#
# Subcommands:
#   swg.sh status
#   swg.sh setup-engine
#   swg.sh assemble-gamemode
#   swg.sh app-set <activeServerId|checkForUpdates> <value>
#   swg.sh server-list [--details]
#   swg.sh server-create --name <name> --source <installer|linked> [options...]
#   swg.sh server-inspect <id> [--json]
#   swg.sh server-update <id> [options...]
#   swg.sh server-set <id> <key> <value>
#   swg.sh server-remove <id> [--delete-game|--keep-game]
#   swg.sh prepare-prefix <id>
#   swg.sh reset-prefix <id> [--confirm] [--preserve-drive-c]
#   swg.sh ensure-d3dx9 <id>
#   swg.sh scan-executables <id>
#   swg.sh run-installer (--installer <exe> --name <name> [--driver <d>] | --id <id> --installer <exe>)
#   swg.sh link-folder --path <abs-dir> [--name <name>] [--driver <d>] [--launcher <rel>] [--direct-client <rel>] [--no-prefix]
#   swg.sh launch <id> [--direct]
#
# Environment:
#   SWG_ON_MAC_ROOT=/abs/dir         sandbox root override (never touches ~/Library/...)
#   SWG_ON_MAC_DRY_RUN=1             print planned actions without modifying state
#   SWG_ON_MAC_MACOS_VERSION=<ver>   sandbox-only macOS version override for testing
#   SWG_ON_MAC_ENGINE_ID=<id>        sandbox-only engine ID override for testing
#   SWG_ON_MAC_ENGINE_ARCH=<arch>    sandbox-only engine arch override for testing
#   SWG_ON_MAC_LSREGISTER=<cmd>      sandbox-only stand-in for lsregister (a sandbox runs none otherwise)
#   SWG_LOCK_TIMEOUT=<secs>          lock acquisition timeout in seconds (default 10)
#
# App progress protocol lines start with "@":
#   @phase <n>, @step <text>, @progress <label> <bytes> <total>, @warn <text>, @error <text>, @done <text>
#
# Runs under macOS's /bin/bash 3.2 (and bash on Linux for sandbox fixture tests).
set -euo pipefail

RES="$(cd "$(dirname "$0")" && pwd)"
VERSION="$(sed -n 's/^version=//p' "$RES/app.properties" 2>/dev/null || true)"
VERSION="${VERSION:-dev}"
CHANNEL="$(sed -n 's/^channel=//p' "$RES/app.properties" 2>/dev/null || true)"
CHANNEL="${CHANNEL:-release}"

# --- Active Wine engine descriptor (ADR 0003: engine-agnostic boundary)
# Initial macOS 26+ baseline: CrossOver 26.3 x86_64 WoW64 with x87sidecar under Rosetta.
ENGINE_ID="cx-26.3.0-8-x86_64"
# shellcheck disable=SC2034 # read by scripts/build-winemac.sh and scripts/build-ntdll.sh
ENGINE_NAME="cx-26.3.0-8"
ENGINE_ARCH="x86_64"
ENGINE_TITLE="CrossOver 26.3 (Wine 11.0)"
ENGINE_URL="https://github.com/jdrly/wine-engine/releases/download/cx-26.3.0-8/wine-cx-26.3.0-8-macos-x86_64.tar.xz"
ENGINE_API_URL="https://api.github.com/repos/jdrly/wine-engine/releases/assets/734819803"
ENGINE_SIZE=234978748
ENGINE_SHA256="1976c3310a1f8be2f8e9a46fcb524f77b4316df3d281d94af2c8542bef60456d"
ENGINE_LOADER_SHA256="2100dea802b2c560ba5d719c20ba1fcc1c8a09daf66580a4da6dd48e552d5a05"
ENGINE_NTDLL_SHA256="f1ca0f092c9435299bb06f2e6e9c92b52b4b0ab5016a42c1a4ce01ccc18c9f4a"
# Stock Mac driver files in the cx-26.3.0-8 archive (verified by scripts/build-winemac.sh).
# shellcheck disable=SC2034 # read by scripts/build-winemac.sh
ENGINE_WINEMAC_SHA256="e0ed7ac7405c21ae5644370aec778ff333c8ef6c27e45e6dd739ee83ad422001"
# shellcheck disable=SC2034 # read by scripts/build-winemac.sh
ENGINE_WINEMAC_PE64_SHA256="eff4337246760e5752fe4bd19d729c860e8be0763f73f8787bb6543fcee9b43d"
# shellcheck disable=SC2034 # read by scripts/build-winemac.sh
ENGINE_WINEMAC_PE32_SHA256="2de18f69739238fa5c6e1c4e9def2c153a7d96dd8502019d39778dc47a103054"

# Mullion (Direct3D 10/11/12 -> Metal, ADR 0002): pinned x86_64 build from jdrly/mullion's
# swtor-on-mac branch, verified against CI by scripts/check-mullion-pin.sh and bundled into
# Contents/Resources/mullion/ at app build time (never downloaded at runtime).
# shellcheck disable=SC2034 # read by build.sh and scripts/check-mullion-pin.sh
MULLION_COMMIT="6ef43e235112917c637085a277b782d1332f848b"
# shellcheck disable=SC2034 # read by scripts/check-mullion-pin.sh
MULLION_TITLE="Mullion (jdrly/mullion 6ef43e2)"
# shellcheck disable=SC2034 # read by build.sh and scripts/check-mullion-pin.sh
MULLION_URL="https://github.com/jdrly/mullion/releases/download/swtor-builds/mullion-swtor-6ef43e235112917c637085a277b782d1332f848b.tar.xz"
# shellcheck disable=SC2034 # read by scripts/check-mullion-pin.sh
MULLION_API_URL="https://api.github.com/repos/jdrly/mullion/releases/assets/843240590"
# shellcheck disable=SC2034 # read by scripts/check-mullion-pin.sh
MULLION_SIZE=9210364
# shellcheck disable=SC2034 # read by build.sh and scripts/check-mullion-pin.sh
MULLION_SHA256="357a3c5e31eaf898efcae2fa126759302e644a784af9d4d3f4c8bfcf637aad92"
MULLION_FILES="x86_64-windows/d3d10core.dll x86_64-windows/d3d11.dll x86_64-windows/d3d12.dll
x86_64-windows/d3d12core.dll x86_64-windows/dxgi.dll x86_64-windows/winemetal.dll
x86_64-unix/winemetal.so"

# Microsoft DirectX 9 helper DLL (d3dx9_31.dll, October 2006 x64): downloaded on demand
# from Microsoft / winetricks mirror, verified by SHA-256, never redistributed in this repo.
D3DX9_31_SHA256="84167b7df7e97c63f0cc15c1d272cdc7bba942f6f36a8801aec9840825891d0d"
DXREDIST_URLS=(
  "https://download.microsoft.com/download/8/4/A/84A35BF1-DAFE-4AE8-82AF-AD2AE20B6B14/directx_Jun2010_redist.exe"
  "https://files.holarse-linuxgaming.de/mirrors/microsoft/directx_Jun2010_redist.exe"
)

SCHEMA_VERSION=1
MACOS_MULLION_MIN="26.4"

# --- Paths and sandbox override (ADR 0004)
ROOT="${SWG_ON_MAC_ROOT:-}"
DRY="${SWG_ON_MAC_DRY_RUN:-}"

if [ -n "$ROOT" ]; then
  case "$ROOT" in
    /*) ;;
    *) echo "@error SWG_ON_MAC_ROOT must be an absolute POSIX path"; exit 2 ;;
  esac
  if [ -d "$ROOT" ]; then
    ROOT="$(cd "$ROOT" && pwd -P)"
  fi
  H="$ROOT/home"
  USER_TMP="$ROOT/usertmp/"
  USER_CACHE="$ROOT/usercache/"
  # Sandbox-only engine / D3DX test overrides
  [ -z "${SWG_ON_MAC_ENGINE_ID:-}" ] || ENGINE_ID="$SWG_ON_MAC_ENGINE_ID"
  [ -z "${SWG_ON_MAC_ENGINE_ARCH:-}" ] || ENGINE_ARCH="$SWG_ON_MAC_ENGINE_ARCH"
  [ -z "${SWG_ON_MAC_D3DX9_SHA256:-}" ] || D3DX9_31_SHA256="$SWG_ON_MAC_D3DX9_SHA256"
else
  H="$HOME"
  USER_TMP="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || printf '%s/' "${TMPDIR:-/tmp}")"
  USER_CACHE="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null || printf '%s/' "${TMPDIR:-/tmp}")"
fi

case "$USER_TMP" in */) ;; *) USER_TMP="$USER_TMP/" ;; esac
case "$USER_CACHE" in */) ;; *) USER_CACHE="$USER_CACHE/" ;; esac

SWG_APP_SUPPORT="$H/Library/Application Support/SWG on Mac"
SWG_CACHES="$H/Library/Caches/SWG on Mac"
SWG_LOGS="$H/Library/Logs/SWG on Mac"
APP_JSON="$SWG_APP_SUPPORT/app.json"
APP_LOCK="$SWG_APP_SUPPORT/.app.lock"
ENGINES_DIR="$SWG_APP_SUPPORT/engines"
ENGINE_DIR="$ENGINES_DIR/$ENGINE_ID"
GAMEMODE_DIR="$SWG_APP_SUPPORT/gamemode/$ENGINE_ID"
# The Dock shows this bundle's file name as the game's name. macOS keeps "no icon" for a bundle
# identifier it once saw without one, and GAMEMODE_APP_OLD (cz.jandrly.swgonmac.game) had none, so
# this bundle has an identifier of its own.
GAMEMODE_APP="$GAMEMODE_DIR/Star Wars Galaxies.app"
GAMEMODE_ID="cz.jandrly.swgonmac.swg"
GAMEMODE_APP_OLD="$GAMEMODE_DIR/SWGGame.app"
GAMEMODE_ICON="$RES/AppIcon.icns"   # has macOS's icon margin (scripts/check-icon-padding.py)
# lsregister tells LaunchServices about the bundle. A sandbox's bundle must never become the
# registered one, so a sandbox runs none, or a test's stand-in.
if [ -n "$ROOT" ]; then
  LSREGISTER="${SWG_ON_MAC_LSREGISTER:-}"
else
  LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
fi
SERVERS_DIR="$SWG_APP_SUPPORT/servers"
DOWNLOADS_DIR="$SWG_CACHES/downloads"
SHADERS_DIR="$SWG_CACHES/shaders"
APP_LOG="$SWG_LOGS/app.log"
LOGFILE="/dev/null"

# --- Output & logging protocol
init_logfile() {
  [ -z "$DRY" ] || return 0
  mkdir -p "$SWG_LOGS"
  LOGFILE="$APP_LOG"
}

log() {
  if [ "$LOGFILE" != "/dev/null" ]; then
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOGFILE" 2>/dev/null || true
  fi
}
say() { echo "$*"; log "$*"; }
phase() { echo "@phase $1"; log "@phase $1"; }
step() { echo "@step $*"; log "== $*"; }
warn() { echo "@warn $*"; log "WARNING: $*"; }
die() { echo "@error $*"; log "ERROR: $*"; exit 1; }

utc_now() { date -u '+%Y-%m-%dT%H:%M:%SZ'; }

run() {
  if [ -n "$DRY" ]; then
    printf '[dry-run]'
    printf ' %q' "$@"
    printf '\n'
  else
    { printf '+'; printf ' %q' "$@"; printf '\n'; } >>"$LOGFILE" 2>/dev/null || true
    "$@"
  fi
}

# Portable file helpers (macOS BSD + Linux GNU)
sha256_file() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1
  else
    sha256sum "$1" 2>/dev/null | cut -d' ' -f1
  fi
}

# "<SHA-256>  <path>" per file; fails if one can't be read
sha256_list() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$@"; else sha256sum "$@"; fi
}

file_size() {
  if [ "$(uname -s)" = "Darwin" ]; then
    stat -f %z "$1" 2>/dev/null || echo 0
  else
    stat -c %s "$1" 2>/dev/null || echo 0
  fi
}

put_atomic() {
  local dst=$1 mode=$2 tmp="$1.new.$$"
  if [ -n "$DRY" ]; then
    cat >/dev/null
    echo "[dry-run] write $dst"
    return 0
  fi
  mkdir -p "${dst%/*}"
  cat >"$tmp" && chmod "$mode" "$tmp" && mv -f "$tmp" "$dst"
}

copy_atomic() {
  local src=$1 dst=$2 mode=$3 tmp="$2.new.$$"
  if [ -n "$DRY" ]; then
    echo "[dry-run] copy $src -> $dst"
    return 0
  fi
  mkdir -p "${dst%/*}"
  cp "$src" "$tmp" && chmod "$mode" "$tmp" && mv -f "$tmp" "$dst"
}

# --- Per-target atomic directory locking with stale PID reclamation (ADR 0004)
ACTIVE_LOCKS=""
PENDING_SERVER_DIR=""

on_exit() {
  release_locks
  if [ -n "$PENDING_SERVER_DIR" ] && [ ! -f "$PENDING_SERVER_DIR/instance.json" ]; then
    rm -rf "$PENDING_SERVER_DIR" 2>/dev/null || true
  fi
}

release_locks() {
  local line lockdir owner
  [ -n "$ACTIVE_LOCKS" ] || return 0
  printf '%s\n' "$ACTIVE_LOCKS" | while IFS= read -r lockdir; do
    [ -n "$lockdir" ] || continue
    owner="$(cat "$lockdir/pid" 2>/dev/null || true)"
    if [ "$owner" = "$$" ]; then
      rm -rf "$lockdir" 2>/dev/null || true
    fi
  done
  ACTIVE_LOCKS=""
}

trap 'on_exit' EXIT

reclaim_stale_lock() {
  local lockdir=$1 expected_pid=$2 mutex="$1.reclaim" cur_pid
  mkdir "$mutex" 2>/dev/null || return 0
  cur_pid=""
  if [ -f "$lockdir/pid" ]; then
    cur_pid="$(tr -cd '0-9' <"$lockdir/pid" 2>/dev/null || true)"
  fi
  if [ "$expected_pid" = "empty" ]; then
    if [ -z "$cur_pid" ]; then
      rm -rf "$lockdir" 2>/dev/null || true
      log "reclaimed stale lock $lockdir (missing pid)"
    fi
  elif [ "$cur_pid" = "$expected_pid" ] && ! kill -0 "$cur_pid" 2>/dev/null; then
    rm -rf "$lockdir" 2>/dev/null || true
    log "reclaimed stale lock $lockdir (dead pid $expected_pid)"
  fi
  rmdir "$mutex" 2>/dev/null || true
}

lock_acquire() {
  local lockdir=$1 timeout="${SWG_LOCK_TIMEOUT:-10}" max_ticks ticks=0 empty_ticks=0 pid
  case "$timeout" in ''|*[!0-9]*) timeout=10 ;; esac
  max_ticks=$((timeout * 10))
  [ "$max_ticks" -ge 1 ] || max_ticks=1
  mkdir -p "${lockdir%/*}"

  while :; do
    if mkdir "$lockdir" 2>/dev/null; then
      printf '%s\n' "$$" >"$lockdir/pid"
      ACTIVE_LOCKS="$lockdir
$ACTIVE_LOCKS"
      return 0
    fi

    pid=""
    if [ -f "$lockdir/pid" ]; then
      pid="$(tr -cd '0-9' <"$lockdir/pid" 2>/dev/null || true)"
    fi
    if [ -n "$pid" ]; then
      empty_ticks=0
      if ! kill -0 "$pid" 2>/dev/null; then
        reclaim_stale_lock "$lockdir" "$pid"
        continue
      fi
    else
      empty_ticks=$((empty_ticks + 1))
      if [ "$empty_ticks" -ge 5 ]; then
        reclaim_stale_lock "$lockdir" "empty"
        empty_ticks=0
        continue
      fi
    fi

    ticks=$((ticks + 1))
    if [ "$ticks" -ge "$max_ticks" ]; then
      die "Another SWG on Mac operation is in progress (lock held at $lockdir${pid:+ by PID $pid})."
    fi
    sleep 0.1
  done
}

lock_release() {
  local lockdir=$1 owner rest="" line
  owner="$(cat "$lockdir/pid" 2>/dev/null || true)"
  if [ "$owner" = "$$" ]; then
    rm -rf "$lockdir" 2>/dev/null || true
  fi
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    [ "$line" = "$lockdir" ] || rest="$rest$line
"
  done <<EOF
$ACTIVE_LOCKS
EOF
  ACTIVE_LOCKS="$rest"
}

# --- JSON helper layer (ADR 0004: plutil on macOS, jq/python3 on Linux, JSON null forbidden)
JSON_TOOL=""
if command -v plutil >/dev/null 2>&1; then
  JSON_TOOL="plutil"
elif command -v jq >/dev/null 2>&1; then
  JSON_TOOL="jq"
elif command -v python3 >/dev/null 2>&1; then
  JSON_TOOL="python3"
else
  die "No JSON tool available (need plutil on macOS, or jq/python3 on Linux)."
fi

_json_validate_python3() {
  python3 - "$1" <<'PY'
import json, sys
def no_null(v):
    if v is None:
        return False
    if isinstance(v, dict):
        return all(no_null(x) for x in v.values())
    if isinstance(v, list):
        return all(no_null(x) for x in v)
    return True
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    data = json.load(fh)
sys.exit(0 if isinstance(data, dict) and no_null(data) else 1)
PY
}

JSON_VALIDATE_ERR=""
json_validate() {
  local f=$1 err="" rc=0
  JSON_VALIDATE_ERR=""
  [ -f "$f" ] && [ -r "$f" ] || { JSON_VALIDATE_ERR="file missing or unreadable"; return 1; }
  case "$JSON_TOOL" in
    plutil)
      # plutil -convert json validates JSON syntax (matching swtor-on-mac); converting to xml1 rejects JSON null
      err="$(plutil -convert json -o /dev/null "$f" 2>&1)" || rc=$?
      if [ "$rc" -ne 0 ]; then
        JSON_VALIDATE_ERR="plutil -convert json (exit $rc): ${err:-failed}"
        return 1
      fi
      rc=0
      err="$(plutil -convert xml1 -o - "$f" 2>&1)" || rc=$?
      if [ "$rc" -ne 0 ]; then
        JSON_VALIDATE_ERR="plutil -convert xml1 (exit $rc): ${err:-failed}"
        return 1
      fi
      return 0
      ;;
    jq)
      err="$(jq -e 'type == "object" and isempty(.. | select(. == null))' "$f" 2>&1)" || rc=$?
      if [ "$rc" -ne 0 ]; then
        JSON_VALIDATE_ERR="jq (exit $rc): ${err:-invalid JSON or contains null}"
        return 1
      fi
      return 0
      ;;
    python3)
      err="$(_json_validate_python3 "$f" 2>&1)" || rc=$?
      if [ "$rc" -ne 0 ]; then
        JSON_VALIDATE_ERR="python3 (exit $rc): ${err:-invalid JSON or contains null}"
        return 1
      fi
      return 0
      ;;
  esac
}

json_has() {
  local f=$1 kp=$2
  case "$JSON_TOOL" in
    plutil)
      plutil -type "$kp" "$f" >/dev/null 2>&1
      ;;
    jq)
      jq -e --arg kp "$kp" '
        ($kp | split(".")) as $p |
        try (reduce $p[] as $k (.; if type == "object" and has($k) then .[$k] else error("missing") end) | true)
        catch false
      ' "$f" >/dev/null 2>&1
      ;;
    python3)
      python3 - "$f" "$kp" <<'PY' >/dev/null 2>&1
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    cur = json.load(fh)
for k in sys.argv[2].split("."):
    if isinstance(cur, dict) and k in cur:
        cur = cur[k]
    else:
        sys.exit(1)
sys.exit(0)
PY
      ;;
  esac
}

json_get() {
  local f=$1 kp=$2
  case "$JSON_TOOL" in
    plutil)
      plutil -extract "$kp" raw -o - "$f" 2>/dev/null
      ;;
    jq)
      jq -r --arg kp "$kp" '
        ($kp | split(".")) as $p |
        reduce $p[] as $k (.; if type == "object" and has($k) then .[$k] else error("missing") end) |
        if type == "string" or type == "number" or type == "boolean" then tostring
        else error("not scalar") end
      ' "$f" 2>/dev/null
      ;;
    python3)
      python3 - "$f" "$kp" <<'PY' 2>/dev/null
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    cur = json.load(fh)
for k in sys.argv[2].split("."):
    if isinstance(cur, dict) and k in cur:
        cur = cur[k]
    else:
        sys.exit(1)
if isinstance(cur, bool):
    print("true" if cur else "false")
elif isinstance(cur, (str, int, float)):
    print(cur)
else:
    sys.exit(1)
PY
      ;;
  esac
}

json_get_or() {
  local f=$1 kp=$2 def=$3 val
  if val="$(json_get "$f" "$kp")"; then
    printf '%s\n' "$val"
  else
    printf '%s\n' "$def"
  fi
}

json_array_len() {
  local f=$1 kp=$2
  case "$JSON_TOOL" in
    plutil)
      [ "$(plutil -type "$kp" "$f" 2>/dev/null || true)" = "array" ] || return 1
      plutil -extract "$kp" raw -o - "$f" 2>/dev/null
      ;;
    jq)
      jq -r --arg kp "$kp" '
        ($kp | split(".")) as $p |
        reduce $p[] as $k (.; if type == "object" and has($k) then .[$k] else error("missing") end) |
        if type == "array" then length else error("not array") end
      ' "$f" 2>/dev/null
      ;;
    python3)
      python3 - "$f" "$kp" <<'PY' 2>/dev/null
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    cur = json.load(fh)
for k in sys.argv[2].split("."):
    if isinstance(cur, dict) and k in cur:
        cur = cur[k]
    else:
        sys.exit(1)
if isinstance(cur, list):
    print(len(cur))
else:
    sys.exit(1)
PY
      ;;
  esac
}

json_array_item() {
  local f=$1 kp=$2 idx=$3
  case "$JSON_TOOL" in
    plutil)
      plutil -extract "$kp.$idx" raw -o - "$f" 2>/dev/null
      ;;
    jq)
      jq -r --arg kp "$kp" --argjson idx "$idx" '
        ($kp | split(".")) as $p |
        reduce $p[] as $k (.; if type == "object" and has($k) then .[$k] else error("missing") end) |
        if type == "array" and $idx >= 0 and $idx < length then .[$idx] | tostring else error("bad idx") end
      ' "$f" 2>/dev/null
      ;;
    python3)
      python3 - "$f" "$kp" "$idx" <<'PY' 2>/dev/null
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    cur = json.load(fh)
for k in sys.argv[2].split("."):
    if isinstance(cur, dict) and k in cur:
        cur = cur[k]
    else:
        sys.exit(1)
i = int(sys.argv[3])
if isinstance(cur, list) and 0 <= i < len(cur):
    print(cur[i])
else:
    sys.exit(1)
PY
      ;;
  esac
}

# Pure awk JSON string escaper via ENVIRON (preserves backslashes, escapes all chars < 0x20)
json_quote() {
  SWG_JSON_STR="$1" LC_ALL=C awk 'BEGIN {
    for (i = 1; i < 32; i++) {
      c = sprintf("%c", i)
      if (i == 8) esc[c] = "\\b"
      else if (i == 9) esc[c] = "\\t"
      else if (i == 10) esc[c] = "\\n"
      else if (i == 12) esc[c] = "\\f"
      else if (i == 13) esc[c] = "\\r"
      else esc[c] = sprintf("\\u%04x", i)
    }
    s = ENVIRON["SWG_JSON_STR"]
    out = ""
    n = length(s)
    for (i = 1; i <= n; i++) {
      ch = substr(s, i, 1)
      if (ch == "\\") out = out "\\\\"
      else if (ch == "\"") out = out "\\\""
      else if (ch in esc) out = out esc[ch]
      else out = out ch
    }
    printf "\"%s\"", out
    exit
  }'
}

json_array_format() {
  local out="[" first=1 item q
  for item in ${1+"$@"}; do
    if [ "$first" -eq 0 ]; then out="$out, "; fi
    q="$(json_quote "$item")"
    out="${out}${q}"
    first=0
  done
  printf '%s]' "$out"
}

# --- Host / macOS / Rosetta / Mullion checks
macos_version() {
  if [ -n "$ROOT" ] && [ -n "${SWG_ON_MAC_MACOS_VERSION:-}" ]; then
    printf '%s\n' "$SWG_ON_MAC_MACOS_VERSION"
  elif command -v sw_vers >/dev/null 2>&1; then
    sw_vers -productVersion 2>/dev/null || echo "0.0"
  else
    echo "0.0"
  fi
}

mullion_supported() {
  local v maj min
  v="$(macos_version | LC_ALL=C tr -cd '0-9.')"
  IFS=. read -r maj min _ <<EOF
$v
EOF
  case "${maj:-}" in ''|*[!0-9]*) maj=0 ;; esac
  case "${min:-}" in ''|*[!0-9]*) min=0 ;; esac
  [ "$maj" -gt 26 ] || { [ "$maj" -eq 26 ] && [ "$min" -ge 4 ]; }
}

require_mullion_supported() {
  if ! mullion_supported; then
    die "Mullion (DirectX 12) requires macOS $MACOS_MULLION_MIN or later (this Mac runs $(macos_version))."
  fi
}

rosetta_ok() {
  if [ -n "$ROOT" ]; then
    [ -z "${SWG_TEST_NO_ROSETTA:-}" ] && return 0
    return 1
  fi
  [ "$(uname -s)" = "Darwin" ] || return 1
  /usr/bin/arch -x86_64 /usr/bin/true >/dev/null 2>&1
}

# --- Validation helpers (ADR 0004)
valid_bool() { [ "$1" = "true" ] || [ "$1" = "false" ]; }

valid_driver() { [ "$1" = "d9mt" ] || [ "$1" = "mullion" ]; }

valid_source() { [ "$1" = "installer" ] || [ "$1" = "linked" ]; }

valid_id() {
  case "$1" in
    ""|-*|*[!a-z0-9-]*) return 1 ;;
  esac
  [ "${#1}" -le 64 ]
}

valid_vram_profile() {
  case "$1" in
    auto|low|medium|high|ultra|unlimited) return 0 ;;
    *) return 1 ;;
  esac
}

valid_hud_position() {
  case "$1" in
    topleft|topcenter|topright|centerleft|centered|centerright|bottomleft|bottomcenter|bottomright) return 0 ;;
    *) return 1 ;;
  esac
}

valid_nonneg_int() {
  case "$1" in
    ""|*[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

valid_mouse_speed() {
  SWG_MOUSE_SPEED="$1" LC_ALL=C awk 'BEGIN {
    s = ENVIRON["SWG_MOUSE_SPEED"]
    if (s !~ /^[0-9]+(\.[0-9]+)?$/) exit 1
    exit !(s + 0 >= 0.1 && s + 0 <= 10.0)
  }'
}

# Validate launcher/directClient executable or workingDirectory per ADR 0004:
# either a relative POSIX path (no leading /, no .., no \) OR C:/... (no .., no \)
valid_entry_path() {
  local p=$1
  [ -n "$p" ] || return 1
  case "$p" in
    *$'\n'*|*$'\r'*|*\\*) return 1 ;;
  esac
  case "$p" in
    C:/*)
      local rest="${p#C:/}"
      [ -n "$rest" ] || return 1
      case "/$rest/" in
        */../*|*/./*) return 1 ;;
      esac
      return 0
      ;;
    /*|*:*)
      return 1
      ;;
    *)
      case "/$p/" in
        */../*|*/./*) return 1 ;;
      esac
      return 0
      ;;
  esac
}

# Slug derivation per ADR 0004:
# lowercase ASCII [a-z0-9] runs joined by '-', fallback "server", truncated to <= 60 chars
slugify_name() {
  local s
  s="$(printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z' | LC_ALL=C sed 's/[^a-z0-9][^a-z0-9]*/-/g; s/^-//; s/-$//')"
  if [ "${#s}" -gt 60 ]; then
    s="$(printf '%s' "$s" | cut -c1-60 | sed 's/-$//')"
  fi
  [ -n "$s" ] || s="server"
  printf '%s\n' "$s"
}

# Atomically reserve a unique server slug directory under $SERVERS_DIR (ADR 0004)
reserve_server_slug() {
  local base candidate n=2
  base="$(slugify_name "$1")"
  mkdir -p "$SERVERS_DIR"
  candidate="$base"
  while ! mkdir "$SERVERS_DIR/$candidate" 2>/dev/null; do
    candidate="${base}-${n}"
    if [ "${#candidate}" -gt 64 ]; then
      local trim=$((64 - ${#n} - 1))
      candidate="$(printf '%s' "$base" | cut -c1-"$trim" | sed 's/-$//')-${n}"
    fi
    n=$((n + 1))
  done
  printf '%s\n' "$candidate"
}

# --- Engine-agnostic helpers (ADR 0003)
engine_unix_libdir() {
  local arch="${1:-$ENGINE_ARCH}"
  echo "lib/wine/${arch}-unix"
}

engine_pe64_libdir() {
  local arch="${1:-$ENGINE_ARCH}"
  echo "lib/wine/${arch}-windows"
}

engine_loader() {
  local ed="${1:-$ENGINE_DIR}" arch="${2:-$ENGINE_ARCH}"
  if [ -f "$ed/bin/wine-preloader" ]; then
    echo "$ed/bin/wine-preloader"
  elif [ -f "$ed/$(engine_unix_libdir "$arch")/wine" ]; then
    echo "$ed/$(engine_unix_libdir "$arch")/wine"
  else
    echo ""
  fi
}

engine_ready() {
  local loader ntdll
  loader="$(engine_loader "$ENGINE_DIR" "$ENGINE_ARCH")"
  ntdll="$ENGINE_DIR/$(engine_unix_libdir "$ENGINE_ARCH")/ntdll.so"
  [ -x "$ENGINE_DIR/bin/wine" ] && [ -f "$ENGINE_DIR/.engine-stamp" ] &&
    [ -n "$loader" ] && [ -x "$loader" ] && [ -f "$ntdll" ] && [ -r "$ntdll" ]
}

# The bundle's ntdll.so link, relative to its Contents/MacOS. The loader looks for ntdll.so beside
# itself, and without it nothing starts.
gamemode_ntdll_link() {
  echo "../../../../../engines/$ENGINE_ID/$(engine_unix_libdir "$ENGINE_ARCH")/ntdll.so"
}

# gamemode_bundle_ok <bundle in $GAMEMODE_DIR>: it is complete and made for this engine and app
gamemode_bundle_ok() {
  local c="$1/Contents" loader
  loader="$(engine_loader "$ENGINE_DIR" "$ENGINE_ARCH")"
  [ -n "$loader" ] && [ -x "$c/MacOS/SWGGame" ] && cmp -s "$loader" "$c/MacOS/SWGGame" || return 1
  [ "$(readlink "$c/MacOS/ntdll.so" 2>/dev/null || true)" = "$(gamemode_ntdll_link)" ] || return 1
  [ -f "$c/MacOS/ntdll.so" ] && [ -r "$c/MacOS/ntdll.so" ] && [ -s "$c/Resources/app.icns" ] || return 1
  [ ! -f "$GAMEMODE_ICON" ] || cmp -s "$GAMEMODE_ICON" "$c/Resources/app.icns" || return 1
  grep -qF '<key>CFBundleIconFile</key><string>app.icns</string>' "$c/Info.plist" 2>/dev/null &&
    grep -qF "<key>CFBundleIdentifier</key><string>$GAMEMODE_ID</string>" "$c/Info.plist" &&
    grep -qF '<key>GCSupportsGameMode</key><true/>' "$c/Info.plist"
}

# False also for an older version's bundle (no icon, the old name or identifier) and for another
# icon than this app's, so ensure_engine makes it again.
gamemode_ready() {
  [ ! -e "$GAMEMODE_APP_OLD" ] && gamemode_bundle_ok "$GAMEMODE_APP"
}

# --- app.json state (locked, atomic, schemaVersion validated)
APP_ACTIVE_SERVER=""
APP_CHECK_UPDATES="true"

default_check_updates() {
  if [ "$CHANNEL" = "dev" ]; then echo "false"; else echo "true"; fi
}

load_app_json() {
  APP_ACTIVE_SERVER=""
  APP_CHECK_UPDATES="$(default_check_updates)"
  [ -f "$APP_JSON" ] || return 0

  json_validate "$APP_JSON" || die "Invalid or unreadable metadata file: $APP_JSON"
  local sv
  sv="$(json_get "$APP_JSON" schemaVersion 2>/dev/null || true)"
  valid_nonneg_int "$sv" || die "Invalid schemaVersion in $APP_JSON."
  if [ "$sv" -gt "$SCHEMA_VERSION" ]; then
    die "Unsupported schemaVersion $sv in $APP_JSON (this version supports schemaVersion $SCHEMA_VERSION)."
  fi
  [ "$sv" -eq "$SCHEMA_VERSION" ] || die "Invalid schemaVersion $sv in $APP_JSON."

  if json_has "$APP_JSON" activeServerId; then
    APP_ACTIVE_SERVER="$(json_get "$APP_JSON" activeServerId)"
  fi
  if json_has "$APP_JSON" checkForUpdates; then
    APP_CHECK_UPDATES="$(json_get "$APP_JSON" checkForUpdates)"
    valid_bool "$APP_CHECK_UPDATES" || die "Invalid checkForUpdates in $APP_JSON."
  fi
}

write_app_json() {
  local tmp="$APP_JSON.new.$$" err_line="" snippet=""
  if [ -n "$DRY" ]; then
    echo "[dry-run] write $APP_JSON"
    return 0
  fi
  mkdir -p "$SWG_APP_SUPPORT"
  {
    printf '{\n'
    printf '  "schemaVersion": %s,\n' "$SCHEMA_VERSION"
    if [ -n "$APP_ACTIVE_SERVER" ]; then
      printf '  "activeServerId": %s,\n' "$(json_quote "$APP_ACTIVE_SERVER")"
    fi
    printf '  "checkForUpdates": %s\n' "$APP_CHECK_UPDATES"
    printf '}\n'
  } >"$tmp"
  if ! json_validate "$tmp"; then
    err_line="$(printf '%s' "${JSON_VALIDATE_ERR:-unknown}" | tr '\n' ' ')"
    snippet="$(tr '\n' ' ' <"$tmp" 2>/dev/null | cut -c1-240 || true)"
    rm -f "$tmp"
    die "Internal error: generated invalid $APP_JSON ($err_line; head: $snippet)."
  fi
  chmod 644 "$tmp" && mv -f "$tmp" "$APP_JSON"
}

# --- instance.json state (single writer, locked, atomic, ADR 0004 schema)
INST_ID=""
INST_NAME=""
INST_SOURCE=""
INST_GAME_PATH=""
INST_LAUNCHER_EXE=""
INST_LAUNCHER_CWD=""
INST_LAUNCHER_ARGS=()
INST_HAS_DIRECT="false"
INST_DIRECT_EXE=""
INST_DIRECT_ENABLED="false"
INST_DIRECT_ARGS=()
INST_DRIVER="d9mt"
INST_RETINA="true"
INST_VSYNC="true"
INST_FPS_LIMIT="0"
INST_D9MT_VRAM="auto"
INST_MULLION_FORCE_SDR="true"
INST_GAME_MODE="true"
INST_NATIVE_FS="false"
INST_METAL_HUD="false"
INST_METAL_HUD_POS="topcenter"
INST_PHYS_KEYS="false"
INST_RAW_MOUSE="true"
INST_MOUSE_SPEED="1.0"
INST_DEBUG_LOG="false"
INST_PREFIX_MODE="isolated"
INST_PREFIX_ENGINE_ID=""
INST_PREFIX_ENGINE_ARCH=""
INST_PREFIX_D3DX="false"
INST_PREFIX_DRIVER_APPLIED=""
INST_PREFIX_UPDATED_AT=""
INST_CREATED_AT=""
INST_LAST_PLAYED_AT=""

reset_instance_vars() {
  INST_ID=""
  INST_NAME=""
  INST_SOURCE=""
  INST_GAME_PATH=""
  INST_LAUNCHER_EXE=""
  INST_LAUNCHER_CWD=""
  INST_LAUNCHER_ARGS=()
  INST_HAS_DIRECT="false"
  INST_DIRECT_EXE=""
  INST_DIRECT_ENABLED="false"
  INST_DIRECT_ARGS=()
  INST_DRIVER="d9mt"
  INST_RETINA="true"
  INST_VSYNC="true"
  INST_FPS_LIMIT="0"
  INST_D9MT_VRAM="auto"
  INST_MULLION_FORCE_SDR="true"
  INST_GAME_MODE="true"
  INST_NATIVE_FS="false"
  INST_METAL_HUD="false"
  INST_METAL_HUD_POS="topcenter"
  INST_PHYS_KEYS="false"
  INST_RAW_MOUSE="true"
  INST_MOUSE_SPEED="1.0"
  INST_DEBUG_LOG="$([ "$CHANNEL" = "dev" ] && echo true || echo false)"
  INST_PREFIX_MODE="isolated"
  INST_PREFIX_ENGINE_ID=""
  INST_PREFIX_ENGINE_ARCH=""
  INST_PREFIX_D3DX="false"
  INST_PREFIX_DRIVER_APPLIED=""
  INST_PREFIX_UPDATED_AT=""
  INST_CREATED_AT=""
  INST_LAST_PLAYED_AT=""
}

server_dir() { echo "$SERVERS_DIR/$1"; }
server_json() { echo "$SERVERS_DIR/$1/instance.json"; }
server_lock() { echo "$SERVERS_DIR/$1/.lock"; }
server_prefix() { echo "$SERVERS_DIR/$1/prefix"; }
server_runtime() { echo "$SERVERS_DIR/$1/runtime"; }
server_shaders() { echo "$SHADERS_DIR/$1"; }
server_logs() { echo "$SWG_LOGS/servers/$1"; }

resolved_game_path() {
  if [ "$INST_SOURCE" = "installer" ]; then
    echo "$SERVERS_DIR/$INST_ID/game"
  else
    echo "$INST_GAME_PATH"
  fi
}

load_instance() {
  local id=$1 f sv n i
  valid_id "$id" || die "Invalid server instance id: $id"
  f="$(server_json "$id")"
  [ -f "$f" ] || die "Server instance not found: $id"
  json_validate "$f" || die "Invalid or unreadable instance metadata: $f"

  sv="$(json_get "$f" schemaVersion 2>/dev/null || true)"
  valid_nonneg_int "$sv" || die "Invalid schemaVersion in $f."
  if [ "$sv" -gt "$SCHEMA_VERSION" ]; then
    die "Unsupported schemaVersion $sv in $f (this version supports schemaVersion $SCHEMA_VERSION)."
  fi
  [ "$sv" -eq "$SCHEMA_VERSION" ] || die "Invalid schemaVersion $sv in $f."

  reset_instance_vars
  INST_ID="$(json_get "$f" id 2>/dev/null || true)"
  [ "$INST_ID" = "$id" ] || die "Instance id mismatch in $f (expected $id, got ${INST_ID:-<missing>})."
  INST_NAME="$(json_get "$f" displayName 2>/dev/null || true)"
  [ -n "$INST_NAME" ] || die "Missing displayName in $f."
  INST_SOURCE="$(json_get "$f" source 2>/dev/null || true)"
  valid_source "$INST_SOURCE" || die "Invalid source in $f: ${INST_SOURCE:-<missing>}."

  if [ "$INST_SOURCE" = "installer" ]; then
    if json_has "$f" gamePath; then
      die "Invalid $f: gamePath is forbidden when source is \"installer\"."
    fi
    INST_GAME_PATH=""
  else
    json_has "$f" gamePath || die "Invalid $f: gamePath is required when source is \"linked\"."
    INST_GAME_PATH="$(json_get "$f" gamePath)"
    case "$INST_GAME_PATH" in
      /*) ;;
      *) die "Invalid $f: gamePath must be an absolute POSIX path." ;;
    esac
  fi

  if json_has "$f" launcher.executable; then
    INST_LAUNCHER_EXE="$(json_get "$f" launcher.executable)"
    valid_entry_path "$INST_LAUNCHER_EXE" || die "Invalid launcher.executable in $f: $INST_LAUNCHER_EXE"
  fi
  if json_has "$f" launcher.workingDirectory; then
    INST_LAUNCHER_CWD="$(json_get "$f" launcher.workingDirectory)"
    valid_entry_path "$INST_LAUNCHER_CWD" || die "Invalid launcher.workingDirectory in $f: $INST_LAUNCHER_CWD"
  fi
  n="$(json_array_len "$f" launcher.arguments 2>/dev/null || echo 0)"
  i=0
  while [ "$i" -lt "$n" ]; do
    INST_LAUNCHER_ARGS[${#INST_LAUNCHER_ARGS[@]}]="$(json_array_item "$f" launcher.arguments "$i")"
    i=$((i + 1))
  done

  if json_has "$f" directClient; then
    INST_HAS_DIRECT="true"
    INST_DIRECT_EXE="$(json_get "$f" directClient.executable 2>/dev/null || true)"
    valid_entry_path "$INST_DIRECT_EXE" || die "Invalid directClient.executable in $f."
    INST_DIRECT_ENABLED="$(json_get_or "$f" directClient.enabled false)"
    valid_bool "$INST_DIRECT_ENABLED" || die "Invalid directClient.enabled in $f."
    n="$(json_array_len "$f" directClient.arguments 2>/dev/null || echo 0)"
    i=0
    while [ "$i" -lt "$n" ]; do
      INST_DIRECT_ARGS[${#INST_DIRECT_ARGS[@]}]="$(json_array_item "$f" directClient.arguments "$i")"
      i=$((i + 1))
    done
  fi

  INST_DRIVER="$(json_get "$f" driver 2>/dev/null || true)"
  valid_driver "$INST_DRIVER" || die "Invalid driver in $f: ${INST_DRIVER:-<missing>}."

  INST_RETINA="$(json_get_or "$f" settings.graphics.retinaMode true)"
  INST_VSYNC="$(json_get_or "$f" settings.graphics.vsync true)"
  INST_FPS_LIMIT="$(json_get_or "$f" settings.graphics.frameRateLimit 0)"
  INST_D9MT_VRAM="$(json_get_or "$f" settings.graphics.d9mt.videoMemoryProfile auto)"
  INST_MULLION_FORCE_SDR="$(json_get_or "$f" settings.graphics.mullion.forceSdrOutput true)"
  INST_GAME_MODE="$(json_get_or "$f" settings.game.gameMode true)"
  INST_NATIVE_FS="$(json_get_or "$f" settings.game.nativeFullscreen false)"
  INST_METAL_HUD="$(json_get_or "$f" settings.game.metalHud false)"
  INST_METAL_HUD_POS="$(json_get_or "$f" settings.game.metalHudPosition topcenter)"
  INST_PHYS_KEYS="$(json_get_or "$f" settings.keyboard.physicalKeyboard false)"
  INST_RAW_MOUSE="$(json_get_or "$f" settings.mouse.rawMouseLook true)"
  INST_MOUSE_SPEED="$(json_get_or "$f" settings.mouse.mouseLookSpeed 1.0)"
  INST_DEBUG_LOG="$(json_get_or "$f" settings.troubleshooting.debugLogging false)"

  valid_bool "$INST_RETINA" || die "Invalid settings.graphics.retinaMode in $f."
  valid_bool "$INST_VSYNC" || die "Invalid settings.graphics.vsync in $f."
  valid_nonneg_int "$INST_FPS_LIMIT" || die "Invalid settings.graphics.frameRateLimit in $f."
  valid_vram_profile "$INST_D9MT_VRAM" || die "Invalid settings.graphics.d9mt.videoMemoryProfile in $f."
  valid_bool "$INST_MULLION_FORCE_SDR" || die "Invalid settings.graphics.mullion.forceSdrOutput in $f."
  valid_bool "$INST_GAME_MODE" || die "Invalid settings.game.gameMode in $f."
  valid_bool "$INST_NATIVE_FS" || die "Invalid settings.game.nativeFullscreen in $f."
  valid_bool "$INST_METAL_HUD" || die "Invalid settings.game.metalHud in $f."
  valid_hud_position "$INST_METAL_HUD_POS" || die "Invalid settings.game.metalHudPosition in $f."
  valid_bool "$INST_PHYS_KEYS" || die "Invalid settings.keyboard.physicalKeyboard in $f."
  valid_bool "$INST_RAW_MOUSE" || die "Invalid settings.mouse.rawMouseLook in $f."
  valid_mouse_speed "$INST_MOUSE_SPEED" || die "Invalid settings.mouse.mouseLookSpeed in $f."
  valid_bool "$INST_DEBUG_LOG" || die "Invalid settings.troubleshooting.debugLogging in $f."

  INST_PREFIX_MODE="$(json_get_or "$f" prefix.mode isolated)"
  [ "$INST_PREFIX_MODE" = "isolated" ] || die "Unsupported prefix.mode in $f: $INST_PREFIX_MODE."
  INST_PREFIX_ENGINE_ID="$(json_get_or "$f" prefix.engineId "")"
  INST_PREFIX_ENGINE_ARCH="$(json_get_or "$f" prefix.engineArch "")"
  INST_PREFIX_D3DX="$(json_get_or "$f" prefix.d3dxInstalled false)"
  INST_PREFIX_DRIVER_APPLIED="$(json_get_or "$f" prefix.driverApplied "")"
  INST_PREFIX_UPDATED_AT="$(json_get_or "$f" prefix.updatedAt "")"

  INST_CREATED_AT="$(json_get "$f" createdAt 2>/dev/null || true)"
  [ -n "$INST_CREATED_AT" ] || die "Missing createdAt in $f."
  INST_LAST_PLAYED_AT="$(json_get_or "$f" lastPlayedAt "")"
}

write_instance() {
  local f tmp largs_json dargs_json err_line="" snippet=""
  f="$(server_json "$INST_ID")"
  tmp="$f.new.$$"
  if [ -n "$DRY" ]; then
    echo "[dry-run] write $f"
    return 0
  fi

  if [ "${#INST_LAUNCHER_ARGS[@]}" -gt 0 ]; then
    largs_json="$(json_array_format "${INST_LAUNCHER_ARGS[@]}")"
  else
    largs_json="[]"
  fi
  if [ "${#INST_DIRECT_ARGS[@]}" -gt 0 ]; then
    dargs_json="$(json_array_format "${INST_DIRECT_ARGS[@]}")"
  else
    dargs_json="[]"
  fi

  mkdir -p "$(server_dir "$INST_ID")"
  {
    printf '{\n'
    printf '  "schemaVersion": %s,\n' "$SCHEMA_VERSION"
    printf '  "id": %s,\n' "$(json_quote "$INST_ID")"
    printf '  "displayName": %s,\n' "$(json_quote "$INST_NAME")"
    printf '  "source": %s,\n' "$(json_quote "$INST_SOURCE")"
    if [ "$INST_SOURCE" = "linked" ]; then
      printf '  "gamePath": %s,\n' "$(json_quote "$INST_GAME_PATH")"
    fi
    printf '  "launcher": {\n'
    if [ -n "$INST_LAUNCHER_EXE" ]; then
      printf '    "executable": %s,\n' "$(json_quote "$INST_LAUNCHER_EXE")"
    fi
    if [ -n "$INST_LAUNCHER_CWD" ]; then
      printf '    "workingDirectory": %s,\n' "$(json_quote "$INST_LAUNCHER_CWD")"
    fi
    printf '    "arguments": %s\n' "$largs_json"
    printf '  },\n'
    if [ "$INST_HAS_DIRECT" = "true" ] && [ -n "$INST_DIRECT_EXE" ]; then
      printf '  "directClient": {\n'
      printf '    "executable": %s,\n' "$(json_quote "$INST_DIRECT_EXE")"
      printf '    "arguments": %s,\n' "$dargs_json"
      printf '    "enabled": %s\n' "$INST_DIRECT_ENABLED"
      printf '  },\n'
    fi
    printf '  "driver": %s,\n' "$(json_quote "$INST_DRIVER")"
    printf '  "settings": {\n'
    printf '    "graphics": {\n'
    printf '      "retinaMode": %s,\n' "$INST_RETINA"
    printf '      "vsync": %s,\n' "$INST_VSYNC"
    printf '      "frameRateLimit": %s,\n' "$INST_FPS_LIMIT"
    printf '      "d9mt": {\n'
    printf '        "videoMemoryProfile": %s\n' "$(json_quote "$INST_D9MT_VRAM")"
    printf '      },\n'
    printf '      "mullion": {\n'
    printf '        "forceSdrOutput": %s\n' "$INST_MULLION_FORCE_SDR"
    printf '      }\n'
    printf '    },\n'
    printf '    "game": {\n'
    printf '      "gameMode": %s,\n' "$INST_GAME_MODE"
    printf '      "nativeFullscreen": %s,\n' "$INST_NATIVE_FS"
    printf '      "metalHud": %s,\n' "$INST_METAL_HUD"
    printf '      "metalHudPosition": %s\n' "$(json_quote "$INST_METAL_HUD_POS")"
    printf '    },\n'
    printf '    "keyboard": {\n'
    printf '      "physicalKeyboard": %s\n' "$INST_PHYS_KEYS"
    printf '    },\n'
    printf '    "mouse": {\n'
    printf '      "rawMouseLook": %s,\n' "$INST_RAW_MOUSE"
    printf '      "mouseLookSpeed": %s\n' "$INST_MOUSE_SPEED"
    printf '    },\n'
    printf '    "troubleshooting": {\n'
    printf '      "debugLogging": %s\n' "$INST_DEBUG_LOG"
    printf '    }\n'
    printf '  },\n'
    printf '  "prefix": {\n'
    printf '    "mode": %s,\n' "$(json_quote "$INST_PREFIX_MODE")"
    if [ -n "$INST_PREFIX_ENGINE_ID" ]; then
      printf '    "engineId": %s,\n' "$(json_quote "$INST_PREFIX_ENGINE_ID")"
    fi
    if [ -n "$INST_PREFIX_ENGINE_ARCH" ]; then
      printf '    "engineArch": %s,\n' "$(json_quote "$INST_PREFIX_ENGINE_ARCH")"
    fi
    if [ -n "$INST_PREFIX_DRIVER_APPLIED" ]; then
      printf '    "driverApplied": %s,\n' "$(json_quote "$INST_PREFIX_DRIVER_APPLIED")"
    fi
    if [ -n "$INST_PREFIX_UPDATED_AT" ]; then
      printf '    "updatedAt": %s,\n' "$(json_quote "$INST_PREFIX_UPDATED_AT")"
    fi
    printf '    "d3dxInstalled": %s\n' "$INST_PREFIX_D3DX"
    printf '  },\n'
    if [ -n "$INST_LAST_PLAYED_AT" ]; then
      printf '  "createdAt": %s,\n' "$(json_quote "$INST_CREATED_AT")"
      printf '  "lastPlayedAt": %s\n' "$(json_quote "$INST_LAST_PLAYED_AT")"
    else
      printf '  "createdAt": %s\n' "$(json_quote "$INST_CREATED_AT")"
    fi
    printf '}\n'
  } >"$tmp"

  if ! json_validate "$tmp"; then
    err_line="$(printf '%s' "${JSON_VALIDATE_ERR:-unknown}" | tr '\n' ' ')"
    snippet="$(tr '\n' ' ' <"$tmp" 2>/dev/null | cut -c1-240 || true)"
    rm -f "$tmp"
    die "Internal error: generated invalid $f ($err_line; head: $snippet)."
  fi
  chmod 644 "$tmp" && mv -f "$tmp" "$f"
}

# --- Authoritative prefix/.engine-stamp reader/writer (ADR 0004)
STAMP_ENGINE_ID=""
STAMP_ENGINE_ARCH=""
STAMP_DRIVER_APPLIED=""
STAMP_D3DX_INSTALLED=""

read_prefix_stamp() {
  local stamp="$1/.engine-stamp" k v
  STAMP_ENGINE_ID=""
  STAMP_ENGINE_ARCH=""
  STAMP_DRIVER_APPLIED=""
  STAMP_D3DX_INSTALLED=""
  [ -f "$stamp" ] || return 1
  while IFS='=' read -r k v; do
    case "$k" in
      engine_id) STAMP_ENGINE_ID=$v ;;
      engine_arch) STAMP_ENGINE_ARCH=$v ;;
      driver_applied) STAMP_DRIVER_APPLIED=$v ;;
      d3dx_installed) STAMP_D3DX_INSTALLED=$v ;;
    esac
  done <"$stamp"
  [ -n "$STAMP_ENGINE_ID" ] && [ -n "$STAMP_ENGINE_ARCH" ]
}

write_prefix_stamp() {
  local prefix=$1 driver=$2 d3dx=$3 now
  now="$(utc_now)"
  put_atomic "$prefix/.engine-stamp" 644 <<EOF
engine_id=$ENGINE_ID
engine_arch=$ENGINE_ARCH
driver_applied=$driver
d3dx_installed=$d3dx
updated_at=$now
EOF
  INST_PREFIX_ENGINE_ID="$ENGINE_ID"
  INST_PREFIX_ENGINE_ARCH="$ENGINE_ARCH"
  INST_PREFIX_DRIVER_APPLIED="$driver"
  INST_PREFIX_D3DX="$d3dx"
  INST_PREFIX_UPDATED_AT="$now"
}

prefix_state_of() {
  local id=$1 p
  p="$(server_prefix "$id")"
  if [ ! -d "$p" ]; then
    echo "missing"
    return 0
  fi
  if ! read_prefix_stamp "$p"; then
    echo "stamp-missing"
    return 0
  fi
  if [ "$STAMP_ENGINE_ID" != "$ENGINE_ID" ] || [ "$STAMP_ENGINE_ARCH" != "$ENGINE_ARCH" ]; then
    echo "engine-mismatch"
    return 0
  fi
  if [ "$STAMP_DRIVER_APPLIED" != "$INST_DRIVER" ]; then
    echo "needs-repair"
    return 0
  fi
  if [ "$INST_DRIVER" = "d9mt" ] && [ "$STAMP_D3DX_INSTALLED" != "true" ]; then
    echo "needs-repair"
    return 0
  fi
  echo "ready"
}

# --- Per-server runtime generation (servers/<id>/runtime/env and d9mt.conf)
write_server_runtime() {
  local rdir shaders logdir hud_line dbg_line drv_block compatdb dlloverrides mcfg
  rdir="$(server_runtime "$INST_ID")"
  shaders="$(server_shaders "$INST_ID")"
  logdir="$(server_logs "$INST_ID")"

  [ -n "$DRY" ] || mkdir -p "$rdir"

  # d9mt.conf (always generated from instance.json so switching back to d9mt is ready)
  {
    echo "# SWG on Mac d9mt config for $INST_ID (derived from instance.json)"
    if [ "$INST_VSYNC" = "true" ]; then
      echo "d3d9.presentInterval = 1"
    else
      echo "# d3d9.presentInterval = 1   (vsync is off in Settings)"
    fi
    echo "d9mt.writeOnlyDirect = False"
    echo "d9mt.memoryProfile = $INST_D9MT_VRAM"
  } | put_atomic "$rdir/d9mt.conf" 644

  if [ "$INST_METAL_HUD" = "true" ]; then
    hud_line="MTL_HUD_ENABLED=1
MTL_HUD_ALIGNMENT=\"$INST_METAL_HUD_POS\""
  else
    hud_line="#MTL_HUD_ENABLED=1   (off in Settings)"
  fi

  if [ "$INST_DEBUG_LOG" = "true" ]; then
    dbg_line="SWG_DEBUG_LOGGING=1
WINEDEBUG=+timestamp,+pid,err+all,fixme+all,warn+seh,+loaddll,+threadname
DXVK_LOG_LEVEL=info
D9MT_PROFILE=1
D9MT_HITCH_MS=50
D9MT_MEMSTATS=1"
  else
    dbg_line="SWG_DEBUG_LOGGING=0
WINEDEBUG=-all
DXVK_LOG_LEVEL=warn"
  fi

  if [ "$INST_DRIVER" = "mullion" ]; then
    compatdb="v=5
name=swg-on-mac;exe=*;dxgi=dxmt"
    dlloverrides="winemenubuilder.exe=d;d3d9=b"
    mcfg=""
    if [ "$INST_MULLION_FORCE_SDR" = "true" ]; then
      mcfg="dxgi.forceSdr=True"
    else
      mcfg="dxgi.forceSdr=False"
    fi
    if [ "$INST_FPS_LIMIT" -gt 0 ]; then
      mcfg="${mcfg};d3d12.preferredMaxFrameRate=$INST_FPS_LIMIT"
    fi
    drv_block="# Mullion (DirectX 12 -> Metal) isolated shader cache and options
MULLION_SHADER_CACHE_PATH=\"$shaders/mullion\"
MULLION_CONFIG=\"$mcfg\"
SWG_MULLION_FORCE_SDR=$([ "$INST_MULLION_FORCE_SDR" = "true" ] && echo 1 || echo 0)"
  else
    compatdb="v=5
name=swg-on-mac;exe=*;dxgi=wined3d"
    dlloverrides="winemenubuilder.exe=d;d3d9=n,b;d3dx9_31=n,b"
    drv_block="# d9mt (DirectX 9 -> Metal) isolated shader caches and config
DXVK_CONFIG_FILE=\"$rdir/d9mt.conf\"
D9MT_AIR_CACHE=\"$shaders/d9mt/air-cache.sqlite3\"
D9MT_PSO_ARCHIVE_DIR=\"$shaders/d9mt/pso\"
D9MT_STATE_CACHE=\"$shaders/d9mt/state\"
D9MT_MEMORY_PROFILE=\"$INST_D9MT_VRAM\""
  fi

  {
    echo "# SWG on Mac $VERSION runtime env for server '$INST_ID' (derived from instance.json)"
    echo "SWG_ON_MAC_VERSION=\"$VERSION\""
    echo "SWG_SERVER_ID=\"$INST_ID\""
    echo "SWG_ENGINE=\"$ENGINE_DIR\""
    echo "SWG_ENGINE_ID=\"$ENGINE_ID\""
    echo "SWG_ENGINE_ARCH=\"$ENGINE_ARCH\""
    echo "SWG_PREFIX=\"$(server_prefix "$INST_ID")\""
    echo "SWG_DRIVER=\"$INST_DRIVER\""
    echo "SWG_LOG_DIR=\"$logdir\""
    echo "SWG_HELPERS_DIR=\"$RES/helpers\""
    echo "SWG_USER_TMP=\"$USER_TMP\""
    if [ -n "$ROOT" ]; then
      echo "SWG_ON_MAC_ROOT=\"$ROOT\""
      echo "SWG_HOME=\"$H\""
    fi
    echo ""
    echo "WINEMSYNC=1"
    echo "WINEDLLOVERRIDES=\"$dlloverrides\""
    printf "WINE_COMPATDB='%s'\n" "$compatdb"
    echo ""
    echo "$drv_block"
    echo ""
    echo "SWG_FPS_LIMIT=$INST_FPS_LIMIT"
    echo "SWG_VSYNC=$([ "$INST_VSYNC" = "true" ] && echo 1 || echo 0)"
    echo "SWG_NATIVE_FULLSCREEN=$([ "$INST_NATIVE_FS" = "true" ] && echo 1 || echo 0)"
    echo "# The bundle also names the game in the Dock and Cmd+Tab, with Game Mode off too"
    echo "SWG_GAME_MODE=$([ "$INST_GAME_MODE" = "true" ] && echo 1 || echo 0)"
    echo "SWG_GAMEMODE_APP=\"$GAMEMODE_APP\""
    echo "SWG_GAMEMODE_EXE=\"SWGGame\""
    echo "SWG_GAMEMODE_ID=\"$GAMEMODE_ID\""
    echo "$hud_line"
    echo "$dbg_line"
  } | put_atomic "$rdir/env" 644
}

# --- Direct Wine registry editing (user.reg) & Wine execution helpers
set_reg() {
  local prefix=$1 key=$2 name=$3 val=$4 reg="$1/user.reg"
  [ -f "$reg" ] || return 0
  if [ -n "$DRY" ]; then
    echo "[dry-run] $name=$val under $key in $reg"
    return 0
  fi
  K="[$key]" N="\"$name\"=" V="$val" T="$(date +%s)" awk '
    BEGIN { k = ENVIRON["K"]; n = ENVIRON["N"]; line = n "\"" ENVIRON["V"] "\"" }
    index($0, "[") == 1 {
      if (pending) { print line; pending = 0 }
      insec = (substr($0, 1, length(k)) == k && (length($0) == length(k) || substr($0, length(k) + 1, 1) == " "))
      if (insec) { found = 1; pending = 1 }
      print; next
    }
    insec && index($0, n) == 1 { next }
    pending && index($0, "#time=") == 1 { print; next }
    pending { print line; pending = 0 }
    { print }
    END {
      if (pending) print line
      if (!found) { print ""; print k " " ENVIRON["T"]; print line }
    }' "$reg" >"$reg.new.$$" && mv -f "$reg.new.$$" "$reg"
}

apply_prefix_registry() {
  local prefix=$1
  [ -f "$prefix/user.reg" ] || return 0
  set_reg "$prefix" 'Software\\Wine\\Mac Driver' RetinaMode "$([ "$INST_RETINA" = "true" ] && echo y || echo n)"
  set_reg "$prefix" 'Software\\Wine\\Mac Driver' PhysicalKeyboard "$([ "$INST_PHYS_KEYS" = "true" ] && echo y || echo n)"
  set_reg "$prefix" 'Software\\Wine\\Mac Driver' RawMouseWhenCursorHidden "$([ "$INST_RAW_MOUSE" = "true" ] && echo y || echo n)"
  set_reg "$prefix" 'Software\\Wine\\Mac Driver' IgnoreStaleCursorWarps "$([ "$INST_RAW_MOUSE" = "true" ] && echo y || echo n)"
  set_reg "$prefix" 'Software\\Wine\\Mac Driver' RawMouseGameControllerScale "$INST_MOUSE_SPEED"
  set_reg "$prefix" 'Software\\Wine\\Mac Driver' NativeFullscreen "$([ "$INST_NATIVE_FS" = "true" ] && echo y || echo n)"
  set_reg "$prefix" 'Software\\Wine\\X11 Driver' EmulateModeset y
  set_reg "$prefix" 'Control Panel\\Mouse' MouseSpeed 0
  if [ "$INST_DRIVER" = "d9mt" ]; then
    set_reg "$prefix" 'Software\\Wine\\DllOverrides' d3d9 native,builtin
    set_reg "$prefix" 'Software\\Wine\\DllOverrides' d3dx9_31 native,builtin
  else
    set_reg "$prefix" 'Software\\Wine\\DllOverrides' d3d9 builtin
  fi
}

wine_in_prefix() {
  local prefix=$1
  shift
  if [ -n "$DRY" ]; then
    echo "[dry-run] wine (prefix=$prefix) $*"
    return 0
  fi
  [ -x "$ENGINE_DIR/bin/wine" ] || die "Wine engine is not installed at $ENGINE_DIR. Run setup-engine first."
  log "+ wine (prefix=$prefix) $*"
  env -u WINELOADER -u WINESERVER -u WINEDLLOVERRIDES -u WINEDLLPATH -u DYLD_FALLBACK_LIBRARY_PATH \
    -u SWG_APP_ICON -u SWG_APP_NAME -u SWG_APP_BUNDLE -u SWG_APP_BUNDLE_ID \
    HOME="$H" \
    WINEPREFIX="$prefix" \
    WINEDEBUG=-all \
    WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
    WINE_COMPATDB=$'v=5\nname=swg-on-mac;exe=*;dxgi=wined3d' \
    "$ENGINE_DIR/bin/wine" "$@" </dev/null >>"$LOGFILE" 2>&1
}

stop_prefix_wine() {
  local prefix=$1
  [ -z "$DRY" ] || { echo "[dry-run] wineserver -k (prefix=$prefix)"; return 0; }
  [ -d "$prefix" ] && [ -x "$ENGINE_DIR/bin/wineserver" ] || return 0
  HOME="$H" WINEPREFIX="$prefix" "$ENGINE_DIR/bin/wineserver" -k >>"$LOGFILE" 2>&1 || true
  HOME="$H" WINEPREFIX="$prefix" "$ENGINE_DIR/bin/wineserver" -w >>"$LOGFILE" 2>&1 || true
}

# --- Verified archive download helper (engine tarball)
is_xz_archive() {
  [ "$(head -c 6 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "fd377a585a00" ]
}

fetch_verified() {
  local url=$1 sha=$2 size=$3 label=$4 fallback_url=${5:-} fname dst tmp try cur_url hdr=()
  fname="${url##*/}"
  dst="$DOWNLOADS_DIR/$fname"
  if [ -f "$dst" ] && [ "$(sha256_file "$dst")" = "$sha" ]; then
    FETCHED="$dst"
    return 0
  fi
  if [ -n "$DRY" ]; then
    echo "[dry-run] download $label ($url)"
    FETCHED="$dst"
    return 0
  fi
  mkdir -p "$DOWNLOADS_DIR"
  tmp="$dst.part"

  for cur_url in "$url" "$fallback_url"; do
    [ -n "$cur_url" ] || continue
    hdr=()
    if [ "$cur_url" = "$fallback_url" ] && [ -n "$fallback_url" ]; then
      hdr=(-H "Accept: application/octet-stream")
    fi
    for try in 1 2 3; do
      if [ -f "$tmp" ] && { [ "$(file_size "$tmp")" -gt "$size" ] || ! is_xz_archive "$tmp"; }; then
        rm -f "$tmp"
      fi
      curl -fsSL --connect-timeout 20 --speed-limit 10240 --speed-time 60 -C - ${hdr[@]+"${hdr[@]}"} \
        -o "$tmp" "$cur_url" >>"$LOGFILE" 2>&1 &
      local pid=$!
      while kill -0 "$pid" 2>/dev/null; do
        echo "@progress $label $(file_size "$tmp") $size"
        sleep 1
      done
      if wait "$pid" && [ -f "$tmp" ] && [ "$(sha256_file "$tmp")" = "$sha" ]; then
        mv -f "$tmp" "$dst"
        FETCHED="$dst"
        return 0
      fi
      [ "$try" -eq 3 ] || sleep 2
    done
  done
  rm -f "$tmp"
  die "Failed to download and verify $label (expected SHA-256 $sha)."
}

# --- Engine setup and Game Mode bundle assembly (ADR 0003)
# macOS's Game Mode banner looks the bundle's icon up in LaunchServices by its identifier, so the
# finished bundle is registered there. Without an icon to copy no bundle is made at all: macOS would
# keep "no icon" for its identifier for good. A bundle that is ready is left alone, and a new one
# takes its place only when it is complete: otherwise this only warns, and wine-wrapper.sh starts the
# game without Game Mode.
assemble_gamemode() {
  local loader ntdll new_app
  loader="$(engine_loader "$ENGINE_DIR" "$ENGINE_ARCH")"
  [ -n "$loader" ] && [ -f "$loader" ] || die "Engine loader not found under $ENGINE_DIR."
  ! gamemode_ready || return 0
  ntdll="$ENGINE_DIR/$(engine_unix_libdir "$ENGINE_ARCH")/ntdll.so"

  step "Assembling Game Mode bundle for $ENGINE_ID"
  if [ -n "$DRY" ]; then
    echo "[dry-run] assemble $GAMEMODE_APP from $loader"
    [ ! -e "$GAMEMODE_APP_OLD" ] || echo "[dry-run] remove $GAMEMODE_APP_OLD"
    return 0
  fi
  if [ ! -s "$GAMEMODE_ICON" ]; then
    warn "No Game Mode bundle: $GAMEMODE_ICON is missing."
    return 0
  fi
  if [ ! -f "$ntdll" ] || [ ! -r "$ntdll" ]; then
    warn "No new Game Mode bundle: $ntdll is missing or unreadable."
    return 0
  fi
  mkdir -p "$GAMEMODE_DIR"
  new_app="$GAMEMODE_DIR/.new.$$"
  rm -rf "$new_app"
  mkdir -p "$new_app/Contents/MacOS" "$new_app/Contents/Resources"
  cp "$GAMEMODE_ICON" "$new_app/Contents/Resources/app.icns"

  put_atomic "$new_app/Contents/Info.plist" 644 <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>SWGGame</string>
	<key>CFBundleIconFile</key><string>app.icns</string>
	<key>CFBundleIdentifier</key><string>$GAMEMODE_ID</string>
	<key>CFBundleName</key><string>Star Wars Galaxies</string>
	<key>CFBundleDisplayName</key><string>Star Wars Galaxies</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleShortVersionString</key><string>$VERSION</string>
	<key>CFBundleVersion</key><string>$VERSION</string>
	<key>LSApplicationCategoryType</key><string>public.app-category.role-playing-games</string>
	<key>LSSupportsGameMode</key><true/>
	<key>GCSupportsGameMode</key><true/>
</dict>
</plist>
EOF

  if [ "$(uname -s)" = "Darwin" ]; then
    cp -c "$loader" "$new_app/Contents/MacOS/SWGGame" 2>/dev/null || cp "$loader" "$new_app/Contents/MacOS/SWGGame"
  else
    cp "$loader" "$new_app/Contents/MacOS/SWGGame"
  fi
  chmod 755 "$new_app/Contents/MacOS/SWGGame"
  ln -s "$(gamemode_ntdll_link)" "$new_app/Contents/MacOS/ntdll.so"
  printf 'engine_id=%s\nengine_arch=%s\nloader=%s\n' "$ENGINE_ID" "$ENGINE_ARCH" "$loader" \
    | put_atomic "$new_app/Contents/.source" 644

  if ! gamemode_bundle_ok "$new_app"; then
    rm -rf "$new_app"
    warn "No new Game Mode bundle: the assembled one is incomplete."
    return 0
  fi
  rm -rf "$GAMEMODE_APP"
  mv "$new_app" "$GAMEMODE_APP"
  if [ -x "$LSREGISTER" ]; then
    run "$LSREGISTER" -f "$GAMEMODE_APP" >/dev/null 2>&1 || log "could not register $GAMEMODE_APP with LaunchServices"
  fi
  retire_old_gamemode
}

# Remove an older version's bundle and its LaunchServices entry. The links wine-wrapper.sh made to
# its loader get the new bundle's: a server launcher that is still running starts its game through
# them. A failure is only logged, the next launch tries again.
retire_old_gamemode() {
  local link
  [ -e "$GAMEMODE_APP_OLD" ] || return 0
  for link in "$USER_TMP"winetemp-*/wine; do
    [ "$(readlink "$link" 2>/dev/null || true)" = "$GAMEMODE_APP_OLD/Contents/MacOS/SWGGame" ] || continue
    run ln -sfn "$GAMEMODE_APP/Contents/MacOS/SWGGame" "$link" || log "could not update $link"
  done
  if [ -x "$LSREGISTER" ]; then
    run "$LSREGISTER" -u "$GAMEMODE_APP_OLD" >/dev/null 2>&1 || log "could not unregister $GAMEMODE_APP_OLD"
  fi
  run rm -rf "$GAMEMODE_APP_OLD" || log "could not remove $GAMEMODE_APP_OLD"
}

# The bundled files that replace ones of engine <dir>, as <mode>|<path under $RES>|<path under dir>:
# d9mt's bridge, Mullion in the engine's dxgi/dxmt tree (apart from d9mt's bridge), and the patched
# ntdll and winemac. Leaves out files this app doesn't bundle and folders the engine doesn't have.
engine_overlays() {
  local ed=$1 unix_dir pe64_dir pe32_dir="lib/wine/i386-windows" dxmt_dir="lib/wine/dxgi/dxmt"
  local bridge64="winemetal64.dll" f mode src dir name
  unix_dir="$(engine_unix_libdir "$ENGINE_ARCH")"
  pe64_dir="$(engine_pe64_libdir "$ENGINE_ARCH")"
  [ -f "$RES/d9mt/$bridge64" ] || bridge64="winemetal.dll"
  {
    echo "755|d9mt/winemetal.so|$unix_dir|winemetal.so"
    echo "644|d9mt/$bridge64|$pe64_dir|winemetal.dll"
    echo "644|d9mt/winemetal32.dll|$pe32_dir|winemetal.dll"
    for f in $MULLION_FILES; do
      case "$f" in *.so) mode=755 ;; *) mode=644 ;; esac
      echo "$mode|mullion/$f|$dxmt_dir|$f"
    done
    echo "755|wine/ntdll.so|$unix_dir|ntdll.so"
    echo "755|wine/winemac.so|$unix_dir|winemac.so"
    echo "644|wine/x86_64-windows/winemac.drv|$pe64_dir|winemac.drv"
    echo "644|wine/i386-windows/winemac.drv|$pe32_dir|winemac.drv"
  } | while IFS='|' read -r mode src dir name; do
    if [ -f "$RES/$src" ] && [ -d "$ed/$dir" ]; then
      echo "$mode|$src|$dir/$name"
    fi
  done
}

# Bring engine <dir>'s overlays up to this app's. <dir>/.overlay-stamp lists the SHA-256 of each
# bundled file applied last, so an app update reaches an engine that is already unpacked, and
# nothing is written while the list matches. ntdll.so is compared itself too: the engine's own one
# closes unrelated file descriptors under WINEMSYNC=1 (patches/ntdll-msync-alert-fd.patch). Files are
# replaced by rename: a game that is running keeps the ones it has open. A file this app no longer
# bundles stays as it is in the engine.
apply_engine_overlays() {
  local ed=$1 stamp="$1/.overlay-stamp" rows srcs want mode src dst ntdll
  ntdll="$ed/$(engine_unix_libdir "$ENGINE_ARCH")/ntdll.so"
  rows="$(engine_overlays "$ed")"
  [ -n "$rows" ] || return 0
  srcs="$(printf '%s\n' "$rows" | cut -d'|' -f2)"
  # shellcheck disable=SC2086 # one word per file, no spaces in them
  want="$(cd "$RES" && sha256_list $srcs)" || die "Could not read the bundled Wine and driver files in $RES."
  if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$want" ] &&
    { [ ! -f "$RES/wine/ntdll.so" ] || cmp -s "$RES/wine/ntdll.so" "$ntdll"; }; then
    return 0
  fi

  step "Applying the app's Wine and driver files to $ENGINE_ID"
  # No stamp while the files are mixed: an interrupted update is done again
  run rm -f "$stamp"
  while IFS='|' read -r mode src dst; do
    cmp -s "$RES/$src" "$ed/$dst" || copy_atomic "$RES/$src" "$ed/$dst" "$mode" ||
      die "Could not update $dst in the Wine engine."
  done <<EOF
$rows
EOF
  printf '%s\n' "$want" | put_atomic "$stamp" 644
}

ensure_engine() {
  if engine_ready; then
    say "Wine engine $ENGINE_TITLE ($ENGINE_ID) is ready"
    apply_engine_overlays "$ENGINE_DIR"
    assemble_gamemode
    return 0
  fi

  phase 1
  step "Downloading Wine engine ($ENGINE_TITLE)"
  FETCHED=""
  fetch_verified "$ENGINE_URL" "$ENGINE_SHA256" "$ENGINE_SIZE" "Wine engine" "$ENGINE_API_URL"

  step "Unpacking and verifying Wine engine ($ENGINE_ID)"
  if [ -n "$DRY" ]; then
    echo "[dry-run] unpack $FETCHED into $ENGINE_DIR"
    return 0
  fi

  local tmp_eng="$ENGINE_DIR.new.$$"
  rm -rf "$tmp_eng"
  mkdir -p "$tmp_eng"
  tar -xJf "$FETCHED" -C "$tmp_eng" --strip-components 1 wine || { rm -rf "$tmp_eng"; die "Could not unpack Wine engine archive."; }

  local loader ntdll
  loader="$tmp_eng/$(engine_unix_libdir "$ENGINE_ARCH")/wine"
  ntdll="$tmp_eng/$(engine_unix_libdir "$ENGINE_ARCH")/ntdll.so"
  if [ "$(sha256_file "$loader")" != "$ENGINE_LOADER_SHA256" ] || [ "$(sha256_file "$ntdll")" != "$ENGINE_NTDLL_SHA256" ]; then
    rm -rf "$tmp_eng"
    die "Unpacked Wine engine failed binary integrity verification."
  fi

  rm -rf "$tmp_eng/include" "$tmp_eng/lib/wine/tests" "$tmp_eng/share/man"
  apply_engine_overlays "$tmp_eng"

  printf 'engine_id=%s\nengine_arch=%s\nengine_sha256=%s\nupdated_at=%s\n' \
    "$ENGINE_ID" "$ENGINE_ARCH" "$ENGINE_SHA256" "$(utc_now)" \
    | put_atomic "$tmp_eng/.engine-stamp" 644

  rm -rf "$ENGINE_DIR"
  mv "$tmp_eng" "$ENGINE_DIR"
  assemble_gamemode
}

# --- D3DX on-demand download (d3dx9_31.dll, never redistributed)
fetch_d3dx9_to_cache() {
  local cache=$1 tmp url
  if [ -n "$DRY" ]; then
    echo "[dry-run] download d3dx9_31.dll to $cache"
    return 0
  fi
  mkdir -p "${cache%/*}"
  tmp="$(mktemp -d "${cache%/*}/download.XXXXXX")"
  for url in "${DXREDIST_URLS[@]}"; do
    say "Downloading d3dx9_31.dll from $url"
    if curl -fsSL --retry 2 -o "$tmp/redist.exe" "$url" &&
       tar -xf "$tmp/redist.exe" -C "$tmp" OCT2006_d3dx9_31_x64.cab &&
       tar -xf "$tmp/OCT2006_d3dx9_31_x64.cab" -C "$tmp" d3dx9_31.dll &&
       [ "$(sha256_file "$tmp/d3dx9_31.dll")" = "$D3DX9_31_SHA256" ]; then
      mv -f "$tmp/d3dx9_31.dll" "$cache"
      rm -rf "$tmp"
      return 0
    fi
    rm -rf "${tmp:?}"/*
  done
  rm -rf "$tmp"
  return 1
}

install_d3dx9_in_prefix() {
  local prefix=$1 dst cache
  dst="$prefix/drive_c/windows/system32/d3dx9_31.dll"
  cache="$DOWNLOADS_DIR/d3dx9/d3dx9_31.dll"

  if [ -n "$DRY" ]; then
    echo "[dry-run] install d3dx9_31.dll into $dst"
    return 0
  fi

  if [ ! -f "$dst" ] || [ "$(sha256_file "$dst")" != "$D3DX9_31_SHA256" ]; then
    if [ ! -f "$cache" ] || [ "$(sha256_file "$cache")" != "$D3DX9_31_SHA256" ]; then
      step "Downloading Microsoft d3dx9_31.dll runtime"
      fetch_d3dx9_to_cache "$cache" || die "Could not download and verify d3dx9_31.dll."
    fi
    copy_atomic "$cache" "$dst" 644
  fi
  set_reg "$prefix" 'Software\\Wine\\DllOverrides' d3dx9_31 native,builtin
}

# Runs on every prepare-prefix and launch, so a prefix gets an updated app's d3d9.dll
install_d9mt_in_prefix() {
  local sys32="$1/drive_c/windows/system32" wow64="$1/drive_c/windows/syswow64"
  if [ -d "$sys32" ]; then
    copy_if_changed "$RES/d9mt/d3d9-x64.dll" "$sys32/d3d9.dll"
  fi
  if [ -d "$wow64" ]; then
    copy_if_changed "$RES/d9mt/d3d9.dll" "$wow64/d3d9.dll"
  elif [ -d "$sys32" ] && [ ! -f "$RES/d9mt/d3d9-x64.dll" ]; then
    copy_if_changed "$RES/d9mt/d3d9.dll" "$sys32/d3d9.dll"
  fi
}

# Nothing to do if the app doesn't bundle <src>
copy_if_changed() {
  [ -f "$1" ] || return 0
  cmp -s "$1" "$2" || copy_atomic "$1" "$2" 644 || die "Could not update $2."
}

# --- Prefix lifecycle (ADR 0004: no silent deletion, in-place repair, drive_c safety)
link_game_drive() {
  local prefix=$1 gpath=$2
  [ -n "$DRY" ] && { echo "[dry-run] ln -sfn $gpath $prefix/dosdevices/s:"; return 0; }
  mkdir -p "$prefix/dosdevices"
  ln -sfn "$gpath" "$prefix/dosdevices/s:"
}

# Prepare prefix for already-loaded INST_* (caller holds server lock)
prepare_prefix_locked() {
  local prefix gpath state d3dx_done="false"
  prefix="$(server_prefix "$INST_ID")"
  gpath="$(resolved_game_path)"

  if [ "$INST_DRIVER" = "mullion" ]; then
    require_mullion_supported
  fi
  if [ "$INST_SOURCE" = "linked" ]; then
    [ -d "$gpath" ] && [ -r "$gpath" ] || die "Linked game folder is missing or unreadable: $gpath"
  else
    [ -n "$DRY" ] || mkdir -p "$gpath"
  fi

  ensure_engine

  state="$(prefix_state_of "$INST_ID")"
  if [ -d "$prefix" ]; then
    read_prefix_stamp "$prefix" || true
  fi
  case "$state" in
    stamp-missing)
      die "Prefix at $prefix exists without a valid .engine-stamp. Refusing automatic deletion; run 'reset-prefix $INST_ID --confirm' after verifying any files in drive_c."
      ;;
    engine-mismatch)
      die "Prefix at $prefix belongs to engine '$STAMP_ENGINE_ID' ($STAMP_ENGINE_ARCH), but active engine is '$ENGINE_ID' ($ENGINE_ARCH). Refusing automatic deletion; run 'reset-prefix $INST_ID --confirm' to rebuild."
      ;;
    missing)
      phase 2
      step "Initializing isolated Wine prefix for $INST_NAME"
      [ -n "$DRY" ] || mkdir -p "$prefix"
      if ! wine_in_prefix "$prefix" wineboot -u; then
        stop_prefix_wine "$prefix"
        [ -n "$DRY" ] || rm -rf "$prefix"
        die "Wine could not initialize prefix for $INST_ID."
      fi
      stop_prefix_wine "$prefix"
      ;;
    needs-repair|ready)
      phase 2
      step "Verifying Wine prefix in place for $INST_NAME"
      ;;
  esac

  link_game_drive "$prefix" "$gpath"

  phase 3
  if [ "$INST_DRIVER" = "d9mt" ]; then
    step "Configuring d9mt (DirectX 9) and d3dx9_31.dll"
    install_d9mt_in_prefix "$prefix"
    install_d3dx9_in_prefix "$prefix"
    d3dx_done="true"
  else
    step "Configuring Mullion (DirectX 12)"
    if [ -n "$STAMP_D3DX_INSTALLED" ]; then
      d3dx_done="$STAMP_D3DX_INSTALLED"
    else
      d3dx_done="false"
    fi
  fi

  apply_prefix_registry "$prefix"
  if [ -z "$DRY" ]; then
    write_prefix_stamp "$prefix" "$INST_DRIVER" "$d3dx_done"
    write_instance
  fi
  write_server_runtime
}

# Inspect whether launcher/directClient or installed game data live inside prefix/drive_c/
inspect_drive_c() {
  local prefix="$1" found="" d sub base
  case "$INST_LAUNCHER_EXE" in
    C:/*) found="${found}launcher:$INST_LAUNCHER_EXE
" ;;
  esac
  case "$INST_LAUNCHER_CWD" in
    C:/*) found="${found}launcher_cwd:$INST_LAUNCHER_CWD
" ;;
  esac
  if [ "$INST_HAS_DIRECT" = "true" ]; then
    case "$INST_DIRECT_EXE" in
      C:/*) found="${found}directClient:$INST_DIRECT_EXE
" ;;
    esac
  fi

  if [ -d "$prefix/drive_c" ]; then
    # Top-level non-default directories/files in drive_c (e.g. C:\SWG, C:\Games)
    for sub in "$prefix/drive_c"/*; do
      [ -e "$sub" ] || continue
      base="${sub##*/}"
      case "$base" in
        windows|Windows|"Program Files"|"Program Files (x86)"|ProgramData|users|openal|d9mt) continue ;;
      esac
      found="${found}drive_c:$base
"
    done
    for d in "$prefix/drive_c/Program Files" "$prefix/drive_c/Program Files (x86)"; do
      [ -d "$d" ] || continue
      for sub in "$d"/*; do
        [ -e "$sub" ] || continue
        base="${sub##*/}"
        case "$base" in
          "Common Files"|"Internet Explorer"|"Windows Media Player"|"Windows NT"|"Windows Photo Viewer") continue ;;
        esac
        found="${found}drive_c:${sub#"$prefix/drive_c/"}
"
      done
    done
    if [ -d "$prefix/drive_c/ProgramData" ]; then
      for sub in "$prefix/drive_c/ProgramData"/*; do
        [ -e "$sub" ] || continue
        base="${sub##*/}"
        case "$base" in
          Microsoft|"Package Cache") continue ;;
        esac
        found="${found}drive_c:${sub#"$prefix/drive_c/"}
"
      done
    fi
    for d in "$prefix/drive_c/users"/*/AppData/Local "$prefix/drive_c/users"/*/AppData/Roaming; do
      [ -d "$d" ] || continue
      for sub in "$d"/*; do
        [ -e "$sub" ] || continue
        base="${sub##*/}"
        case "$base" in
          Temp|Microsoft|Packages|D3DSCache) continue ;;
        esac
        found="${found}drive_c:${sub#"$prefix/drive_c/"}
"
      done
    done
  fi
  printf '%s' "$found"
}

# Rewrite a C:/... entry path if it lives under moved top-level drive_c item <old_rel> -> <new_rel>
rewrite_preserved_entry() {
  local entry=$1 old_rel=$2 new_rel=$3
  case "$entry" in
    "C:/$old_rel")
      printf '%s\n' "$new_rel" ;;
    "C:/$old_rel/"*)
      printf '%s/%s\n' "$new_rel" "${entry#"C:/$old_rel/"}" ;;
    *)
      printf '%s\n' "$entry" ;;
  esac
}

# Choose a destination folder name in game/ for a drive_c item, disambiguating collisions by origin
preserve_dest_name() {
  local rel=$1 gpath=$2 planned=$3 base cand suffix
  base="${rel##*/}"
  cand="$base"
  if [ ! -e "$gpath/$cand" ] && ! printf '%s\n' "$planned" | grep -qxF -- "$cand"; then
    printf '%s\n' "$cand"
    return 0
  fi
  case "$rel" in
    users/*/AppData/Roaming/*) suffix="AppData Roaming" ;;
    users/*/AppData/Local/*) suffix="AppData Local" ;;
    ProgramData/*) suffix="ProgramData" ;;
    "Program Files (x86)/"*) suffix="Program Files x86" ;;
    "Program Files/"*) suffix="Program Files" ;;
    *) suffix="drive_c" ;;
  esac
  cand="$base ($suffix)"
  if [ ! -e "$gpath/$cand" ] && ! printf '%s\n' "$planned" | grep -qxF -- "$cand"; then
    printf '%s\n' "$cand"
    return 0
  fi
  return 1
}

# Preserve every listed drive_c item into managed servers/<id>/game/ before prefix deletion.
# Two-phase: plans and validates every destination and entry rewrite BEFORE moving any file,
# so a collision or unrewritten C:/ path never leaves a partially moved state.
preserve_drive_c_items() {
  local prefix=$1 gpath=$2 dc_items=$3 line rel dst_name
  local plan_src=() plan_dst=() planned=""
  local new_lex="$INST_LAUNCHER_EXE" new_lcwd="$INST_LAUNCHER_CWD" new_dex="$INST_DIRECT_EXE"

  if [ "$INST_SOURCE" != "installer" ]; then
    die "Cannot use --preserve-drive-c on linked server '$INST_ID': move files out of $prefix/drive_c/ manually before resetting, or omit --preserve-drive-c to confirm deletion."
  fi

  # Phase 1: plan all destinations and verify all entry rewrites without touching disk
  while IFS= read -r line; do
    case "$line" in
      drive_c:*) rel="${line#drive_c:}" ;;
      *) continue ;;
    esac
    [ -e "$prefix/drive_c/$rel" ] || continue
    dst_name="$(preserve_dest_name "$rel" "$gpath" "$planned")" || \
      die "Cannot preserve drive_c/$rel: destination already exists in '$gpath'. Move or rename it before resetting the prefix (nothing was moved)."
    plan_src[${#plan_src[@]}]="$rel"
    plan_dst[${#plan_dst[@]}]="$dst_name"
    planned="${planned}${dst_name}
"
    if [ -n "$new_lex" ]; then
      new_lex="$(rewrite_preserved_entry "$new_lex" "$rel" "$dst_name")"
    fi
    if [ -n "$new_lcwd" ]; then
      new_lcwd="$(rewrite_preserved_entry "$new_lcwd" "$rel" "$dst_name")"
    fi
    if [ "$INST_HAS_DIRECT" = "true" ] && [ -n "$new_dex" ]; then
      new_dex="$(rewrite_preserved_entry "$new_dex" "$rel" "$dst_name")"
    fi
  done <<EOF
$dc_items
EOF

  # Verify no configured C:/... entry point would remain pointing into drive_c/
  case "$new_lex" in
    C:/*) die "Cannot preserve launcher.executable ($new_lex): target is not inside a preservable drive_c/ directory (nothing was moved)." ;;
  esac
  case "$new_lcwd" in
    C:/*) die "Cannot preserve launcher.workingDirectory ($new_lcwd): target is not inside a preservable drive_c/ directory (nothing was moved)." ;;
  esac
  if [ "$INST_HAS_DIRECT" = "true" ]; then
    case "$new_dex" in
      C:/*) die "Cannot preserve directClient.executable ($new_dex): target is not inside a preservable drive_c/ directory (nothing was moved)." ;;
    esac
  fi

  # Phase 2: execute planned moves and immediately persist updated instance.json
  mkdir -p "$gpath"
  local i=0
  while [ "$i" -lt "${#plan_src[@]}" ]; do
    mv "$prefix/drive_c/${plan_src[$i]}" "$gpath/${plan_dst[$i]}" || \
      die "Failed to move drive_c/${plan_src[$i]} to $gpath/${plan_dst[$i]}; prefix was not deleted."
    say "Preserved drive_c/${plan_src[$i]} into managed game folder (${plan_dst[$i]})"
    i=$((i + 1))
  done

  INST_LAUNCHER_EXE="$new_lex"
  INST_LAUNCHER_CWD="$new_lcwd"
  if [ "$INST_HAS_DIRECT" = "true" ]; then
    INST_DIRECT_EXE="$new_dex"
  fi
  write_instance
}

# Scan resolved game folder first, then standard drive_c install paths for candidate .exe binaries
is_excluded_exe() {
  local lower
  lower="$(printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z')"
  case "$lower" in
    unins*.exe|setup*.exe|install*.exe|vc_redist*.exe|*webview2*.exe|sentinel-injector.exe|crashreporter*.exe|dxsetup.exe)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

scan_executables_for_loaded() {
  local gpath prefix f rel base d
  gpath="$(resolved_game_path)"
  prefix="$(server_prefix "$INST_ID")"

  if [ -d "$gpath" ]; then
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      rel="${f#"$gpath/"}"
      base="${rel##*/}"
      is_excluded_exe "$base" && continue
      printf '%s\n' "$rel"
    done < <(find "$gpath" -maxdepth 3 -type f -iname '*.exe' 2>/dev/null | LC_ALL=C sort)
  fi

  if [ -d "$prefix/drive_c" ]; then
    for d in "$prefix/drive_c/Program Files" "$prefix/drive_c/Program Files (x86)" "$prefix/drive_c/users"/*/AppData/Local; do
      [ -d "$d" ] || continue
      while IFS= read -r f; do
        [ -n "$f" ] || continue
        rel="${f#"$prefix/drive_c/"}"
        case "$rel" in
          "Program Files/Common Files/"*|"Program Files (x86)/Common Files/"*|"Program Files/Internet Explorer/"*|"Program Files (x86)/Internet Explorer/"*|"Program Files/Windows NT/"*|"Program Files (x86)/Windows NT/"*|*/Temp/*|*/Microsoft/*)
            continue ;;
        esac
        base="${rel##*/}"
        is_excluded_exe "$base" && continue
        printf 'C:/%s\n' "$rel"
      done < <(find "$d" -maxdepth 3 -type f -iname '*.exe' 2>/dev/null | LC_ALL=C sort)
    done
  fi
}

is_nsis_installer() {
  LC_ALL=C grep -a -q -F 'NullsoftInst' "$1" 2>/dev/null
}

# Convert an ADR 0004 entry path (relative POSIX or C:/...) into a Windows path (S:\... or C:\...)
to_windows_path() {
  local p=$1
  case "$p" in
    C:/*) printf 'C:\\%s\n' "$(printf '%s' "${p#C:/}" | tr '/' '\\')" ;;
    *) printf 'S:\\%s\n' "$(printf '%s' "$p" | tr '/' '\\')" ;;
  esac
}

to_host_path() {
  local p=$1 gpath=$2 prefix=$3
  case "$p" in
    C:/*) printf '%s/drive_c/%s\n' "$prefix" "${p#C:/}" ;;
    *) printf '%s/%s\n' "$gpath" "$p" ;;
  esac
}

# --- Subcommands

cmd_status() {
  load_app_json
  local count=0 d
  if [ -d "$SERVERS_DIR" ]; then
    for d in "$SERVERS_DIR"/*; do
      [ -f "$d/instance.json" ] && count=$((count + 1))
    done
  fi
  echo "version=$VERSION"
  echo "channel=$CHANNEL"
  echo "macos_version=$(macos_version)"
  echo "arch=$(uname -m)"
  echo "rosetta=$(rosetta_ok && echo yes || echo no)"
  echo "mullion_supported=$(mullion_supported && echo yes || echo no)"
  echo "engine_id=$ENGINE_ID"
  echo "engine_arch=$ENGINE_ARCH"
  echo "engine_title=$ENGINE_TITLE"
  echo "engine_ready=$(engine_ready && echo yes || echo no)"
  echo "gamemode_ready=$(gamemode_ready && echo yes || echo no)"
  echo "active_server_id=$APP_ACTIVE_SERVER"
  echo "server_count=$count"
  echo "check_for_updates=$APP_CHECK_UPDATES"
  echo "app_support=$SWG_APP_SUPPORT"
}

cmd_setup_engine() {
  init_logfile
  ensure_engine
  echo "@done Wine engine $ENGINE_ID is ready."
}

cmd_assemble_gamemode() {
  init_logfile
  [ -n "$DRY" ] || [ -s "$GAMEMODE_ICON" ] || die "No Game Mode bundle: $GAMEMODE_ICON is missing."
  assemble_gamemode
  [ -n "$DRY" ] || gamemode_bundle_ok "$GAMEMODE_APP" || die "Could not assemble the Game Mode bundle at $GAMEMODE_APP."
  echo "@done Game Mode bundle assembled at $GAMEMODE_APP."
}

cmd_app_set() {
  local key="${1:-}" val="${2:-}"
  [ -n "$key" ] || die "Usage: swg.sh app-set <activeServerId|checkForUpdates> <value>"
  init_logfile
  lock_acquire "$APP_LOCK"
  load_app_json
  case "$key" in
    activeServerId)
      if [ -n "$val" ]; then
        valid_id "$val" || die "Invalid server id: $val"
        [ -f "$(server_json "$val")" ] || die "Server instance not found: $val"
      fi
      APP_ACTIVE_SERVER="$val"
      ;;
    checkForUpdates)
      valid_bool "$val" || die "checkForUpdates must be true or false."
      APP_CHECK_UPDATES="$val"
      ;;
    *)
      die "Unknown app setting: $key"
      ;;
  esac
  write_app_json
  lock_release "$APP_LOCK"
  echo "@done Updated app setting $key=$val"
}

cmd_server_list() {
  local details=0 d id active=""
  [ "${1:-}" = "--details" ] && details=1
  if [ -f "$APP_JSON" ]; then
    load_app_json
    active="$APP_ACTIVE_SERVER"
  fi
  [ -d "$SERVERS_DIR" ] || return 0
  for d in "$SERVERS_DIR"/*; do
    [ -f "$d/instance.json" ] || continue
    id="${d##*/}"
    if [ "$details" -eq 1 ]; then
      load_instance "$id"
      printf '%s|%s|%s|%s|%s\n' "$INST_ID" "$INST_NAME" "$INST_SOURCE" "$INST_DRIVER" "$([ "$INST_ID" = "$active" ] && echo active || echo inactive)"
    else
      printf '%s\n' "$id"
    fi
  done
}

CREATED_SERVER_ID=""
CREATED_SERVER_NAME=""

create_server_instance() {
  local name="" source="" gpath="" driver="d9mt" lex="" lcwd="" dex="" den="false"
  local largs=() dargs=()
  CREATED_SERVER_ID=""
  CREATED_SERVER_NAME=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --name) [ $# -ge 2 ] || die "--name requires a value"; name=$2; shift 2 ;;
      --source) [ $# -ge 2 ] || die "--source requires installer or linked"; source=$2; shift 2 ;;
      --game-path) [ $# -ge 2 ] || die "--game-path requires an absolute path"; gpath=$2; shift 2 ;;
      --driver) [ $# -ge 2 ] || die "--driver requires d9mt or mullion"; driver=$2; shift 2 ;;
      --launcher) [ $# -ge 2 ] || die "--launcher requires a path"; lex=$2; shift 2 ;;
      --launcher-arg) [ $# -ge 2 ] || die "--launcher-arg requires a value"; largs[${#largs[@]}]=$2; shift 2 ;;
      --launcher-cwd) [ $# -ge 2 ] || die "--launcher-cwd requires a path"; lcwd=$2; shift 2 ;;
      --direct-client) [ $# -ge 2 ] || die "--direct-client requires a path"; dex=$2; shift 2 ;;
      --direct-client-arg) [ $# -ge 2 ] || die "--direct-client-arg requires a value"; dargs[${#dargs[@]}]=$2; shift 2 ;;
      --direct-client-enabled) [ $# -ge 2 ] || die "--direct-client-enabled requires true or false"; den=$2; shift 2 ;;
      *) die "Unknown option for server-create: $1" ;;
    esac
  done

  [ -n "$name" ] || die "--name is required."
  valid_source "$source" || die "--source must be 'installer' or 'linked'."
  valid_driver "$driver" || die "--driver must be 'd9mt' or 'mullion'."
  [ "$driver" != "mullion" ] || require_mullion_supported

  if [ "$source" = "installer" ]; then
    [ -z "$gpath" ] || die "--game-path is forbidden when --source is 'installer'."
  else
    [ -n "$gpath" ] || die "--game-path is required when --source is 'linked'."
    case "$gpath" in /*) ;; *) die "--game-path must be an absolute POSIX path." ;; esac
    [ -d "$gpath" ] && [ -r "$gpath" ] || die "Linked game folder does not exist or is not readable: $gpath"
  fi

  [ -z "$lex" ] || valid_entry_path "$lex" || die "Invalid --launcher path: $lex"
  [ -z "$lcwd" ] || valid_entry_path "$lcwd" || die "Invalid --launcher-cwd path: $lcwd"
  if [ -n "$dex" ]; then
    valid_entry_path "$dex" || die "Invalid --direct-client path: $dex"
    valid_bool "$den" || die "--direct-client-enabled must be true or false."
  fi

  init_logfile
  local id
  if [ -n "$DRY" ]; then
    id="$(slugify_name "$name")"
    echo "[dry-run] create server instance $id ($name, source=$source, driver=$driver)"
    CREATED_SERVER_ID="$id"
    CREATED_SERVER_NAME="$name"
    return 0
  fi
  id="$(reserve_server_slug "$name")"
  PENDING_SERVER_DIR="$(server_dir "$id")"
  lock_acquire "$(server_lock "$id")"

  reset_instance_vars
  INST_ID="$id"
  INST_NAME="$name"
  INST_SOURCE="$source"
  INST_GAME_PATH="$gpath"
  INST_LAUNCHER_EXE="$lex"
  INST_LAUNCHER_CWD="$lcwd"
  if [ "${#largs[@]}" -gt 0 ]; then INST_LAUNCHER_ARGS=("${largs[@]}"); fi
  if [ -n "$dex" ]; then
    INST_HAS_DIRECT="true"
    INST_DIRECT_EXE="$dex"
    INST_DIRECT_ENABLED="$den"
    if [ "${#dargs[@]}" -gt 0 ]; then INST_DIRECT_ARGS=("${dargs[@]}"); fi
  fi
  INST_DRIVER="$driver"
  INST_CREATED_AT="$(utc_now)"

  if [ "$source" = "installer" ]; then
    mkdir -p "$(server_dir "$id")/game"
  fi
  write_instance
  PENDING_SERVER_DIR=""
  write_server_runtime
  lock_release "$(server_lock "$id")"

  # Set activeServerId in app.json if none is currently set
  lock_acquire "$APP_LOCK"
  load_app_json
  if [ -z "$APP_ACTIVE_SERVER" ]; then
    APP_ACTIVE_SERVER="$id"
    write_app_json
  fi
  lock_release "$APP_LOCK"

  CREATED_SERVER_ID="$id"
  CREATED_SERVER_NAME="$name"
}

cmd_server_create() {
  create_server_instance ${1+"$@"}
  echo "id=$CREATED_SERVER_ID"
  echo "@done Created server instance $CREATED_SERVER_ID ($CREATED_SERVER_NAME)."
}

cmd_server_inspect() {
  local id="${1:-}" as_json=0 launchable="no" pstate
  [ -n "$id" ] || die "Usage: swg.sh server-inspect <id> [--json]"
  [ "${2:-}" = "--json" ] && as_json=1
  load_instance "$id"
  if [ "$as_json" -eq 1 ]; then
    cat "$(server_json "$id")"
    return 0
  fi
  if [ -n "$INST_LAUNCHER_EXE" ] || { [ "$INST_HAS_DIRECT" = "true" ] && [ "$INST_DIRECT_ENABLED" = "true" ]; }; then
    launchable="yes"
  fi
  pstate="$(prefix_state_of "$id")"
  echo "id=$INST_ID"
  echo "displayName=$INST_NAME"
  echo "source=$INST_SOURCE"
  echo "resolved_game_path=$(resolved_game_path)"
  echo "driver=$INST_DRIVER"
  echo "launcher_executable=$INST_LAUNCHER_EXE"
  echo "launcher_working_directory=$INST_LAUNCHER_CWD"
  echo "direct_client_executable=$INST_DIRECT_EXE"
  echo "direct_client_enabled=$INST_DIRECT_ENABLED"
  echo "launchable=$launchable"
  echo "prefix_mode=$INST_PREFIX_MODE"
  echo "prefix_state=$pstate"
  echo "prefix_engine_id=$INST_PREFIX_ENGINE_ID"
  echo "prefix_engine_arch=$INST_PREFIX_ENGINE_ARCH"
  echo "prefix_driver_applied=$INST_PREFIX_DRIVER_APPLIED"
  echo "prefix_d3dx_installed=$INST_PREFIX_D3DX"
  echo "retinaMode=$INST_RETINA"
  echo "vsync=$INST_VSYNC"
  echo "frameRateLimit=$INST_FPS_LIMIT"
  echo "d9mt_videoMemoryProfile=$INST_D9MT_VRAM"
  echo "mullion_forceSdrOutput=$INST_MULLION_FORCE_SDR"
  echo "gameMode=$INST_GAME_MODE"
  echo "nativeFullscreen=$INST_NATIVE_FS"
  echo "metalHud=$INST_METAL_HUD"
  echo "metalHudPosition=$INST_METAL_HUD_POS"
  echo "physicalKeyboard=$INST_PHYS_KEYS"
  echo "rawMouseLook=$INST_RAW_MOUSE"
  echo "mouseLookSpeed=$INST_MOUSE_SPEED"
  echo "debugLogging=$INST_DEBUG_LOG"
  echo "createdAt=$INST_CREATED_AT"
  echo "lastPlayedAt=$INST_LAST_PLAYED_AT"
}

cmd_server_update() {
  local id="${1:-}"
  [ -n "$id" ] || die "Usage: swg.sh server-update <id> [options...]"
  shift
  valid_id "$id" || die "Invalid server id: $id"
  [ -f "$(server_json "$id")" ] || die "Server instance not found: $id"

  init_logfile
  lock_acquire "$(server_lock "$id")"
  load_instance "$id"

  while [ $# -gt 0 ]; do
    case "$1" in
      --name)
        [ $# -ge 2 ] && [ -n "$2" ] || die "--name requires a non-empty value"
        INST_NAME=$2
        shift 2
        ;;
      --driver)
        [ $# -ge 2 ] || die "--driver requires d9mt or mullion"
        valid_driver "$2" || die "Invalid driver: $2"
        [ "$2" != "mullion" ] || require_mullion_supported
        INST_DRIVER=$2
        shift 2
        ;;
      --launcher)
        [ $# -ge 2 ] || die "--launcher requires a path"
        valid_entry_path "$2" || die "Invalid launcher path: $2"
        INST_LAUNCHER_EXE=$2
        shift 2
        ;;
      --clear-launcher)
        INST_LAUNCHER_EXE=""
        shift
        ;;
      --launcher-arg)
        [ $# -ge 2 ] || die "--launcher-arg requires a value"
        INST_LAUNCHER_ARGS[${#INST_LAUNCHER_ARGS[@]}]=$2
        shift 2
        ;;
      --clear-launcher-args)
        INST_LAUNCHER_ARGS=()
        shift
        ;;
      --launcher-cwd)
        [ $# -ge 2 ] || die "--launcher-cwd requires a path"
        valid_entry_path "$2" || die "Invalid launcher workingDirectory: $2"
        INST_LAUNCHER_CWD=$2
        shift 2
        ;;
      --clear-launcher-cwd)
        INST_LAUNCHER_CWD=""
        shift
        ;;
      --direct-client)
        [ $# -ge 2 ] || die "--direct-client requires a path"
        valid_entry_path "$2" || die "Invalid directClient executable: $2"
        INST_HAS_DIRECT="true"
        INST_DIRECT_EXE=$2
        shift 2
        ;;
      --clear-direct-client)
        INST_HAS_DIRECT="false"
        INST_DIRECT_EXE=""
        INST_DIRECT_ENABLED="false"
        INST_DIRECT_ARGS=()
        shift
        ;;
      --direct-client-arg)
        [ $# -ge 2 ] || die "--direct-client-arg requires a value"
        INST_DIRECT_ARGS[${#INST_DIRECT_ARGS[@]}]=$2
        shift 2
        ;;
      --clear-direct-client-args)
        INST_DIRECT_ARGS=()
        shift
        ;;
      --direct-client-enabled)
        [ $# -ge 2 ] || die "--direct-client-enabled requires true or false"
        valid_bool "$2" || die "directClient.enabled must be true or false"
        [ "$INST_HAS_DIRECT" = "true" ] || die "Cannot set directClient.enabled without --direct-client."
        INST_DIRECT_ENABLED=$2
        shift 2
        ;;
      *)
        die "Unknown option for server-update: $1"
        ;;
    esac
  done

  write_instance
  apply_prefix_registry "$(server_prefix "$id")"
  write_server_runtime
  lock_release "$(server_lock "$id")"
  echo "@done Updated server instance $id."
}

cmd_server_set() {
  local id="${1:-}" key="${2:-}" val="${3:-}"
  [ -n "$id" ] && [ -n "$key" ] && [ -n "$val" ] || die "Usage: swg.sh server-set <id> <key> <value>"
  valid_id "$id" || die "Invalid server id: $id"
  [ -f "$(server_json "$id")" ] || die "Server instance not found: $id"

  init_logfile
  lock_acquire "$(server_lock "$id")"
  load_instance "$id"

  case "$key" in
    driver)
      valid_driver "$val" || die "Invalid driver: $val (expected d9mt or mullion)."
      [ "$val" != "mullion" ] || require_mullion_supported
      INST_DRIVER=$val
      ;;
    graphics.retinaMode)
      valid_bool "$val" || die "graphics.retinaMode must be true or false."
      INST_RETINA=$val
      ;;
    graphics.vsync)
      valid_bool "$val" || die "graphics.vsync must be true or false."
      INST_VSYNC=$val
      ;;
    graphics.frameRateLimit)
      valid_nonneg_int "$val" || die "graphics.frameRateLimit must be a non-negative integer."
      INST_FPS_LIMIT=$val
      ;;
    graphics.d9mt.videoMemoryProfile)
      valid_vram_profile "$val" || die "Invalid videoMemoryProfile: $val."
      INST_D9MT_VRAM=$val
      ;;
    graphics.mullion.forceSdrOutput)
      valid_bool "$val" || die "graphics.mullion.forceSdrOutput must be true or false."
      INST_MULLION_FORCE_SDR=$val
      ;;
    game.gameMode)
      valid_bool "$val" || die "game.gameMode must be true or false."
      INST_GAME_MODE=$val
      ;;
    game.nativeFullscreen)
      valid_bool "$val" || die "game.nativeFullscreen must be true or false."
      INST_NATIVE_FS=$val
      ;;
    game.metalHud)
      valid_bool "$val" || die "game.metalHud must be true or false."
      INST_METAL_HUD=$val
      ;;
    game.metalHudPosition)
      valid_hud_position "$val" || die "Invalid metalHudPosition: $val."
      INST_METAL_HUD_POS=$val
      ;;
    keyboard.physicalKeyboard)
      valid_bool "$val" || die "keyboard.physicalKeyboard must be true or false."
      INST_PHYS_KEYS=$val
      ;;
    mouse.rawMouseLook)
      valid_bool "$val" || die "mouse.rawMouseLook must be true or false."
      INST_RAW_MOUSE=$val
      ;;
    mouse.mouseLookSpeed)
      valid_mouse_speed "$val" || die "mouse.mouseLookSpeed must be between 0.1 and 10.0."
      INST_MOUSE_SPEED=$val
      ;;
    troubleshooting.debugLogging)
      valid_bool "$val" || die "troubleshooting.debugLogging must be true or false."
      INST_DEBUG_LOG=$val
      ;;
    *)
      die "Unknown server setting: $key"
      ;;
  esac

  write_instance
  apply_prefix_registry "$(server_prefix "$id")"
  write_server_runtime
  lock_release "$(server_lock "$id")"
  echo "@done Updated $id $key=$val."
}

cmd_server_remove() {
  local id="${1:-}" delete_game=0 keep_game=0 preserved="" sdir gdir
  [ -n "$id" ] || die "Usage: swg.sh server-remove <id> [--delete-game|--keep-game]"
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --delete-game) delete_game=1; shift ;;
      --keep-game) keep_game=1; shift ;;
      *) die "Unknown option for server-remove: $1" ;;
    esac
  done
  [ $((delete_game + keep_game)) -le 1 ] || die "Pass at most one of --delete-game or --keep-game."

  init_logfile
  valid_id "$id" || die "Invalid server id: $id"
  [ -f "$(server_json "$id")" ] || die "Server instance not found: $id"

  lock_acquire "$(server_lock "$id")"
  load_instance "$id"
  sdir="$(server_dir "$id")"
  gdir="$sdir/game"

  if [ "$INST_SOURCE" = "installer" ] && [ -d "$gdir" ] && [ -n "$(ls -A "$gdir" 2>/dev/null)" ]; then
    if [ "$delete_game" -eq 0 ] && [ "$keep_game" -eq 0 ]; then
      die "Managed game folder $gdir is not empty. Pass --delete-game to delete it or --keep-game to preserve it."
    fi
  fi

  stop_prefix_wine "$(server_prefix "$id")"

  if [ "$INST_SOURCE" = "installer" ] && [ "$keep_game" -eq 1 ] && [ -d "$gdir" ]; then
    preserved="$SWG_APP_SUPPORT/preserved-games/${id}-$(date -u '+%Y%m%d-%H%M%S')"
    run mkdir -p "${preserved%/*}"
    run mv "$gdir" "$preserved"
    echo "preserved_game=$preserved"
  fi

  # For source="linked", external INST_GAME_PATH is NEVER touched or deleted (ADR 0004)
  run rm -rf "$(server_shaders "$id")" "$(server_logs "$id")"
  lock_release "$(server_lock "$id")"
  run rm -rf "$sdir"

  # Update app.json activeServerId if this server was active
  lock_acquire "$APP_LOCK"
  load_app_json
  if [ "$APP_ACTIVE_SERVER" = "$id" ]; then
    APP_ACTIVE_SERVER=""
    if [ -d "$SERVERS_DIR" ]; then
      local d
      for d in "$SERVERS_DIR"/*; do
        if [ -f "$d/instance.json" ]; then
          APP_ACTIVE_SERVER="${d##*/}"
          break
        fi
      done
    fi
    write_app_json
  fi
  lock_release "$APP_LOCK"

  echo "@done Removed server instance $id."
}

cmd_prepare_prefix() {
  local id="${1:-}"
  [ -n "$id" ] || die "Usage: swg.sh prepare-prefix <id>"
  init_logfile
  valid_id "$id" || die "Invalid server id: $id"
  [ -f "$(server_json "$id")" ] || die "Server instance not found: $id"

  lock_acquire "$(server_lock "$id")"
  load_instance "$id"
  prepare_prefix_locked
  lock_release "$(server_lock "$id")"
  echo "@done Prefix ready for $id."
}

cmd_reset_prefix() {
  local id="${1:-}" confirm=0 preserve=0 prefix gpath dc_items
  [ -n "$id" ] || die "Usage: swg.sh reset-prefix <id> [--confirm] [--preserve-drive-c]"
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --confirm) confirm=1; shift ;;
      --preserve-drive-c) preserve=1; shift ;;
      *) die "Unknown option for reset-prefix: $1" ;;
    esac
  done

  init_logfile
  valid_id "$id" || die "Invalid server id: $id"
  [ -f "$(server_json "$id")" ] || die "Server instance not found: $id"

  lock_acquire "$(server_lock "$id")"
  load_instance "$id"
  prefix="$(server_prefix "$id")"
  gpath="$(resolved_game_path)"

  dc_items="$(inspect_drive_c "$prefix")"
  if [ -n "$dc_items" ]; then
    warn "Files or entry points found inside prefix/drive_c/ for $id:"
    printf '%s\n' "$dc_items" | while IFS= read -r item; do
      [ -n "$item" ] || continue
      warn "  $item"
    done
  fi

  if [ "$confirm" -ne 1 ]; then
    if [ -n "$dc_items" ]; then
      die "Resetting prefix for $id will remove files inside prefix/drive_c/. Pass --confirm (and optionally --preserve-drive-c) to proceed."
    fi
    die "Resetting prefix for $id requires --confirm."
  fi

  # Pre-flight rebuildability checks BEFORE removing the existing prefix
  if [ "$INST_DRIVER" = "mullion" ]; then
    require_mullion_supported
  fi
  if [ "$INST_SOURCE" = "linked" ]; then
    [ -d "$gpath" ] && [ -r "$gpath" ] || die "Linked game folder is missing or unreadable: $gpath (existing prefix was not deleted)."
  fi

  phase 1
  step "Stopping Wine session for $INST_NAME"
  stop_prefix_wine "$prefix"

  if [ "$preserve" -eq 1 ] && [ -n "$dc_items" ] && [ -z "$DRY" ]; then
    step "Preserving game files from drive_c/"
    preserve_drive_c_items "$prefix" "$gpath" "$dc_items"
  fi

  step "Removing Wine prefix and shader caches (keeping game folder and settings)"
  run rm -rf "$prefix" "$(server_shaders "$id")"

  # Clear cached prefix mirror before rebuilding
  INST_PREFIX_ENGINE_ID=""
  INST_PREFIX_ENGINE_ARCH=""
  INST_PREFIX_DRIVER_APPLIED=""
  INST_PREFIX_D3DX="false"
  INST_PREFIX_UPDATED_AT=""
  [ -n "$DRY" ] || write_instance

  prepare_prefix_locked
  lock_release "$(server_lock "$id")"
  echo "@done Rebuilt Wine prefix for $id."
}

cmd_ensure_d3dx9() {
  local id="${1:-}" prefix state
  [ -n "$id" ] || die "Usage: swg.sh ensure-d3dx9 <id>"
  init_logfile
  valid_id "$id" || die "Invalid server id: $id"
  [ -f "$(server_json "$id")" ] || die "Server instance not found: $id"

  lock_acquire "$(server_lock "$id")"
  load_instance "$id"
  prefix="$(server_prefix "$id")"
  state="$(prefix_state_of "$id")"
  if [ -d "$prefix" ]; then
    read_prefix_stamp "$prefix" || true
  fi
  case "$state" in
    missing)
      die "Prefix does not exist for $id. Run prepare-prefix first."
      ;;
    stamp-missing)
      die "Prefix at $prefix exists without a valid .engine-stamp. Refusing to modify stamp; run 'reset-prefix $id --confirm' after verifying drive_c."
      ;;
    engine-mismatch)
      die "Prefix at $prefix belongs to engine '$STAMP_ENGINE_ID' ($STAMP_ENGINE_ARCH), but active engine is '$ENGINE_ID' ($ENGINE_ARCH). Refusing to modify stamp; run 'reset-prefix $id --confirm' to rebuild."
      ;;
  esac
  install_d3dx9_in_prefix "$prefix"
  if [ -z "$DRY" ]; then
    write_prefix_stamp "$prefix" "${STAMP_DRIVER_APPLIED:-$INST_DRIVER}" "true"
    write_instance
  fi
  lock_release "$(server_lock "$id")"
  echo "@done Installed d3dx9_31.dll for $id."
}

cmd_scan_executables() {
  local id="${1:-}"
  [ -n "$id" ] || die "Usage: swg.sh scan-executables <id>"
  load_instance "$id"
  scan_executables_for_loaded
}

cmd_link_folder() {
  local gpath="" name="" driver="d9mt" lex="" dex="" no_prefix=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --path) [ $# -ge 2 ] || die "--path requires an absolute directory"; gpath=$2; shift 2 ;;
      --name) [ $# -ge 2 ] || die "--name requires a value"; name=$2; shift 2 ;;
      --driver) [ $# -ge 2 ] || die "--driver requires d9mt or mullion"; driver=$2; shift 2 ;;
      --launcher) [ $# -ge 2 ] || die "--launcher requires a relative path"; lex=$2; shift 2 ;;
      --direct-client) [ $# -ge 2 ] || die "--direct-client requires a relative path"; dex=$2; shift 2 ;;
      --no-prefix) no_prefix=1; shift ;;
      *) die "Unknown option for link-folder: $1" ;;
    esac
  done

  [ -n "$gpath" ] || die "--path is required."
  case "$gpath" in /*) ;; *) die "--path must be an absolute POSIX path." ;; esac
  [ -d "$gpath" ] && [ -r "$gpath" ] || die "Folder does not exist or is not readable: $gpath"
  valid_driver "$driver" || die "--driver must be 'd9mt' or 'mullion'."
  [ "$driver" != "mullion" ] || require_mullion_supported

  # Strip trailing slash (except root)
  while [ "${#gpath}" -gt 1 ] && [ "${gpath%/}" != "$gpath" ]; do
    gpath="${gpath%/}"
  done

  # Pre-fill "SWG Legends" when SWGLonMac/Game is detected (ADR 0004)
  if [ -z "$name" ]; then
    case "$gpath" in
      */SWGLonMac/Game) name="SWG Legends" ;;
      *) name="${gpath##*/}" ;;
    esac
  fi

  # Auto-detect launcher / direct client if omitted
  if [ -z "$lex" ] || [ -z "$dex" ]; then
    local f rel lower
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      rel="${f#"$gpath/"}"
      lower="$(printf '%s' "${rel##*/}" | LC_ALL=C tr 'A-Z' 'a-z')"
      is_excluded_exe "${rel##*/}" && continue
      if [ -z "$dex" ]; then
        case "$lower" in swgclient*.exe) dex="$rel"; continue ;; esac
      fi
      if [ -z "$lex" ]; then
        case "$lower" in *launcher*.exe) lex="$rel"; continue ;; esac
      fi
    done < <(find "$gpath" -maxdepth 2 -type f -iname '*.exe' 2>/dev/null | LC_ALL=C sort)
  fi

  init_logfile
  phase 1
  step "Linking existing game folder ($name)"

  local create_args=(--name "$name" --source linked --game-path "$gpath" --driver "$driver")
  [ -z "$lex" ] || create_args+=(--launcher "$lex")
  [ -z "$dex" ] || create_args+=(--direct-client "$dex")

  local id
  create_server_instance "${create_args[@]}"
  id="$CREATED_SERVER_ID"
  [ -n "$id" ] || die "Failed to create linked server instance."

  if [ "$no_prefix" -eq 0 ]; then
    lock_acquire "$(server_lock "$id")"
    load_instance "$id"
    prepare_prefix_locked
    lock_release "$(server_lock "$id")"
  fi

  echo "id=$id"
  echo "@done Linked existing folder for $id ($name)."
}

cmd_run_installer() {
  local id="" installer="" name="" driver="d9mt"
  while [ $# -gt 0 ]; do
    case "$1" in
      --id) [ $# -ge 2 ] || die "--id requires a server id"; id=$2; shift 2 ;;
      --installer) [ $# -ge 2 ] || die "--installer requires a file path"; installer=$2; shift 2 ;;
      --name) [ $# -ge 2 ] || die "--name requires a value"; name=$2; shift 2 ;;
      --driver) [ $# -ge 2 ] || die "--driver requires d9mt or mullion"; driver=$2; shift 2 ;;
      *) die "Unknown option for run-installer: $1" ;;
    esac
  done

  [ -n "$installer" ] && [ -f "$installer" ] && [ -r "$installer" ] || die "Installer file not found or unreadable: ${installer:-<none>}"
  init_logfile

  if [ -z "$id" ]; then
    [ -n "$name" ] || die "--name is required when creating a new server instance via run-installer."
    valid_driver "$driver" || die "--driver must be 'd9mt' or 'mullion'."
    [ "$driver" != "mullion" ] || require_mullion_supported
    create_server_instance --name "$name" --source installer --driver "$driver"
    id="$CREATED_SERVER_ID"
    [ -n "$id" ] || die "Failed to create server instance."
  else
    valid_id "$id" || die "Invalid server id: $id"
    [ -f "$(server_json "$id")" ] || die "Server instance not found: $id"
  fi

  lock_acquire "$(server_lock "$id")"
  load_instance "$id"
  prepare_prefix_locked

  phase 4
  step "Running installer ${installer##*/} in isolated prefix for $INST_NAME"
  local args=("$installer")
  if is_nsis_installer "$installer"; then
    # NSIS installers accept /D=S:\ as the final argument (unquoted) to target the managed game folder
    args+=('/D=S:\')
  fi

  if [ -n "$DRY" ]; then
    echo "[dry-run] $RES/wine-wrapper.sh --env $(server_runtime "$id")/env --mode installer -- ${args[*]}"
  else
    /bin/bash "$RES/wine-wrapper.sh" --env "$(server_runtime "$id")/env" --mode installer -- "${args[@]}" || {
      lock_release "$(server_lock "$id")"
      die "Installer exited with an error (see $(server_logs "$id")/wine.log)."
    }
  fi

  # Scan for candidate launcher executables (game/ first, then standard drive_c/ locations)
  local candidates=() line
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    candidates[${#candidates[@]}]=$line
    echo "candidate=$line"
  done < <(scan_executables_for_loaded)

  if [ -z "$INST_LAUNCHER_EXE" ] && [ "${#candidates[@]}" -eq 1 ]; then
    INST_LAUNCHER_EXE="${candidates[0]}"
    write_instance
    write_server_runtime
    say "Detected launcher executable: $INST_LAUNCHER_EXE"
  fi

  lock_release "$(server_lock "$id")"
  echo "id=$id"
  echo "@done Installer finished for $id."
}

cmd_launch() {
  local id="${1:-}" force_direct=0 target_exe="" target_cwd="" mode="launcher"
  local target_args=() gpath prefix win_exe host_cwd
  [ -n "$id" ] || die "Usage: swg.sh launch <id> [--direct]"
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --direct) force_direct=1; shift ;;
      *) die "Unknown option for launch: $1" ;;
    esac
  done

  init_logfile
  valid_id "$id" || die "Invalid server id: $id"
  [ -f "$(server_json "$id")" ] || die "Server instance not found: $id"

  lock_acquire "$(server_lock "$id")"
  load_instance "$id"

  if [ "$INST_DRIVER" = "mullion" ]; then
    require_mullion_supported
  fi

  gpath="$(resolved_game_path)"
  prefix="$(server_prefix "$id")"
  if [ "$INST_SOURCE" = "linked" ]; then
    # Never create an empty directory for a missing linked folder (ADR 0004)
    [ -d "$gpath" ] && [ -r "$gpath" ] || die "Linked game folder is missing or unreadable: $gpath"
  fi

  if [ "$force_direct" -eq 1 ]; then
    [ "$INST_HAS_DIRECT" = "true" ] && [ -n "$INST_DIRECT_EXE" ] || die "No direct game client is configured for $INST_NAME."
    target_exe="$INST_DIRECT_EXE"
    if [ "${#INST_DIRECT_ARGS[@]}" -gt 0 ]; then target_args=("${INST_DIRECT_ARGS[@]}"); fi
    mode="game"
  elif [ "$INST_HAS_DIRECT" = "true" ] && [ "$INST_DIRECT_ENABLED" = "true" ]; then
    target_exe="$INST_DIRECT_EXE"
    if [ "${#INST_DIRECT_ARGS[@]}" -gt 0 ]; then target_args=("${INST_DIRECT_ARGS[@]}"); fi
    mode="game"
  elif [ -n "$INST_LAUNCHER_EXE" ]; then
    target_exe="$INST_LAUNCHER_EXE"
    target_cwd="$INST_LAUNCHER_CWD"
    if [ "${#INST_LAUNCHER_ARGS[@]}" -gt 0 ]; then target_args=("${INST_LAUNCHER_ARGS[@]}"); fi
    mode="launcher"
  else
    die "No launch executable is configured for $INST_NAME. Run an installer or choose an executable first."
  fi

  prepare_prefix_locked

  INST_LAST_PLAYED_AT="$(utc_now)"
  write_instance
  write_server_runtime
  lock_release "$(server_lock "$id")"

  win_exe="$(to_windows_path "$target_exe")"
  if [ -n "$target_cwd" ]; then
    host_cwd="$(to_host_path "$target_cwd" "$gpath" "$prefix")"
  else
    local host_exe
    host_exe="$(to_host_path "$target_exe" "$gpath" "$prefix")"
    host_cwd="${host_exe%/*}"
  fi
  [ -d "$host_cwd" ] || host_cwd="$gpath"

  phase 4
  step "Launching $INST_NAME ($target_exe)"
  if [ -n "$DRY" ]; then
    echo "[dry-run] $RES/wine-wrapper.sh --env $(server_runtime "$id")/env --mode $mode --cwd $host_cwd -- $win_exe ${target_args[*]+"${target_args[*]}"}"
    return 0
  fi

  /bin/bash "$RES/wine-wrapper.sh" --env "$(server_runtime "$id")/env" --mode "$mode" --cwd "$host_cwd" -- "$win_exe" ${target_args[@]+"${target_args[@]}"}
}

# --- Dispatch
cmd="${1:-}"
[ -n "$cmd" ] || { echo "usage: swg.sh <status|setup-engine|assemble-gamemode|app-set|server-list|server-create|server-inspect|server-update|server-set|server-remove|prepare-prefix|reset-prefix|ensure-d3dx9|scan-executables|run-installer|link-folder|launch> [args...]" >&2; exit 2; }
shift

case "$cmd" in
  status) cmd_status ${1+"$@"} ;;
  setup-engine) cmd_setup_engine ${1+"$@"} ;;
  assemble-gamemode) cmd_assemble_gamemode ${1+"$@"} ;;
  app-set) cmd_app_set ${1+"$@"} ;;
  server-list) cmd_server_list ${1+"$@"} ;;
  server-create) cmd_server_create ${1+"$@"} ;;
  server-inspect) cmd_server_inspect ${1+"$@"} ;;
  server-update) cmd_server_update ${1+"$@"} ;;
  server-set) cmd_server_set ${1+"$@"} ;;
  server-remove) cmd_server_remove ${1+"$@"} ;;
  prepare-prefix) cmd_prepare_prefix ${1+"$@"} ;;
  reset-prefix) cmd_reset_prefix ${1+"$@"} ;;
  ensure-d3dx9) cmd_ensure_d3dx9 ${1+"$@"} ;;
  scan-executables) cmd_scan_executables ${1+"$@"} ;;
  run-installer) cmd_run_installer ${1+"$@"} ;;
  link-folder) cmd_link_folder ${1+"$@"} ;;
  launch) cmd_launch ${1+"$@"} ;;
  *) echo "@error Unknown command: $cmd"; exit 2 ;;
esac
