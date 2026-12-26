#!/bin/bash
# SWG on Mac Wine wrapper
#
# Launches a server instance's Windows installer, server launcher, or direct game
# client under SWG on Mac's Wine engine and that server's isolated prefix.
#
# Usage:
#   wine-wrapper.sh --env <servers/<id>/runtime/env> [--mode launcher|game|installer] [--cwd <dir>] [--] <program> [args...]
#
# Runs under macOS's /bin/bash 3.2 (and bash on Linux for sandbox fixture tests).
set -euo pipefail

RES="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE=""
MODE="launcher"
WORK_DIR=""
STATE_CACHE_SEED_FILE="SwgClient_r.exe.d9mtstate"

while [ $# -gt 0 ]; do
  case "$1" in
    --env)
      [ $# -ge 2 ] || { echo "wine-wrapper: --env requires a path" >&2; exit 2; }
      ENV_FILE=$2
      shift 2
      ;;
    --mode)
      [ $# -ge 2 ] || { echo "wine-wrapper: --mode requires launcher, game, or installer" >&2; exit 2; }
      MODE=$2
      shift 2
      ;;
    --cwd)
      [ $# -ge 2 ] || { echo "wine-wrapper: --cwd requires a directory" >&2; exit 2; }
      WORK_DIR=$2
      shift 2
      ;;
    --)
      shift
      break
      ;;
    -*)
      echo "wine-wrapper: unknown option: $1" >&2
      exit 2
      ;;
    *)
      break
      ;;
  esac
done

case "$MODE" in
  launcher|game|installer) ;;
  *) echo "wine-wrapper: invalid mode: $MODE" >&2; exit 2 ;;
esac

[ $# -ge 1 ] || { echo "usage: wine-wrapper.sh --env <file> [--mode launcher|game|installer] [--cwd <dir>] [--] <program> [args...]" >&2; exit 2; }
[ -n "$ENV_FILE" ] && [ -f "$ENV_FILE" ] || { echo "wine-wrapper: missing env file: ${ENV_FILE:-<none>}" >&2; exit 1; }
# "." looks up a name without a slash in $PATH
case "$ENV_FILE" in */*) ;; *) ENV_FILE="./$ENV_FILE" ;; esac

# Preserve caller-provided WINEMSYNC and sandbox overrides before sourcing runtime/env
ORIG_MSYNC="${WINEMSYNC:-}"
ORIG_ROOT="${SWG_ON_MAC_ROOT:-}"
ORIG_MACOS_VER="${SWG_ON_MAC_MACOS_VERSION:-}"

set -a
# shellcheck source=/dev/null
. "$ENV_FILE"
set +a

# Only the game gets these, from export_app_identity
unset SWG_APP_ICON SWG_APP_NAME SWG_APP_BUNDLE SWG_APP_BUNDLE_ID \
  WINE_MAC_APP_ICON WINE_MAC_APP_NAME WINE_MAC_APP_BUNDLE WINE_MAC_APP_BUNDLE_ID \
  WINE_MACDRV_MOUSE_SCALE WINE_MAC_STEAM_OVERLAY

[ -z "$ORIG_MSYNC" ] || export WINEMSYNC="$ORIG_MSYNC"
if [ -n "$ORIG_ROOT" ]; then
  export SWG_ON_MAC_ROOT="$ORIG_ROOT"
fi
if [ -n "${SWG_ON_MAC_ROOT:-}" ] && [ -n "$ORIG_MACOS_VER" ]; then
  export SWG_ON_MAC_MACOS_VERSION="$ORIG_MACOS_VER"
fi

# Sandbox home isolation (ADR 0004): Wine must never touch the real $HOME
if [ -n "${SWG_ON_MAC_ROOT:-}" ]; then
  case "$SWG_ON_MAC_ROOT" in
    /*) ;;
    *) echo "wine-wrapper: SWG_ON_MAC_ROOT must be an absolute POSIX path" >&2; exit 2 ;;
  esac
  [ ! -d "$SWG_ON_MAC_ROOT" ] || SWG_ON_MAC_ROOT="$(cd "$SWG_ON_MAC_ROOT" && pwd -P)"
  export SWG_HOME="$SWG_ON_MAC_ROOT/home"
  export HOME="$SWG_HOME"
fi

[ -n "${SWG_ENGINE:-}" ] && [ -x "$SWG_ENGINE/bin/wine" ] || {
  echo "wine-wrapper: Wine engine is missing or not executable (${SWG_ENGINE:-<unset>})" >&2
  exit 1
}
[ -n "${SWG_PREFIX:-}" ] && [ -d "$SWG_PREFIX" ] || {
  echo "wine-wrapper: Wine prefix is missing (${SWG_PREFIX:-<unset>})" >&2
  exit 1
}

LOG_DIR="${SWG_LOG_DIR:-$HOME/Library/Logs/SWG on Mac/servers/${SWG_SERVER_ID:-unknown}}"
mkdir -p "$LOG_DIR"

# macOS version check for Mullion (ADR 0002 / ADR 0004: requires macOS 26.4+)
macos_version() {
  if [ -n "${SWG_ON_MAC_ROOT:-}" ] && [ -n "${SWG_ON_MAC_MACOS_VERSION:-}" ]; then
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
  maj="${maj:-0}"
  min="${min:-0}"
  [ "$maj" -gt 26 ] || { [ "$maj" -eq 26 ] && [ "$min" -ge 4 ]; }
}

if [ "${SWG_DRIVER:-d9mt}" = "mullion" ] && ! mullion_supported; then
  v="$(macos_version)"
  echo "wine-wrapper: Mullion (DirectX 12) requires macOS 26.4 or later (current: ${v:-unknown}). Switch this server to d9mt in Settings." >&2
  exit 1
fi

# Clean loader variables inherited from any parent Wine/app process
unset WINELOADER WINELOADERNOEXEC WINEPRELOADRESERVE WINEPRELOADERDUMMYVAR WINESERVER WINESERVERSOCKET \
  WINEDLLPATH DYLD_FALLBACK_LIBRARY_PATH
export WINEPREFIX="$SWG_PREFIX"
export WINEMSYNC="${WINEMSYNC:-1}"
export WINEDEBUG="${WINEDEBUG:--all}"

# Ensure per-server FEX and shader cache directories exist
[ -z "${FEX_APP_DATA_LOCATION:-}" ] || mkdir -p "$FEX_APP_DATA_LOCATION"
case "${SWG_DRIVER:-d9mt}" in
  d9mt)
    [ -z "${D9MT_AIR_CACHE:-}" ] || mkdir -p "${D9MT_AIR_CACHE%/*}"
    [ -z "${D9MT_PSO_ARCHIVE_DIR:-}" ] || mkdir -p "$D9MT_PSO_ARCHIVE_DIR"
    [ -z "${D9MT_STATE_CACHE:-}" ] || mkdir -p "$D9MT_STATE_CACHE"
    # SWG uses more pipelines across planets and settings than d9mt keeps by default (1024)
    export D9MT_STATE_CACHE_MAX="${D9MT_STATE_CACHE_MAX:-2048}"
    # A read-only list of pipelines to start from: the server's own, else the app's. None is shipped
    # yet, and a d9mt that doesn't know the variable ignores it. Set but empty turns it off.
    if [ -z "${D9MT_STATE_CACHE_SEED+set}" ]; then
      for seed in "${SWG_PREFIX%/*}/d9mt/$STATE_CACHE_SEED_FILE" "$RES/d9mt/$STATE_CACHE_SEED_FILE"; do
        if [ -f "$seed" ] && [ -r "$seed" ]; then
          export D9MT_STATE_CACHE_SEED="$seed"
          break
        fi
      done
    fi
    case "${SWG_FPS_LIMIT:-0}" in
      0) unset D9MT_FPS_CAP ;;
      *) export D9MT_FPS_CAP="$SWG_FPS_LIMIT" ;;
    esac
    ;;
  mullion)
    [ -z "${MULLION_SHADER_CACHE_PATH:-}" ] || mkdir -p "$MULLION_SHADER_CACHE_PATH"
    export MULLION_LOG_PATH="$LOG_DIR"
    export MULLION_DIAG_PATH="$LOG_DIR"
    export MULLION_TRACE_DIR="$LOG_DIR"
    if [ "${SWG_DEBUG_LOGGING:-0}" = "1" ]; then
      export MULLION_SESSION_HEADER=1
      export MULLION_STATS=1
      export MULLION_MEMSTATS=1
    fi
    ;;
esac

if [ "${SWG_NATIVE_FULLSCREEN:-0}" = "1" ]; then
  export WINEDEBUG="${WINEDEBUG:--all},warn+nativefs"
fi

# Resolve helper directory (SWG_HELPERS_DIR, else helpers beside this script)
HELPERS_DIR="${SWG_HELPERS_DIR:-$RES/helpers}"
HOLD_LAUNCHER=""
SETSID_EXEC=""
[ -f "$HELPERS_DIR/hold-launcher" ] && [ -x "$HELPERS_DIR/hold-launcher" ] && HOLD_LAUNCHER="$HELPERS_DIR/hold-launcher"
[ -f "$HELPERS_DIR/setsid-exec" ] && [ -x "$HELPERS_DIR/setsid-exec" ] && SETSID_EXEC="$HELPERS_DIR/setsid-exec"

# Start or reuse this prefix's isolated Wine session
start_wine_session() {
  local hl=0
  if [ -n "$HOLD_LAUNCHER" ]; then
    "$HOLD_LAUNCHER" --start-session "$LOG_DIR/wineserver.log" </dev/null >/dev/null 2>>"$LOG_DIR/hold.log" || hl=$?
    case "$hl" in
      0|3) return 0 ;;
    esac
  fi
  if [ -x "$SWG_ENGINE/bin/wineserver" ]; then
    if [ -n "$SETSID_EXEC" ]; then
      "$SETSID_EXEC" "$SWG_ENGINE/bin/wineserver" -p10 </dev/null >/dev/null 2>>"$LOG_DIR/wineserver.log" || true
    else
      "$SWG_ENGINE/bin/wineserver" -p10 </dev/null >/dev/null 2>>"$LOG_DIR/wineserver.log" || true
    fi
  fi
}

# Rotate wine.log (keep last 4 previous sessions as wine.log.1 .. wine.log.4)
rotate_wine_log() {
  local i
  [ -f "$LOG_DIR/wine.log" ] || return 0
  for i in 3 2 1; do
    [ ! -f "$LOG_DIR/wine.log.$i" ] || mv -f "$LOG_DIR/wine.log.$i" "$LOG_DIR/wine.log.$((i + 1))"
  done
  mv -f "$LOG_DIR/wine.log" "$LOG_DIR/wine.log.1"
}

game_mode_on() {
  [ "$MODE" != "installer" ] && [ "${SWG_GAME_MODE:-1}" = "1" ] && [ -n "${SWG_GAMEMODE_APP:-}" ]
}

# Sanitized session settings line for wine.log (paths replaced with "(a path)")
session_settings() {
  printf 'driver=%s mode=%s debug-logging=%s hud=%s game-mode=%s native-fullscreen=%s' \
    "${SWG_DRIVER:-d9mt}" "$MODE" \
    "$([ "${SWG_DEBUG_LOGGING:-0}" = "1" ] && echo on || echo off)" \
    "$([ "${MTL_HUD_ENABLED:-0}" = "1" ] && echo on || echo off)" \
    "$(game_mode_on && echo on || echo off)" \
    "$([ "${SWG_NATIVE_FULLSCREEN:-0}" = "1" ] && echo on || echo off)"
  env | LC_ALL=C grep -E '^(D9MT|DXVK|MULLION|MTL)_[A-Za-z0-9_]*=' | LC_ALL=C sort | LC_ALL=C awk '{
    n = $0; sub(/=.*/, "", n); v = substr($0, length(n) + 2)
    if (v ~ /[\/\\]/) v = "(a path)"
    else { gsub(/[^A-Za-z0-9,.;:_+=-]/, "", v); v = substr(v, 1, 80) }
    printf " %s=%s", n, v
  }'
}

# Resolve engine loader for macOS Game Mode linking (engine-agnostic: ADR 0003)
engine_loader_path() {
  local arch="${SWG_ENGINE_ARCH:-x86_64}"
  if [ -f "$SWG_ENGINE/bin/wine-preloader" ]; then
    echo "$SWG_ENGINE/bin/wine-preloader"
  elif [ -f "$SWG_ENGINE/lib/wine/${arch}-unix/wine" ]; then
    echo "$SWG_ENGINE/lib/wine/${arch}-unix/wine"
  fi
}

gamemode_log() {
  { date '+%Y-%m-%d %H:%M:%S'; echo "$1"; } >>"$LOG_DIR/gamemode.log"
}

setup_gamemode() {
  game_mode_on || return 0
  # The arm64 engine's Mac driver only needs the bundle, export_app_identity names it
  if [ "${SWG_ENGINE_ARCH:-x86_64}" = "aarch64" ]; then
    if [ -z "${SWG_GAMEMODE_ID:-}" ]; then
      gamemode_log "game mode skipped: SWG_GAMEMODE_ID is not set"
    elif [ -f "$SWG_GAMEMODE_APP/Contents/Info.plist" ]; then
      gamemode_log "game mode: bundle=$SWG_GAMEMODE_APP (WINE_MAC_APP_BUNDLE)"
    else
      gamemode_log "game mode skipped: $SWG_GAMEMODE_APP/Contents/Info.plist is missing"
    fi
    return 0
  fi
  [ "$(uname -s)" = "Darwin" ] || return 0

  local gm_exe_name="${SWG_GAMEMODE_EXE:-SWGGame}"
  local gm_exe="$SWG_GAMEMODE_APP/Contents/MacOS/$gm_exe_name"
  local ntdll="$SWG_GAMEMODE_APP/Contents/MacOS/ntdll.so"
  local loader gm_id gm_m gm_dir user_tmp prog_base

  loader="$(engine_loader_path)"
  if [ -z "$loader" ] || [ ! -x "$gm_exe" ] || ! cmp -s "$loader" "$gm_exe" 2>/dev/null; then
    gamemode_log "game mode skipped: $gm_exe missing, not executable or differs from ${loader:-<none>}"
    return 0
  fi
  # A link from an earlier start may stay: Wine uses it only while WINEDLLPATH is set
  if [ ! -L "$ntdll" ] || [ ! -f "$ntdll" ] || [ ! -r "$ntdll" ]; then
    gamemode_log "game mode skipped: $ntdll is missing or leads to no readable file"
    return 0
  fi

  user_tmp="${SWG_USER_TMP:-$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || printf '%s/' "${TMPDIR:-/tmp}")}"
  case "$user_tmp" in */) ;; *) user_tmp="$user_tmp/" ;; esac
  # GNU stat, when it comes first in PATH, takes -f for something else and prints other text
  gm_id="$(stat -f '%i-%z' "$loader" 2>/dev/null || true)"
  gm_m="$(stat -f '%Fm' "$loader" 2>/dev/null || true)"
  if ! [[ $gm_id =~ ^[0-9]+-[0-9]+$ && $gm_m =~ ^[0-9]+\.[0-9]+$ ]]; then
    gamemode_log "game mode skipped: stat can't read the inode, size and time of $loader"
    return 0
  fi
  gm_dir="${user_tmp}winetemp-$gm_id-${gm_m%.*}-$((10#${gm_m#*.}))"
  # shellcheck disable=SC2174 # only winetemp-* needs mode 700: the temporary folder it is in exists
  if ! { mkdir -p -m 700 "$gm_dir" && ln -sfn "$gm_exe" "$gm_dir/wine"; } 2>>"$LOG_DIR/gamemode.log"; then
    gamemode_log "game mode skipped: can't link $gm_dir/wine to $gm_exe"
    return 0
  fi
  export WINEDLLPATH="$SWG_ENGINE/lib/wine"
  prog_base="${1##*[/\\]}"
  gamemode_log "game mode: $gm_dir/wine -> $gm_exe (target: $prog_base)"
}

# The first readable icon: the Game Mode bundle's, else the app's
app_icon() {
  local bundle="${SWG_GAMEMODE_APP:-}" icon
  for icon in ${bundle:+"$bundle/Contents/Resources/app.icns"} "$RES/AppIcon.icns"; do
    if [ -s "$icon" ] && [ -r "$icon" ]; then
      printf '%s\n' "$icon"
      return 0
    fi
  done
  return 1
}

# The icon and name in the Dock, Cmd+Tab and the menu bar, for the app's Mac driver
# (patches/winemac-app-icon.patch), for either driver. A server launcher gets them too: the game
# client it starts inherits its environment. The Dock takes the name from the file name of the bundle
# the process says it belongs to: the Game Mode bundle, also with Game Mode off (macOS decides that by
# the program's own path, which this doesn't change). Without an icon Wine makes one from the exe's.
# The arm64 engine's Mac driver has its own names for these. There the bundle does turn Game Mode on, so
# it is left out with Game Mode off.
export_app_identity() {
  local bundle="${SWG_GAMEMODE_APP:-}" icon
  [ "$MODE" != "installer" ] || return 0
  if [ "${SWG_ENGINE_ARCH:-x86_64}" = "aarch64" ]; then
    export WINE_MAC_APP_NAME="Star Wars Galaxies"
    if game_mode_on && [ -f "$bundle/Contents/Info.plist" ] && [ -n "${SWG_GAMEMODE_ID:-}" ]; then
      export WINE_MAC_APP_BUNDLE="$bundle" WINE_MAC_APP_BUNDLE_ID="$SWG_GAMEMODE_ID"
    fi
    if icon="$(app_icon)"; then export WINE_MAC_APP_ICON="$icon"; fi
    if [ "${SWG_RAW_MOUSE:-1}" = "1" ] && [ -n "${SWG_MOUSE_SPEED:-}" ]; then
      export WINE_MACDRV_MOUSE_SCALE="$SWG_MOUSE_SPEED"
    fi
    return 0
  fi
  export SWG_APP_NAME="Star Wars Galaxies"
  if [ -n "$bundle" ] && [ -d "$bundle" ] && [ -n "${SWG_GAMEMODE_ID:-}" ]; then
    export SWG_APP_BUNDLE="$bundle" SWG_APP_BUNDLE_ID="$SWG_GAMEMODE_ID"
  fi
  if icon="$(app_icon)"; then export SWG_APP_ICON="$icon"; fi
}

start_wine_session
setup_gamemode "$1"
export_app_identity

# One NAME=value line per variable, a line break in a value (WINE_COMPATDB has one) as \n
effective_env() {
  local n v nl=$'\n'
  for n in $(compgen -e | LC_ALL=C grep -E '^(WINE|DYLD_|SWG_|DXVK_|MTL_|D9MT_|MULLION_|FEX_|ROSETTA_|LANG$|LC_)' | LC_ALL=C sort); do
    v="${!n}"
    printf '%s=%s\n' "$n" "${v//$nl/\\n}"
  done
}

# Record effective Wine/driver environment (never command-line arguments)
{
  date '+%Y-%m-%d %H:%M:%S'
  echo "server_id=${SWG_SERVER_ID:-unknown}"
  echo "mode=$MODE"
  echo "target=${1##*[/\\]}"
  effective_env
} >"$LOG_DIR/effective-env.txt"

rotate_wine_log
{
  echo "SWG on Mac ${SWG_ON_MAC_VERSION:-dev}: server ${SWG_SERVER_ID:-unknown}, engine ${SWG_ENGINE_ID:-unknown} (${SWG_ENGINE_ARCH:-unknown}), driver ${SWG_DRIVER:-d9mt}, started $(date '+%Y-%m-%d %H:%M:%S')"
  echo "SWG on Mac settings: $(session_settings)"
} >"$LOG_DIR/wine.log"

if [ -n "$WORK_DIR" ]; then
  cd "$WORK_DIR" || { echo "wine-wrapper: working directory not accessible: $WORK_DIR" >&2; exit 1; }
fi

session_note="${SWG_SERVER_ID:-unknown}:${MODE}:${1##*[/\\]}"

if [ -n "$HOLD_LAUNCHER" ]; then
  exec "$HOLD_LAUNCHER" --run-game "$LOG_DIR/hold.log" "$session_note" "$SWG_ENGINE/bin/wine" "$@" </dev/null >>"$LOG_DIR/wine.log" 2>&1
fi

exec "$SWG_ENGINE/bin/wine" "$@" </dev/null >>"$LOG_DIR/wine.log" 2>&1
