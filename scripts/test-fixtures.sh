#!/bin/bash
# Fixture test suite for SWG on Mac's shell backend, Wine wrapper, and redacted log collector.
#
# Runs strictly inside an isolated temporary root with SWG_ON_MAC_ROOT set, never touching
# ~/Library/... and never requiring real Wine or real SWG server files. Stand-in traps for
# wine/wine64/wineserver/wineboot/open/osascript/curl are placed first on PATH so any accidental
# call to system Wine, macOS UI tools or the network fails the suite.
#
# Usage:
#   scripts/test-fixtures.sh [group...]
#
# Groups (default: all):
#   sandbox-isolation instance-crud link-existing-folder drivers-and-settings
#   game-mode-and-app-identity engine-overlays state-cache prefix-lifecycle-and-installer wine-wrapper collect-logs-redaction driver-pins build-ntdll arm64-staging
#   arm64-engine protocol-and-self swgl-migration jar-launcher
#
# Env:
#   FIXTURE_ROOT=/abs/new/dir   use a specific non-existent directory as the test root
#   KEEP=1                      keep the test root after a passing run
set -Eeuo pipefail
trap 'rc=$?; echo "  FAIL test-fixtures aborted at line $LINENO (exit $rc)" >&2' ERR

REPO="$(cd "$(dirname "$0")/.." && pwd)"
SWG_SH="$REPO/src/swg.sh"
COLLECT_SH="$REPO/src/collect-logs.sh"

FX_ALL="sandbox-isolation instance-crud link-existing-folder drivers-and-settings game-mode-and-app-identity engine-overlays state-cache prefix-lifecycle-and-installer wine-wrapper collect-logs-redaction driver-pins build-ntdll arm64-staging arm64-engine protocol-and-self swgl-migration jar-launcher"
FX_GROUPS="${*:-$FX_ALL}"
for g in $FX_GROUPS; do
  case " $FX_ALL " in
    *" $g "*) ;;
    *) echo "unknown fixture group: $g (groups: $FX_ALL)" >&2; exit 2 ;;
  esac
done

pass=0
fail=0
ok() { echo "  ok   $*"; pass=$((pass + 1)); }
# To stderr: some checks have their stdout discarded
bad() { echo "  FAIL $*" >&2; fail=$((fail + 1)); }
check() {
  local what=$1
  shift
  if "$@"; then ok "$what"; else bad "$what"; fi
}
check_fail() {
  local what=$1
  shift
  if "$@"; then bad "$what (unexpectedly succeeded)"; else ok "$what"; fi
}
# refuses <what> <text> <command...>: it fails with an @error that has the text. Its output is in OUT.
OUT=""
refuses() {
  local what=$1 text=$2 rc=0
  shift 2
  # bash 3.2 runs the ERR trap in here in spite of the ||
  OUT="$(trap - ERR; "$@" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ] && grep -q -- "^@error .*$text" <<<"$OUT"; then ok "$what"; else bad "$what (exit $rc: ${OUT##*$'\n'})"; fi
}
# lacks <grep args>: the file is readable and has no match
lacks() {
  local rc=0
  grep -q "$@" || rc=$?
  [ "$rc" -eq 1 ]
}
sha256_file() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    sha256sum "$1" | cut -d' ' -f1
  fi
}

if [ -n "${FIXTURE_ROOT:-}" ]; then
  [ ! -e "$FIXTURE_ROOT" ] && [ ! -L "$FIXTURE_ROOT" ] || { echo "FIXTURE_ROOT=$FIXTURE_ROOT already exists" >&2; exit 2; }
  mkdir -p "$FIXTURE_ROOT"
  ROOT="$(cd "$FIXTURE_ROOT" && pwd -P)"
else
  ROOT="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/swg-fixtures.XXXXXX")" && pwd -P)"
fi

echo "== SWG on Mac fixtures in $ROOT"

mkdir -p "$ROOT/home" "$ROOT/root" "$ROOT/stand-ins"
for prog in wine wine64 wineserver wineboot open osascript curl; do
  cat >"$ROOT/stand-ins/$prog" <<EOF
#!/bin/bash
echo "$prog \$*" >>"$ROOT/started.txt"
echo "test-fixtures: unexpected system call to $prog: \$*" >&2
exit 127
EOF
  chmod 755 "$ROOT/stand-ins/$prog"
done

export HOME="$ROOT/home"
export SWG_ON_MAC_ROOT="$ROOT/root"
export PATH="$ROOT/stand-ins:$PATH"
export SWG_ON_MAC_MACOS_VERSION="26.4"
unset SWG_ON_MAC_DRY_RUN SWG_ON_MAC_ENGINE_ID SWG_ON_MAC_ENGINE_ARCH SWG_ON_MAC_D3DX9_SHA256 SWG_ON_MAC_LSREGISTER
unset SWG_ON_MAC_JRE_HOME SWG_ON_MAC_ARM64_COMPONENTS SWG_ON_MAC_ARM64_STANDIN SWG_ON_MAC_COMPONENTS_DIR SWG_ON_MAC_PREBUILT_LOCK
unset SWG_ON_MAC_CACHE_DIR SWG_ON_MAC_REQUIRE_DRIVERS FEX_HARDWARE_TSO FEX_APP_DATA_LOCATION
unset WINEMSYNC D9MT_STATE_CACHE D9MT_STATE_CACHE_MAX D9MT_STATE_CACHE_SEED

APP_SUP="$SWG_ON_MAC_ROOT/home/Library/Application Support/SWG on Mac"
CACHES="$SWG_ON_MAC_ROOT/home/Library/Caches/SWG on Mac"
LOGS="$SWG_ON_MAC_ROOT/home/Library/Logs/SWG on Mac"

# Helper: plant a sandbox-local stub Wine engine (never touches system PATH)
plant_stub_engine() {
  local eid="${1:-cx-26.3.0-8-x86_64}" arch="${2:-x86_64}"
  local ed="$APP_SUP/engines/$eid"
  local trace="$ROOT/stub-wine-trace.log"
  mkdir -p "$ed/bin" "$ed/lib/wine/${arch}-unix" "$ed/lib/wine/dxgi/dxmt"

  printf 'stub-loader-%s-%s\n' "$eid" "$arch" >"$ed/lib/wine/${arch}-unix/wine"
  chmod 755 "$ed/lib/wine/${arch}-unix/wine"
  printf 'stub-ntdll\n' >"$ed/lib/wine/${arch}-unix/ntdll.so"
  chmod 755 "$ed/lib/wine/${arch}-unix/ntdll.so"

  cat >"$ed/bin/wine" <<EOF
#!/bin/bash
printf 'WINE HOME=%s WINEPREFIX=%s ARGS=%s\n' "\${HOME:-}" "\${WINEPREFIX:-}" "\$*" >>"$trace"
printf 'IDENTITY %s|%s|%s|%s|%s\n' "\${1##*[/\\\\]}" "\${SWG_APP_NAME-none}" "\${SWG_APP_ICON-none}" "\${SWG_APP_BUNDLE-none}" "\${SWG_APP_BUNDLE_ID-none}" >>"$trace"
if [ "\${1:-}" = "wineboot" ]; then
  mkdir -p "\$WINEPREFIX/drive_c/windows/system32" "\$WINEPREFIX/dosdevices"
  [ -f "\$WINEPREFIX/user.reg" ] || printf 'WINE REGISTRY Version 2\n\n[Software\\\\Wine] 1700000000\n' >"\$WINEPREFIX/user.reg"
  exit 0
fi
if [ -n "\${SWG_STUB_INSTALL_DROP:-}" ]; then
  mkdir -p "\${SWG_STUB_INSTALL_DROP%/*}"
  printf 'MZstub-exe' >"\$SWG_STUB_INSTALL_DROP"
fi
echo "stub-wine ran: \$*"
exit 0
EOF
  chmod 755 "$ed/bin/wine"

  cat >"$ed/bin/wineserver" <<EOF
#!/bin/bash
printf 'WINESERVER HOME=%s WINEPREFIX=%s ARGS=%s\n' "\${HOME:-}" "\${WINEPREFIX:-}" "\$*" >>"$trace"
printf 'IDENTITY wineserver|%s|%s|%s|%s\n' "\${SWG_APP_NAME-none}" "\${SWG_APP_ICON-none}" "\${SWG_APP_BUNDLE-none}" "\${SWG_APP_BUNDLE_ID-none}" >>"$trace"
exit 0
EOF
  chmod 755 "$ed/bin/wineserver"

  printf 'engine_id=%s\nengine_arch=%s\nengine_sha256=stub\nupdated_at=2026-12-07T00:00:00Z\n' "$eid" "$arch" >"$ed/.engine-stamp"
}

plant_stub_d3dx9() {
  local cache="$CACHES/downloads/d3dx9/d3dx9_31.dll"
  mkdir -p "${cache%/*}"
  printf 'STUB-D3DX9-31-DLL-CONTENT\n' >"$cache"
  export SWG_ON_MAC_D3DX9_SHA256
  SWG_ON_MAC_D3DX9_SHA256="$(sha256_file "$cache")"
}

# plant_mac_bin: elsewhere than on macOS, stand-ins for uname and BSD stat -f, first on PATH in MAC_PATH
plant_mac_bin() {
  MAC_PATH="$PATH"
  [ "$(uname -s)" != "Darwin" ] || return 0
  mkdir -p "$ROOT/mac-bin"
  printf '#!/bin/bash\necho Darwin\n' >"$ROOT/mac-bin/uname"
  cat >"$ROOT/mac-bin/stat" <<'EOF'
#!/bin/bash
fmt=$2
shift 2
case "$fmt" in
  %Fm) echo 7.000000008 ;;
  %i-%z) echo 1-2 ;;
  %z) exec /usr/bin/stat -c %s "$@" ;;
  "%m %z %N") exec /usr/bin/stat -c '%Y %s %n' "$@" ;;
  *) echo "stand-in stat: unexpected format: $fmt" >&2; exit 64 ;;
esac
EOF
  chmod 755 "$ROOT/mac-bin/uname" "$ROOT/mac-bin/stat"
  MAC_PATH="$ROOT/mac-bin:$PATH"
}

# --- Group 1: sandbox-isolation
fx_sandbox_isolation() {
  local out
  check_fail "rejects relative SWG_ON_MAC_ROOT" env SWG_ON_MAC_ROOT="relative/path" /bin/bash "$SWG_SH" status
  out="$(/bin/bash "$SWG_SH" status)"
  check "status prints engine_id" grep -qx 'engine_id=cx-26.3.0-8-x86_64' <<<"$out"
  check "status prints engine_arch=x86_64" grep -qx 'engine_arch=x86_64' <<<"$out"
  check "status prints server_count=0 in empty sandbox" grep -qx 'server_count=0' <<<"$out"
  check "status points app_support inside SWG_ON_MAC_ROOT" grep -qxF "app_support=$APP_SUP" <<<"$out"
  out="$(/bin/bash "$SWG_SH" server-list)"
  check "server-list empty initially" test -z "$out"
}

# --- Group 2: instance-crud
fx_instance_crud() {
  local out id1 id2 id3 id_punct id_long insp json_file edit what
  plant_stub_engine
  plant_stub_d3dx9

  out="$(/bin/bash "$SWG_SH" server-create --name "SWG Restoration" --source installer --driver d9mt)"
  id1="$(printf '%s\n' "$out" | sed -n 's/^id=//p' | head -1)"
  check "creates slug swg-restoration" test "$id1" = "swg-restoration"
  check "creates managed game/ dir for installer source" test -d "$APP_SUP/servers/$id1/game"
  check "creates instance.json" test -f "$APP_SUP/servers/$id1/instance.json"
  check "creates runtime/env" test -f "$APP_SUP/servers/$id1/runtime/env"
  check "creates runtime/d9mt.conf" test -f "$APP_SUP/servers/$id1/runtime/d9mt.conf"
  check "installer instance.json forbids gamePath" lacks '"gamePath"' "$APP_SUP/servers/$id1/instance.json"
  check "instance.json contains no JSON null" lacks ': null' "$APP_SUP/servers/$id1/instance.json"
  check "app.json records activeServerId" grep -q "\"activeServerId\": \"$id1\"" "$APP_SUP/app.json"

  # Slug collisions & edge cases
  id2="$(/bin/bash "$SWG_SH" server-create --name "SWG Restoration" --source installer | sed -n 's/^id=//p' | head -1)"
  id3="$(/bin/bash "$SWG_SH" server-create --name "SWG Restoration" --source installer | sed -n 's/^id=//p' | head -1)"
  check "slug collision appends -2" test "$id2" = "swg-restoration-2"
  check "slug collision appends -3" test "$id3" = "swg-restoration-3"

  id_punct="$(/bin/bash "$SWG_SH" server-create --name "!!! --- @@@" --source installer | sed -n 's/^id=//p' | head -1)"
  check "non-alphanumeric displayName falls back to server" test "$id_punct" = "server"

  id_long="$(/bin/bash "$SWG_SH" server-create --name "A Very Long Star Wars Galaxies Community Server Name Exceeding Sixty Characters Total" --source installer | sed -n 's/^id=//p' | head -1)"
  check "long slug truncated to <= 60 chars" test "${#id_long}" -le 60

  # Backslash and escape sequence preservation in JSON strings (Windows args & names)
  local id_bs bs_json
  id_bs="$(/bin/bash "$SWG_SH" server-create --name 'Back\slash \n Name' --source installer --launcher "Launcher.exe" --launcher-arg 'C:\foo' --launcher-arg 'C:\Games\new' | sed -n 's/^id=//p' | head -1)"
  bs_json="$APP_SUP/servers/$id_bs/instance.json"
  check "creates server with backslashes in name and Windows args" test -f "$bs_json"
  check "preserves literal backslash-n in displayName" grep -qF 'displayName=Back\slash \n Name' <<<"$(/bin/bash "$SWG_SH" server-inspect "$id_bs")"
  check "preserves literal C:\\foo in instance.json" grep -qF '"C:\\foo"' "$bs_json"
  check "preserves literal C:\\Games\\new in instance.json" grep -qF '"C:\\Games\\new"' "$bs_json"
  /bin/bash "$SWG_SH" server-remove "$id_bs" --delete-game >/dev/null

  # Rename keeps id stable
  /bin/bash "$SWG_SH" server-update "$id1" --name "Restoration III" >/dev/null
  insp="$(/bin/bash "$SWG_SH" server-inspect "$id1")"
  check "rename updates displayName" grep -qx 'displayName=Restoration III' <<<"$insp"
  check "rename preserves original id" grep -qx 'id=swg-restoration' <<<"$insp"
  check "unconfigured launch target reported launchable=no" grep -qx 'launchable=no' <<<"$insp"
  refuses "launch refuses unconfigured server" "No launch executable is configured" /bin/bash "$SWG_SH" launch "$id1"

  # Path validation negative controls
  check_fail "rejects installer with --game-path" /bin/bash "$SWG_SH" server-create --name "Bad" --source installer --game-path "/tmp"
  check_fail "rejects leading slash in --launcher" /bin/bash "$SWG_SH" server-update "$id1" --launcher "/etc/passwd"
  check_fail "rejects .. traversal in --launcher" /bin/bash "$SWG_SH" server-update "$id1" --launcher "../evil.exe"
  check_fail "rejects .. traversal in C:/ launcher path" /bin/bash "$SWG_SH" server-update "$id1" --launcher "C:/Program Files/../evil.exe"
  check "accepts C:/ path in --launcher" /bin/bash "$SWG_SH" server-update "$id1" --launcher "C:/Program Files/SWG/Launcher.exe" >/dev/null

  # Schema negative controls (no silent overwrite!)
  json_file="$APP_SUP/servers/$id2/instance.json"
  cp "$json_file" "$ROOT/id2-backup.json"
  sed 's/"schemaVersion": 1/"schemaVersion": 2/' "$ROOT/id2-backup.json" >"$json_file"
  refuses "rejects unsupported schemaVersion > 1" "Unsupported schemaVersion 2" /bin/bash "$SWG_SH" server-inspect "$id2"
  refuses "server-update refuses unsupported schemaVersion" "Unsupported schemaVersion 2" /bin/bash "$SWG_SH" server-update "$id2" --name "Overwritten"
  refuses "server-set refuses unsupported schemaVersion" "Unsupported schemaVersion 2" /bin/bash "$SWG_SH" server-set "$id2" graphics.vsync false
  check "does not overwrite unsupported schemaVersion file" grep -q '"schemaVersion": 2' "$json_file"

  printf '{ invalid json\n' >"$json_file"
  check_fail "rejects corrupted instance.json" /bin/bash "$SWG_SH" server-inspect "$id2"

  sed 's/"source": "installer",/"source": "installer", "gamePath": "\/tmp",/' "$ROOT/id2-backup.json" >"$json_file"
  check_fail "rejects installer instance.json with gamePath" /bin/bash "$SWG_SH" server-inspect "$id2"

  sed 's/"displayName": "SWG Restoration",/"displayName": "SWG Restoration", "lastPlayedAt": null,/' "$ROOT/id2-backup.json" >"$json_file"
  check_fail "rejects JSON null in instance.json" /bin/bash "$SWG_SH" server-inspect "$id2"

  # A value of another type is refused, not read as a default and written over
  for edit in '.launcher.executable=[1]' '.launcher.workingDirectory={}' '.launcher.arguments="x"' '.launcher.arguments=[1]' \
    '.settings.graphics.vsync=[]' '.prefix.d3dxInstalled="maybe"'; do
    what="${edit%%=*}"
    jq "$edit" "$ROOT/id2-backup.json" >"$json_file"
    cp "$json_file" "$ROOT/id2-edited.json"
    refuses "$edit: server-inspect refuses it" "Invalid ${what#.}" /bin/bash "$SWG_SH" server-inspect "$id2"
    refuses "$edit: server-set refuses it" "Invalid ${what#.}" /bin/bash "$SWG_SH" server-set "$id2" graphics.vsync true
    check "$edit: the file stays as it was" cmp -s "$ROOT/id2-edited.json" "$json_file"
  done
  # plutil reads these too
  for edit in '[1]' '{ schemaVersion = 1; }' '{ "schemaVersion" = 1; }' \
    '<?xml version="1.0"?><plist version="1.0"><dict><key>schemaVersion</key><integer>1</integer></dict></plist>'; do
    printf '%s\n' "$edit" >"$json_file"
    refuses "not a JSON object: $edit" "Invalid or unreadable instance metadata" /bin/bash "$SWG_SH" server-inspect "$id2"
  done
  cp "$ROOT/id2-backup.json" "$json_file"
  refuses "rejects a frameRateLimit JSON can't hold" "graphics.frameRateLimit" /bin/bash "$SWG_SH" server-set "$id2" graphics.frameRateLimit 060

  cp "$APP_SUP/app.json" "$ROOT/app-backup.json"
  jq '.activeServerId={}' "$ROOT/app-backup.json" >"$APP_SUP/app.json"
  refuses "app.json: rejects an activeServerId that is no string" "Invalid activeServerId" /bin/bash "$SWG_SH" status
  cp "$ROOT/app-backup.json" "$APP_SUP/app.json"

  # Stale lock reclamation & active lock contention
  local dead_pid holder_pid
  true &
  dead_pid=$!
  wait "$dead_pid"
  mkdir -p "$APP_SUP/servers/$id1/.lock"
  echo "$dead_pid" >"$APP_SUP/servers/$id1/.lock/pid"
  ln -s "$dead_pid" "$APP_SUP/servers/$id1/.lock.reclaiming"   # and its reclaimer died too
  check "reclaims stale server .lock with dead PID" /bin/bash "$SWG_SH" server-update "$id1" --name "Restoration Reclaimed" >/dev/null
  check "stale .lock removed after operation" test ! -d "$APP_SUP/servers/$id1/.lock" -a ! -L "$APP_SUP/servers/$id1/.lock.reclaiming"

  mkdir -p "$APP_SUP/.app.lock"
  echo "$dead_pid" >"$APP_SUP/.app.lock/pid"
  check "reclaims stale .app.lock with dead PID" /bin/bash "$SWG_SH" app-set checkForUpdates false >/dev/null
  check "SWG_LOCK_TIMEOUT=08 is 8 seconds, not a bad octal" env SWG_LOCK_TIMEOUT=08 /bin/bash "$SWG_SH" app-set checkForUpdates true >/dev/null

  # Active lock held by live PID blocks concurrent writer
  sleep 60 &
  holder_pid=$!
  mkdir -p "$APP_SUP/servers/$id1/.lock"
  echo "$holder_pid" >"$APP_SUP/servers/$id1/.lock/pid"
  refuses "live .lock blocks concurrent server-update" "Another SWG on Mac operation is in progress" env SWG_LOCK_TIMEOUT=1 /bin/bash "$SWG_SH" server-update "$id1" --name "Blocked"
  rm -rf "$APP_SUP/servers/$id1/.lock"

  # The engine is shared by all servers: a second setup waits for the first
  mkdir "$APP_SUP/.engine.lock"
  echo "$holder_pid" >"$APP_SUP/.engine.lock/pid"
  mkdir "$ROOT/lock-res"
  cp "$SWG_SH" "$ROOT/lock-res/"
  echo icon >"$ROOT/lock-res/AppIcon.icns"
  for what in setup-engine assemble-gamemode; do
    refuses "live .engine.lock blocks $what" "lock held at .*/\.engine\.lock" env SWG_LOCK_TIMEOUT=1 /bin/bash "$ROOT/lock-res/swg.sh" "$what"
    check "$what says that it waits" grep -q '^@step Waiting for another Wine engine setup' <<<"$OUT"
  done
  kill "$holder_pid" 2>/dev/null || true
  wait "$holder_pid" 2>/dev/null || true
  check "setup-engine reclaims a stale .engine.lock" /bin/bash "$SWG_SH" setup-engine >/dev/null
  check "stale .engine.lock removed after operation" test ! -d "$APP_SUP/.engine.lock"

  # Managed server removal safety (--keep-game vs --delete-game)
  echo "game-asset" >"$APP_SUP/servers/$id1/game/data.tre"
  mkdir -p "$CACHES/shaders/$id1/d9mt" "$LOGS/servers/$id1"
  check_fail "refuses removing non-empty managed game/ without flag" /bin/bash "$SWG_SH" server-remove "$id1"
  out="$(/bin/bash "$SWG_SH" server-remove "$id1" --keep-game)"
  local preserved
  preserved="$(printf '%s\n' "$out" | sed -n 's/^preserved_game=//p' | head -1)"
  check "--keep-game preserves game files" test -f "$preserved/data.tre"
  check "--keep-game removes server dir" test ! -d "$APP_SUP/servers/$id1"
  check "--keep-game removes shader cache" test ! -d "$CACHES/shaders/$id1"
  check "--keep-game removes server logs" test ! -d "$LOGS/servers/$id1"
  check "removing active server updates app.json activeServerId" lacks "\"activeServerId\": \"$id1\"" "$APP_SUP/app.json"

  # Clean up remaining test servers with --delete-game
  for sid in "$id2" "$id3" "$id_punct" "$id_long"; do
    check "removes server $sid with --delete-game" /bin/bash "$SWG_SH" server-remove "$sid" --delete-game >/dev/null
  done
}

# --- Group 3: link-existing-folder
fx_link_existing_folder() {
  plant_stub_engine
  plant_stub_d3dx9

  local swgl="$ROOT/external/SWGLonMac"
  local ext_game="$swgl/Game"
  mkdir -p "$ext_game" "$swgl/Prefix"
  printf 'MZlauncher' >"$ext_game/SWGLegendsLauncher.exe"
  printf 'MZclient' >"$ext_game/SwgClient_r.exe"
  printf 'tre-data' >"$ext_game/bottom.tre"
  printf 'D3D9=d9mt\n' >"$swgl/settings.conf"
  printf 'sentinel' >"$swgl/Prefix/keep-me"

  local out id insp link_target
  out="$(/bin/bash "$SWG_SH" link-folder --path "$ext_game" --driver d9mt)"
  id="$(printf '%s\n' "$out" | sed -n 's/^id=//p' | head -1)"
  check "SWGLonMac/Game auto-fills slug swg-legends" test "$id" = "swg-legends"
  check "linked server does NOT create servers/<id>/game/" test ! -d "$APP_SUP/servers/$id/game"
  insp="$(/bin/bash "$SWG_SH" server-inspect "$id")"
  check "linked server records displayName=SWG Legends" grep -qx 'displayName=SWG Legends' <<<"$insp"
  check "linked server records source=linked" grep -qx 'source=linked' <<<"$insp"
  check "linked server auto-detects launcher" grep -qx 'launcher_executable=SWGLegendsLauncher.exe' <<<"$insp"
  check "linked server auto-detects direct client" grep -qx 'direct_client_executable=SwgClient_r.exe' <<<"$insp"
  check "linked server resolves gamePath to external folder" grep -qxF "resolved_game_path=$ext_game" <<<"$insp"

  link_target="$(readlink "$APP_SUP/servers/$id/prefix/dosdevices/s:")"
  check "prefix/dosdevices/s: symlinks to external gamePath" test "$link_target" = "$ext_game"
  check "SWGLonMac sibling Prefix untouched" test -f "$swgl/Prefix/keep-me"
  check "SWGLonMac sibling settings.conf untouched" grep -qx 'D3D9=d9mt' "$swgl/settings.conf"

  # Removing linked server must NEVER delete external folder
  mkdir -p "$CACHES/shaders/$id/d9mt" "$LOGS/servers/$id"
  /bin/bash "$SWG_SH" server-remove "$id" >/dev/null
  check "server-remove deletes linked server dir" test ! -d "$APP_SUP/servers/$id"
  check "server-remove deletes linked server shaders" test ! -d "$CACHES/shaders/$id"
  check "server-remove deletes linked server logs" test ! -d "$LOGS/servers/$id"
  check "external game folder preserved intact after remove" test -f "$ext_game/bottom.tre"
  check "external launcher preserved intact after remove" test -f "$ext_game/SWGLegendsLauncher.exe"

  # Missing linked folder at launch must fail and NEVER create an empty dir
  local missing_dir="$ROOT/external/vanished-volume"
  mkdir -p "$missing_dir"
  printf 'MZ' >"$missing_dir/Launcher.exe"
  refuses "link-folder refuses an invalid --launcher" "Invalid --launcher path: ../evil.exe" \
    /bin/bash "$SWG_SH" link-folder --path "$missing_dir" --name "BadLink" --launcher "../evil.exe"
  check "refused link-folder creates no server" test ! -e "$APP_SUP/servers/badlink"
  id="$(/bin/bash "$SWG_SH" link-folder --path "$missing_dir" --name "Vanished" --launcher "Launcher.exe" | sed -n 's/^id=//p' | head -1)"
  mkdir -p "$APP_SUP/servers/$id/prefix/drive_c/Program Files/Stuff"
  printf 'keep-linked-dc' >"$APP_SUP/servers/$id/prefix/drive_c/Program Files/Stuff/game.dat"
  # Linked server --preserve-drive-c must refuse without deleting prefix
  refuses "linked reset-prefix --preserve-drive-c refuses" "Cannot use --preserve-drive-c on linked server" \
    /bin/bash "$SWG_SH" reset-prefix "$id" --confirm --preserve-drive-c
  check "linked reset-prefix --preserve-drive-c keeps drive_c file intact" test -f "$APP_SUP/servers/$id/prefix/drive_c/Program Files/Stuff/game.dat"
  check "linked reset-prefix warning names the single drive_c item" grep -q '^@warn .*Program Files/Stuff' <<<"$OUT"
  rm -rf "$missing_dir"
  check_fail "launch fails when linked gamePath is missing" /bin/bash "$SWG_SH" launch "$id"
  check "launch never creates empty directory at missing linked gamePath" test ! -e "$missing_dir"
  check_fail "reset-prefix refuses before deleting prefix when linked gamePath is missing" /bin/bash "$SWG_SH" reset-prefix "$id" --confirm
  check "existing prefix preserved when linked gamePath is missing on reset" test -d "$APP_SUP/servers/$id/prefix"
  /bin/bash "$SWG_SH" server-remove "$id" >/dev/null
}

# --- Group 4: drivers-and-settings
fx_drivers_and_settings() {
  local id_a id_b out insp env_a env_b conf_a
  plant_stub_engine

  # macOS 26.3 gating for Mullion (ADR 0002 / ADR 0004)
  out="$(SWG_ON_MAC_MACOS_VERSION=26.3 /bin/bash "$SWG_SH" status)"
  check "macOS 26.3 reports mullion_supported=no" grep -qx 'mullion_supported=no' <<<"$out"
  check_fail "macOS 26.3 refuses server-create --driver mullion" env SWG_ON_MAC_MACOS_VERSION=26.3 /bin/bash "$SWG_SH" server-create --name "DX12 Blocked" --source installer --driver mullion

  id_a="$(/bin/bash "$SWG_SH" server-create --name "Server Alpha" --source installer --driver d9mt --launcher "LauncherA.exe" | sed -n 's/^id=//p' | head -1)"
  id_b="$(/bin/bash "$SWG_SH" server-create --name "Server Beta" --source installer --driver mullion --launcher "LauncherB.exe" | sed -n 's/^id=//p' | head -1)"

  check_fail "macOS 26.3 refuses switching server to mullion" env SWG_ON_MAC_MACOS_VERSION=26.3 /bin/bash "$SWG_SH" server-set "$id_a" driver mullion
  refuses "macOS 26.3 refuses launching mullion server" "requires macOS 26.4 or later" env SWG_ON_MAC_MACOS_VERSION=26.3 /bin/bash "$SWG_SH" launch "$id_b"

  # Per-driver setting retention across driver switches (ADR 0004)
  /bin/bash "$SWG_SH" server-set "$id_a" graphics.d9mt.videoMemoryProfile high >/dev/null
  /bin/bash "$SWG_SH" server-set "$id_a" graphics.mullion.forceSdrOutput false >/dev/null
  /bin/bash "$SWG_SH" server-set "$id_a" graphics.vsync false >/dev/null
  /bin/bash "$SWG_SH" server-set "$id_a" graphics.frameRateLimit 60 >/dev/null
  /bin/bash "$SWG_SH" server-set "$id_a" mouse.mouseLookSpeed 1.75 >/dev/null
  /bin/bash "$SWG_SH" server-set "$id_a" game.metalHud true >/dev/null
  /bin/bash "$SWG_SH" server-set "$id_a" game.metalHudPosition bottomright >/dev/null

  # Switch to mullion and back to d9mt: both driver settings must survive
  /bin/bash "$SWG_SH" server-set "$id_a" driver mullion >/dev/null
  insp="$(/bin/bash "$SWG_SH" server-inspect "$id_a")"
  check "switching to mullion preserves d9mt videoMemoryProfile=high" grep -qx 'd9mt_videoMemoryProfile=high' <<<"$insp"
  check "switching to mullion preserves mullion forceSdrOutput=false" grep -qx 'mullion_forceSdrOutput=false' <<<"$insp"

  env_a="$APP_SUP/servers/$id_a/runtime/env"
  check "mullion env sets MULLION_SHADER_CACHE_PATH for server A" grep -qxF "MULLION_SHADER_CACHE_PATH=\"$CACHES/shaders/$id_a/mullion\"" "$env_a"
  check "mullion env disables d3d9 native override" grep -qxF 'WINEDLLOVERRIDES="winemenubuilder.exe=d;d3d9=b"' "$env_a"
  check "mullion env routes DXGI to dxmt" grep -q 'dxgi=dxmt' "$env_a"
  check "mullion env sets MULLION_CONFIG with forceSdr and frameRateLimit" grep -qxF 'MULLION_CONFIG="dxgi.forceSdr=False;d3d12.preferredMaxFrameRate=60"' "$env_a"
  check "mullion env omits D9MT_AIR_CACHE" lacks '^D9MT_AIR_CACHE=' "$env_a"

  /bin/bash "$SWG_SH" server-set "$id_a" driver d9mt >/dev/null
  conf_a="$APP_SUP/servers/$id_a/runtime/d9mt.conf"
  check "d9mt env sets isolated D9MT_AIR_CACHE" grep -qxF "D9MT_AIR_CACHE=\"$CACHES/shaders/$id_a/d9mt/air-cache.sqlite3\"" "$env_a"
  check "d9mt env sets isolated D9MT_PSO_ARCHIVE_DIR" grep -qxF "D9MT_PSO_ARCHIVE_DIR=\"$CACHES/shaders/$id_a/d9mt/pso\"" "$env_a"
  check "d9mt env sets isolated D9MT_STATE_CACHE" grep -qxF "D9MT_STATE_CACHE=\"$CACHES/shaders/$id_a/d9mt/state\"" "$env_a"
  check "d9mt env sets WINEDLLOVERRIDES with d3d9=n,b and d3dx9_31=n,b" grep -qxF 'WINEDLLOVERRIDES="winemenubuilder.exe=d;d3d9=n,b;d3dx9_31=n,b"' "$env_a"
  check "d9mt env routes DXGI to wined3d" grep -q 'dxgi=wined3d' "$env_a"
  check "d9mt env exports MTL_HUD_ENABLED=1" grep -qx 'MTL_HUD_ENABLED=1' "$env_a"
  check "d9mt env exports the HUD position" grep -qx 'MTL_HUD_ALIGNMENT="bottomright"' "$env_a"
  check "d9mt.conf reflects vsync=false" grep -q '^# d3d9\.presentInterval = 1' "$conf_a"
  check "d9mt.conf reflects memoryProfile=high" grep -qx 'd9mt.memoryProfile = high' "$conf_a"

  # Verify complete prefix and shader isolation between Server A and Server B
  env_b="$APP_SUP/servers/$id_b/runtime/env"
  check "Server B uses isolated WINEPREFIX" grep -qxF "SWG_PREFIX=\"$APP_SUP/servers/$id_b/prefix\"" "$env_b"
  check "Server B uses isolated shader path" grep -qxF "MULLION_SHADER_CACHE_PATH=\"$CACHES/shaders/$id_b/mullion\"" "$env_b"

  # Setting validation negative controls
  check_fail "rejects mouseLookSpeed below 0.1" /bin/bash "$SWG_SH" server-set "$id_a" mouse.mouseLookSpeed 0.05
  check_fail "rejects mouseLookSpeed above 10.0" /bin/bash "$SWG_SH" server-set "$id_a" mouse.mouseLookSpeed 10.5
  check_fail "rejects invalid metalHudPosition" /bin/bash "$SWG_SH" server-set "$id_a" game.metalHudPosition nowhere
  check_fail "rejects invalid videoMemoryProfile" /bin/bash "$SWG_SH" server-set "$id_a" graphics.d9mt.videoMemoryProfile mega
  check_fail "rejects negative frameRateLimit" /bin/bash "$SWG_SH" server-set "$id_a" graphics.frameRateLimit -10

  /bin/bash "$SWG_SH" server-remove "$id_a" --delete-game >/dev/null
  /bin/bash "$SWG_SH" server-remove "$id_b" --delete-game >/dev/null
}

# --- Group 5: game-mode-and-app-identity (the scripts as in the app bundle, with an icon beside them)
# fx_gm_swg <swg.sh args>: the staged swg.sh with a stand-in lsregister that records its arguments,
# started with leftover SWG_APP_* variables
fx_gm_swg() {
  SWG_ON_MAC_LSREGISTER="$ROOT/lsregister" \
    SWG_APP_NAME=stale SWG_APP_ICON=stale SWG_APP_BUNDLE=stale SWG_APP_BUNDLE_ID=stale \
    /bin/bash "$ROOT/res/swg.sh" "$@"
}
fx_gm_ready() { grep -qx "gamemode_ready=$1" <<<"$(fx_gm_swg status)"; }
fx_gm_registrations() { grep -c '^-f' "$ROOT/lsregister.log" 2>/dev/null || true; }
# fx_gm_edit_plist <sed script>
fx_gm_edit_plist() {
  sed "$1" "$FX_GM/Contents/Info.plist" >"$ROOT/plist"
  ! cmp -s "$ROOT/plist" "$FX_GM/Contents/Info.plist" || { echo "fixture edit '$1' changed nothing" >&2; return 1; }
  cp "$ROOT/plist" "$FX_GM/Contents/Info.plist"
}
fx_gm_break() {
  case "$1" in
    "missing app.icns") rm "$FX_GM/Contents/Resources/app.icns" ;;
    "another app.icns") echo "another icon" >"$FX_GM/Contents/Resources/app.icns" ;;
    "missing CFBundleIconFile") fx_gm_edit_plist '/CFBundleIconFile/d' ;;
    "missing GCSupportsGameMode") fx_gm_edit_plist '/GCSupportsGameMode/d' ;;
    "old CFBundleIdentifier") fx_gm_edit_plist 's/cz\.jandrly\.swgonmac\.swg/cz.jandrly.swgonmac.game/' ;;
    "leftover SWGGame.app") fx_gm_plant_old ;;
    "another loader") echo "another loader" >"$FX_GM/Contents/MacOS/SWGGame" ;;
    "loader not executable") chmod 644 "$FX_GM/Contents/MacOS/SWGGame" ;;
    "missing ntdll.so link") rm "$FX_GM/Contents/MacOS/ntdll.so" ;;
    "a file for the ntdll.so link") rm "$FX_GM/Contents/MacOS/ntdll.so"; echo ntdll >"$FX_GM/Contents/MacOS/ntdll.so" ;;
    # Leads to a readable file, but not by the expected path
    "wrong ntdll.so link") ln -sfn "$FX_GM_NTDLL" "$FX_GM/Contents/MacOS/ntdll.so" ;;
    "dangling ntdll.so link") ln -sfn "../../../../../engines/gone/ntdll.so" "$FX_GM/Contents/MacOS/ntdll.so" ;;
  esac
}
# The bundle as versions before this one made it: another name and identifier, no icon
fx_gm_plant_old() {
  mkdir -p "$FX_GM_OLD/Contents/MacOS"
  echo '<key>CFBundleIdentifier</key><string>cz.jandrly.swgonmac.game</string>' >"$FX_GM_OLD/Contents/Info.plist"
  echo loader >"$FX_GM_OLD/Contents/MacOS/SWGGame"
}
fx_gm_engine_ready() { grep -qx "engine_ready=$1" <<<"$(fx_gm_swg status)"; }
# Pack the stub engine as the download this group's swg.sh expects, already in the cache
fx_gm_pack_engine() {
  local pkg="$ROOT/engine-pkg" ux
  ux="$pkg/wine/lib/wine/x86_64-unix"
  mkdir -p "$pkg" "$CACHES/downloads"
  cp -R "$APP_SUP/engines/$1" "$pkg/wine"
  rm "$pkg/wine/.engine-stamp"
  FX_GM_ARCHIVE="$CACHES/downloads/$(sed -n 's/^ENGINE_URL="\(.*\)"$/\1/p' "$SWG_SH" | sed 's|.*/||')"
  tar -cJf "$FX_GM_ARCHIVE" -C "$pkg" wine
  sed -e "s/^ENGINE_SIZE=.*/ENGINE_SIZE=$(wc -c <"$FX_GM_ARCHIVE" | tr -d ' ')/" \
    -e "s/^ENGINE_SHA256=.*/ENGINE_SHA256=\"$(sha256_file "$FX_GM_ARCHIVE")\"/" \
    -e "s/^ENGINE_LOADER_SHA256=.*/ENGINE_LOADER_SHA256=\"$(sha256_file "$ux/wine")\"/" \
    -e "s/^ENGINE_NTDLL_SHA256=.*/ENGINE_NTDLL_SHA256=\"$(sha256_file "$ux/ntdll.so")\"/" "$SWG_SH" >"$ROOT/res/swg.sh"
}
fx_gm_break_engine() {
  local loader="${FX_GM_NTDLL%/*}/wine"
  case "$1" in
    "missing ntdll.so") rm -f "$FX_GM_NTDLL" ;;
    "a folder for ntdll.so") rm -f "$FX_GM_NTDLL"; mkdir "$FX_GM_NTDLL" ;;
    "missing loader") rm -f "$loader" ;;
    "loader not executable") chmod 644 "$loader" ;;
  esac
}
# fx_gm_identity <program>: the SWG_APP_* the last Wine start of that program got
fx_gm_identity() { sed -n "s/^IDENTITY $1|//p" "$ROOT/stub-wine-trace.log" | tail -n 1; }

# fx_gm_wrapper <server id> [dir]: wine-wrapper.sh starts Client.exe as on macOS, with the server's
# Game Mode bundle, and with the commands in dir before all others
fx_gm_wrapper() {
  plant_mac_bin
  rm -f "$LOGS/servers/$1/gamemode.log" "$LOGS/servers/$1/effective-env.txt"
  : >"$ROOT/stub-wine-trace.log"
  PATH="${2:+$2:}$MAC_PATH" /bin/bash "$ROOT/res/wine-wrapper.sh" --env "$APP_SUP/servers/$1/runtime/env" --mode game -- 'S:\Client.exe'
}
# Wine starts programs from the bundle only while WINEDLLPATH is set
fx_gm_routed() { grep -q '^WINEDLLPATH=' "$LOGS/servers/$1/effective-env.txt" && grep -q '^game mode: ' "$LOGS/servers/$1/gamemode.log"; }
# fx_gm_fell_back <server id> <reason in gamemode.log>
fx_gm_fell_back() {
  ! grep -q '^WINEDLLPATH=' "$LOGS/servers/$1/effective-env.txt" &&
    grep -q "^game mode skipped: .*$2" "$LOGS/servers/$1/gamemode.log" &&
    grep -q '^IDENTITY Client.exe|' "$ROOT/stub-wine-trace.log"
}

fx_game_mode_and_app_identity() {
  plant_stub_engine
  plant_stub_d3dx9
  local eid="cx-26.3.0-8-x86_64" res="$ROOT/res" trace="$ROOT/stub-wine-trace.log" links="$SWG_ON_MAC_ROOT/usertmp"
  local name="Star Wars Galaxies" bid="cz.jandrly.swgonmac.swg" out n id what driver gm want
  FX_GM="$APP_SUP/gamemode/$eid/Star Wars Galaxies.app"
  FX_GM_OLD="$APP_SUP/gamemode/$eid/SWGGame.app"
  FX_GM_NTDLL="$APP_SUP/engines/$eid/lib/wine/x86_64-unix/ntdll.so"
  mkdir -p "$res"
  cp "$SWG_SH" "$REPO/src/wine-wrapper.sh" "$res/"
  printf '#!/bin/bash\necho "$*" >>%q\n' "$ROOT/lsregister.log" >"$ROOT/lsregister"
  chmod 755 "$ROOT/lsregister"

  # The icon margin check CI runs on the app's icon: macOS's own margin passes, a full canvas fails
  python3 -I - "$ROOT/margin.icns" "$ROOT/full.icns" <<'PY'
import struct, sys, zlib
def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
for path, margin in zip(sys.argv[1:], (12, 0)):
    n = 128
    inside = range(margin, n - margin)
    rows = b"".join(b"\0" + b"".join(b"\1\2\3" + (b"\xff" if x in inside and y in inside else b"\0") for x in range(n)) for y in range(n))
    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", n, n, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
    with open(path, "wb") as f:
        f.write(b"icns" + struct.pack(">I", len(png) + 16) + b"ic07" + struct.pack(">I", len(png) + 8) + png)
PY
  check "check-icon-padding: an icon with macOS's margin passes" python3 -I "$REPO/scripts/check-icon-padding.py" "$ROOT/margin.icns"
  check_fail "check-icon-padding: a full-bleed icon fails" python3 -I "$REPO/scripts/check-icon-padding.py" "$ROOT/full.icns"

  # Without an icon to give it there must be no bundle: macOS would remember its identifier without one
  check_fail "assemble-gamemode without an icon fails" fx_gm_swg assemble-gamemode
  id="$(fx_gm_swg server-create --name "Identity" --source installer --driver d9mt --launcher "Launcher.exe" | sed -n 's/^id=//p' | head -1)"
  fx_gm_swg launch "$id" >/dev/null
  check "no icon: no bundle, nothing registered" test ! -e "$FX_GM" -a ! -e "$ROOT/lsregister.log"
  check "no icon: the game gets its name only" test "$(fx_gm_identity Launcher.exe)" = "$name|none|none|none"
  echo "the app's icon" >"$res/AppIcon.icns"
  fx_gm_swg launch "$id" >/dev/null
  rm "$FX_GM/Contents/Resources/app.icns"
  /bin/bash "$res/wine-wrapper.sh" --env "$APP_SUP/servers/$id/runtime/env" --mode game -- 'S:\Client.exe'
  check "a bundle without an icon: the app's own" test "$(fx_gm_identity Client.exe)" = "$name|$res/AppIcon.icns|$FX_GM|$bid"
  rm -rf "$FX_GM" "$ROOT/lsregister.log"

  # Upgrade from the old bundle, with a link wine-wrapper.sh made to its loader
  fx_gm_plant_old
  mkdir -p "$links/winetemp-1-2-3-4" "$links/winetemp-5-6-7-8"
  ln -s "$FX_GM_OLD/Contents/MacOS/SWGGame" "$links/winetemp-1-2-3-4/wine"
  ln -s "/elsewhere/wine" "$links/winetemp-5-6-7-8/wine"
  check "old bundle: gamemode_ready=no" fx_gm_ready no
  out="$(SWG_ON_MAC_DRY_RUN=1 fx_gm_swg setup-engine)"
  check "dry run names the new bundle" grep -qF "[dry-run] assemble $FX_GM from " <<<"$out"
  check "dry run names the old bundle" grep -qF "[dry-run] remove $FX_GM_OLD" <<<"$out"
  check "dry run changes and registers nothing" test -e "$FX_GM_OLD" -a ! -e "$FX_GM" -a ! -e "$ROOT/lsregister.log"
  fx_gm_swg setup-engine >/dev/null
  check "setup-engine makes Star Wars Galaxies.app and removes SWGGame.app" test -d "$FX_GM" -a ! -e "$FX_GM_OLD"
  check "it registers the new bundle, then unregisters the old one" \
    test "$(cat "$ROOT/lsregister.log")" = "-f $FX_GM
-u $FX_GM_OLD"
  check "links to the old loader lead to the new one" test "$(readlink "$links/winetemp-1-2-3-4/wine")" = "$FX_GM/Contents/MacOS/SWGGame"
  check "other links stay" test "$(readlink "$links/winetemp-5-6-7-8/wine")" = "/elsewhere/wine"
  check "nothing else is left beside the bundle" test "$(ls -A "$APP_SUP/gamemode/$eid")" = "Star Wars Galaxies.app"

  # Contents
  check "bundle has the app's icon" cmp -s "$res/AppIcon.icns" "$FX_GM/Contents/Resources/app.icns"
  for want in \
    '<key>CFBundleIconFile</key><string>app.icns</string>' \
    "<key>CFBundleIdentifier</key><string>$bid</string>" \
    "<key>CFBundleName</key><string>$name</string>" \
    "<key>CFBundleDisplayName</key><string>$name</string>" \
    '<key>LSSupportsGameMode</key><true/>' \
    '<key>GCSupportsGameMode</key><true/>'; do
    check "Info.plist has $want" grep -qF "$want" "$FX_GM/Contents/Info.plist"
  done
  if command -v plutil >/dev/null 2>&1; then
    check "Game Mode Info.plist passes plutil -lint" plutil -lint -s "$FX_GM/Contents/Info.plist"
  fi
  check "Game Mode loader matches engine loader" cmp -s "$APP_SUP/engines/$eid/lib/wine/x86_64-unix/wine" "$FX_GM/Contents/MacOS/SWGGame"
  check "Game Mode ntdll.so symlink present" test -L "$FX_GM/Contents/MacOS/ntdll.so"
  check "Game Mode ntdll.so symlink resolves to existing engine file" test -e "$FX_GM/Contents/MacOS/ntdll.so"

  # Staleness: each fault is seen and repaired; a good bundle is left alone
  check "good bundle: gamemode_ready=yes" fx_gm_ready yes
  n="$(fx_gm_registrations)"
  fx_gm_swg setup-engine >/dev/null
  fx_gm_swg assemble-gamemode >/dev/null
  check "a good bundle isn't made again" test "$(fx_gm_registrations)" = "$n"
  for what in "missing app.icns" "another app.icns" "missing CFBundleIconFile" "missing GCSupportsGameMode" \
    "old CFBundleIdentifier" "leftover SWGGame.app" "another loader" "missing ntdll.so link" \
    "a file for the ntdll.so link" "wrong ntdll.so link" "dangling ntdll.so link"; do
    fx_gm_break "$what"
    check "$what: gamemode_ready=no" fx_gm_ready no
    fx_gm_swg setup-engine >/dev/null
    check "$what: repaired" fx_gm_ready yes
  done
  check "each repair registers the bundle once" test "$(fx_gm_registrations)" = "$((n + 11))"

  # An engine without ntdll.so: the bundle stays as it is, and no other takes its place
  n="$(fx_gm_registrations)"
  fx_gm_pack_engine "$eid"
  fx_gm_break_engine "missing ntdll.so"
  touch "$FX_GM/kept"
  check "engine without ntdll.so: gamemode_ready=no" fx_gm_ready no
  refuses "engine without ntdll.so: assemble-gamemode fails" "Could not assemble" fx_gm_swg assemble-gamemode
  check "engine without ntdll.so: assemble-gamemode names the file" grep -q 'No new Game Mode bundle: .*/ntdll\.so' <<<"$OUT"
  check "engine without ntdll.so: the bundle isn't replaced or registered" test -e "$FX_GM/kept" -a "$(fx_gm_registrations)" = "$n"
  check "engine without ntdll.so: nothing is left beside the bundle" test "$(ls -A "$APP_SUP/gamemode/$eid")" = "Star Wars Galaxies.app"
  rm "$FX_GM/kept"
  fx_gm_swg setup-engine >/dev/null

  # An incomplete engine isn't ready, and setup-engine unpacks it again
  check "complete engine: engine_ready=yes" fx_gm_engine_ready yes
  for what in "missing ntdll.so" "a folder for ntdll.so" "missing loader" "loader not executable"; do
    fx_gm_break_engine "$what"
    check "engine, $what: engine_ready=no" fx_gm_engine_ready no
    fx_gm_swg setup-engine >/dev/null
    check "engine, $what: repaired" fx_gm_engine_ready yes
    check "engine, $what: Game Mode is ready too" fx_gm_ready yes
  done

  # A download that is complete but corrupt is fetched again, not resumed
  mkdir "$ROOT/curl-bin"
  mv "$FX_GM_ARCHIVE" "$ROOT/engine.tar.xz"
  cat >"$ROOT/curl-bin/curl" <<EOF
#!/bin/bash
while [ \$# -gt 0 ]; do [ "\$1" != -o ] || out=\$2; shift; done
[ ! -s "\$out" ] || exit 33
cp "$ROOT/engine.tar.xz" "\$out"
[ -e "$ROOT/curl-bin/ran" ] || printf X | dd of="\$out" bs=1 seek=100 conv=notrunc 2>/dev/null
: >"$ROOT/curl-bin/ran"
EOF
  chmod 755 "$ROOT/curl-bin/curl"
  fx_gm_break_engine "missing loader"
  PATH="$ROOT/curl-bin:$PATH" fx_gm_swg setup-engine >/dev/null
  check "corrupt engine download: fetched again" fx_gm_engine_ready yes

  # A freshly unpacked engine gets the app's ntdll.so in place of its own
  mkdir -p "$res/wine"
  echo patched-ntdll >"$res/wine/ntdll.so"
  rm -rf "$APP_SUP/engines/$eid"
  fx_gm_swg setup-engine >/dev/null
  check "fresh engine: it has the app's ntdll.so" cmp -s "$res/wine/ntdll.so" "$FX_GM_NTDLL"
  check "fresh engine: the stamp records it" \
    grep -qx "$(sha256_file "$res/wine/ntdll.so")  wine/ntdll.so" "$APP_SUP/engines/$eid/.overlay-stamp"
  rm -r "$res/wine"
  rm "$FX_GM_ARCHIVE"

  # The wrapper takes the bundle only with an ntdll.so for its loader, also after a start that did
  fx_gm_wrapper "$id"
  check "wrapper: a good bundle runs the game" fx_gm_routed "$id"
  for what in "missing ntdll.so link" "a file for the ntdll.so link" "dangling ntdll.so link"; do
    fx_gm_break "$what"
    fx_gm_wrapper "$id"
    check "wrapper, $what: the engine's loader runs the game" fx_gm_fell_back "$id" 'ntdll\.so'
    fx_gm_swg setup-engine >/dev/null
  done
  fx_gm_break "loader not executable"
  fx_gm_wrapper "$id"
  check "wrapper, loader not executable: the engine's loader runs the game" fx_gm_fell_back "$id" "not executable"
  fx_gm_swg setup-engine >/dev/null
  mkdir -p "$ROOT/gnu-stat" "$ROOT/no-mkdir" "$ROOT/no-ln"
  printf '#!/bin/bash\necho "  File: some text"\n' >"$ROOT/gnu-stat/stat"
  for what in mkdir ln; do
    printf '#!/bin/bash\ncase "$*" in *winetemp-*) exit 1 ;; esac\nexec /bin/%s "$@"\n' "$what" >"$ROOT/no-$what/$what"
  done
  chmod 755 "$ROOT/gnu-stat/stat" "$ROOT/no-mkdir/mkdir" "$ROOT/no-ln/ln"
  fx_gm_wrapper "$id" "$ROOT/gnu-stat"
  check "wrapper, GNU stat first in PATH: the engine's loader runs the game" fx_gm_fell_back "$id" "stat can't read"
  for what in mkdir ln; do
    fx_gm_wrapper "$id" "$ROOT/no-$what"
    check "wrapper, $what fails: the engine's loader runs the game" fx_gm_fell_back "$id" "can't link"
  done

  # Without the stand-in a sandbox runs no lsregister at all
  : >"$LOGS/app.log"
  fx_gm_break "leftover SWGGame.app"
  /bin/bash "$res/swg.sh" assemble-gamemode >/dev/null
  check "sandbox: assembled" test -d "$FX_GM" -a ! -e "$FX_GM_OLD"
  check "sandbox: app.log has the commands it ran" grep -q '^+ rm ' "$LOGS/app.log"
  check "sandbox: lsregister isn't one of them" lacks lsregister "$LOGS/app.log"

  # The wrapper: the game's identity with Game Mode on and off, with both drivers, for the game only
  want="$name|$FX_GM/Contents/Resources/app.icns|$FX_GM|$bid"
  for driver in d9mt mullion; do
    fx_gm_swg server-set "$id" driver "$driver" >/dev/null
    for gm in true false; do
      fx_gm_swg server-set "$id" game.gameMode "$gm" >/dev/null
      : >"$trace"
      fx_gm_swg launch "$id" >/dev/null
      check "$driver, gameMode=$gm: the game gets the bundle's name and icon" test "$(fx_gm_identity Launcher.exe)" = "$want"
      check "$driver, gameMode=$gm: the Wine session doesn't" test "$(fx_gm_identity wineserver)" = "none|none|none|none"
      check "$driver, gameMode=$gm: wine.log says so" grep -q " game-mode=$([ "$gm" = true ] && echo on || echo off) " "$LOGS/servers/$id/wine.log"
    done
  done
  printf 'MZ' >"$ROOT/Setup.exe"
  : >"$trace"
  fx_gm_swg reset-prefix "$id" --confirm >/dev/null
  fx_gm_swg run-installer --id "$id" --installer "$ROOT/Setup.exe" >/dev/null
  check "wineboot gets none" test "$(fx_gm_identity wineboot)" = "none|none|none|none"
  check "an installer gets none" test "$(fx_gm_identity Setup.exe)" = "none|none|none|none"

  fx_gm_swg server-remove "$id" --delete-game >/dev/null
}

# --- Group 6: engine-overlays (the scripts as in an app bundle, with stand-ins for its Wine and driver files)
fx_ov_swg() { /bin/bash "$ROOT/ov-res/swg.sh" "$@"; }
# fx_ov_inode <file>...: a file replaced by rename has another one
fx_ov_inode() { ls -i "$@" | awk '{ print $1 }'; }
fx_ov_same() { cmp -s "$ROOT/ov-res/$1" "$2"; }

# fx_ov_msync [VAR=value...]: launch with those variables, then the WINEMSYNC Wine got
fx_ov_msync() {
  env "$@" /bin/bash "$ROOT/ov-res/swg.sh" launch "$FX_OV_ID" >/dev/null || return 1
  sed -n 's/^WINEMSYNC=//p' "$LOGS/servers/$FX_OV_ID/effective-env.txt"
}

fx_engine_overlays() {
  # An engine of its own, unpacked by a version that wrote no .overlay-stamp
  local eid="overlay-test" res="$ROOT/ov-res" ed="$APP_SUP/engines/overlay-test" id prefix out f before
  local all="d9mt/winemetal.so d9mt/winemetal64.dll d9mt/winemetal32.dll d9mt/d3d9.dll d9mt/d3d9-x64.dll
    wine/ntdll.so wine/winemac.so wine/x86_64-windows/winemac.drv wine/i386-windows/winemac.drv
    mullion/x86_64-unix/winemetal.so mullion/x86_64-windows/d3d12.dll"
  local -x SWG_ON_MAC_ENGINE_ID="$eid"
  plant_stub_engine "$eid"
  plant_stub_d3dx9
  local ux="$ed/lib/wine/x86_64-unix" p64="$ed/lib/wine/x86_64-windows" p32="$ed/lib/wine/i386-windows"
  local dxmt="$ed/lib/wine/dxgi/dxmt" stamp="$ed/.overlay-stamp"
  mkdir -p "$p64" "$p32" "$res"
  cp "$SWG_SH" "$REPO/src/wine-wrapper.sh" "$res/"
  for f in $all; do
    mkdir -p "$res/${f%/*}"
    echo "$f v1" >"$res/$f"
  done
  echo stock >"$ux/winemac.so"
  echo keep >"$ed/sentinel"
  cp "$ed/.engine-stamp" "$ROOT/ov-engine-stamp"

  out="$(SWG_ON_MAC_DRY_RUN=1 fx_ov_swg setup-engine)"
  check "dry run names the files" grep -qF "[dry-run] copy $res/wine/winemac.so" <<<"$out"
  check "dry run changes nothing" test "$(cat "$ux/winemac.so")" = stock -a ! -e "$stamp"

  fx_ov_swg setup-engine >/dev/null
  check "no stamp: ntdll.so applied" fx_ov_same wine/ntdll.so "$ux/ntdll.so"
  check "no stamp: winemac.so applied" fx_ov_same wine/winemac.so "$ux/winemac.so"
  check "no stamp: 64-bit winemac.drv applied" fx_ov_same wine/x86_64-windows/winemac.drv "$p64/winemac.drv"
  check "no stamp: 32-bit winemac.drv applied" fx_ov_same wine/i386-windows/winemac.drv "$p32/winemac.drv"
  check "no stamp: d9mt's winemetal.so applied" fx_ov_same d9mt/winemetal.so "$ux/winemetal.so"
  check "no stamp: d9mt's 64-bit winemetal.dll applied" fx_ov_same d9mt/winemetal64.dll "$p64/winemetal.dll"
  check "no stamp: d9mt's 32-bit winemetal.dll applied" fx_ov_same d9mt/winemetal32.dll "$p32/winemetal.dll"
  check "no stamp: Mullion applied in dxgi/dxmt" fx_ov_same mullion/x86_64-unix/winemetal.so "$dxmt/x86_64-unix/winemetal.so"
  check "a .so is executable" test -x "$ux/winemac.so"
  check "stamp lists the 9 files applied to the engine" test "$(wc -l <"$stamp" | tr -d ' ')" = 9
  check "stamp doesn't depend on where the app is" lacks -F "$ROOT" "$stamp"

  # Unchanged: nothing is written, by setup-engine, launch or status, nor after moving the app
  id="$(fx_ov_swg server-create --name "Overlays" --source installer --driver d9mt --launcher "Launcher.exe" | sed -n 's/^id=//p' | head -1)"
  FX_OV_ID="$id"
  prefix="$APP_SUP/servers/$id/prefix"
  fx_ov_swg launch "$id" >/dev/null
  mkdir -p "$prefix/drive_c/windows/syswow64"
  fx_ov_swg launch "$id" >/dev/null
  check "launch installs the 64-bit d3d9.dll" fx_ov_same d9mt/d3d9-x64.dll "$prefix/drive_c/windows/system32/d3d9.dll"
  check "launch installs the 32-bit d3d9.dll" fx_ov_same d9mt/d3d9.dll "$prefix/drive_c/windows/syswow64/d3d9.dll"
  set -- "$stamp" "$ux/winemac.so" "$ux/ntdll.so" "$ux/winemetal.so" "$p64/winemetal.dll" "$p32/winemetal.dll" \
    "$dxmt/x86_64-windows/d3d12.dll" "$prefix/drive_c/windows/system32/d3d9.dll" "$prefix/drive_c/windows/syswow64/d3d9.dll"
  before="$(fx_ov_inode "$@")"
  cp -R "$res" "$ROOT/ov-res-moved"
  out="$(fx_ov_swg setup-engine && fx_ov_swg launch "$id" && fx_ov_swg status && /bin/bash "$ROOT/ov-res-moved/swg.sh" setup-engine)"
  check "unchanged overlays: no file is written again" test "$(fx_ov_inode "$@")" = "$before"
  check "unchanged overlays: no step for them" lacks "^@step Applying" <<<"$out"

  # The engine's own ntdll.so under a stamp that still matches: launch repairs it before the game starts
  cp "$stamp" "$ROOT/ov-stamp"
  echo stub-ntdll >"$ux/ntdll.so"
  before="$(fx_ov_inode "$ux/winemac.so")"
  exec 9<"$ux/ntdll.so"
  mv "$ed/bin/wineserver" "$ROOT/ov-wineserver"
  printf '#!/bin/bash\ncp %q %q\n' "$ux/ntdll.so" "$ROOT/ov-ntdll-at-start" >"$ed/bin/wineserver"
  chmod 755 "$ed/bin/wineserver"
  fx_ov_swg launch "$id" >/dev/null
  mv "$ROOT/ov-wineserver" "$ed/bin/wineserver"
  check "stock ntdll.so, matching stamp: launch repairs it" fx_ov_same wine/ntdll.so "$ux/ntdll.so"
  check "stock ntdll.so, matching stamp: before Wine starts" fx_ov_same wine/ntdll.so "$ROOT/ov-ntdll-at-start"
  check "stock ntdll.so, matching stamp: by rename, a running game keeps its file" test "$(cat <&9)" = stub-ntdll
  exec 9<&-
  check "stock ntdll.so, matching stamp: no other file is written" \
    test "$(fx_ov_inode "$ux/winemac.so")" = "$before"
  check "stock ntdll.so, matching stamp: the stamp is recorded again" cmp -s "$ROOT/ov-stamp" "$stamp"
  echo stub-ntdll >"$ux/ntdll.so"
  fx_ov_swg setup-engine >/dev/null
  check "stock ntdll.so, matching stamp: setup-engine repairs it" fx_ov_same wine/ntdll.so "$ux/ntdll.so"

  # WINEMSYNC: on by default, and the caller's own value reaches Wine
  check "WINEMSYNC is 1" test "$(fx_ov_msync)" = 1
  check "the caller's WINEMSYNC=0 wins" test "$(fx_ov_msync WINEMSYNC=0)" = 0
  check "the caller's WINEMSYNC=0 isn't kept for the next launch" test "$(fx_ov_msync)" = 1

  # An app update: launch alone applies the changed files, and only those
  for f in wine/winemac.so wine/ntdll.so d9mt/winemetal.so d9mt/d3d9.dll d9mt/d3d9-x64.dll; do echo "$f v2" >"$res/$f"; done
  before="$(fx_ov_inode "$p64/winemetal.dll" "$p32/winemac.drv")"
  out="$(fx_ov_swg launch "$id")"
  check "update: launch says it applies them" grep -q '^@step Applying' <<<"$out"
  check "update: winemac.so" fx_ov_same wine/winemac.so "$ux/winemac.so"
  check "update: ntdll.so" fx_ov_same wine/ntdll.so "$ux/ntdll.so"
  check "update: d9mt's winemetal.so" fx_ov_same d9mt/winemetal.so "$ux/winemetal.so"
  check "update: 64-bit d3d9.dll in the prefix" fx_ov_same d9mt/d3d9-x64.dll "$prefix/drive_c/windows/system32/d3d9.dll"
  check "update: 32-bit d3d9.dll in the prefix" fx_ov_same d9mt/d3d9.dll "$prefix/drive_c/windows/syswow64/d3d9.dll"
  check "update: files that didn't change aren't written" test "$(fx_ov_inode "$p64/winemetal.dll" "$p32/winemac.drv")" = "$before"
  check "update: the engine isn't unpacked again" test -f "$ed/sentinel"
  check "update: the engine's stamp stays" cmp -s "$ROOT/ov-engine-stamp" "$ed/.engine-stamp"
  before="$(fx_ov_inode "$@")"
  fx_ov_swg setup-engine >/dev/null
  check "after the update: nothing is written again" test "$(fx_ov_inode "$@")" = "$before"

  # A failed update leaves no stamp, so the next start does it again
  echo "winemac v3" >"$res/wine/winemac.so"
  mkdir -p "$ROOT/ov-bin"
  printf '#!/bin/bash\ncase "$*" in *winemac.so*) exit 1 ;; esac\nexec /bin/mv "$@"\n' >"$ROOT/ov-bin/mv"
  chmod 755 "$ROOT/ov-bin/mv"
  check_fail "a failed update fails setup-engine" env PATH="$ROOT/ov-bin:$PATH" /bin/bash "$res/swg.sh" setup-engine
  check "a failed update leaves no stamp" test ! -e "$stamp"
  fx_ov_swg setup-engine >/dev/null
  check "the next start finishes it" fx_ov_same wine/winemac.so "$ux/winemac.so"
  check "the next start stamps it" test -f "$stamp"

  fx_ov_swg server-remove "$id" --delete-game >/dev/null
}

# --- Group 7: state-cache (d9mt's pipeline state cache: how many it keeps, and a list to start from)
# fx_sc_env <name> [VAR=value...]: launch with those variables, then the value <name> had for Wine,
# "empty" or "none"
fx_sc_env() {
  local name=$1 log="$LOGS/servers/$FX_SC_ID/effective-env.txt"
  shift
  rm -f "$log"
  env "$@" /bin/bash "$ROOT/sc-res/swg.sh" launch "$FX_SC_ID" >/dev/null || return 1
  if grep -q "^$name=" "$log"; then sed -n "s/^$name=//p" "$log" | sed 's/^$/empty/'; else echo none; fi
}

fx_state_cache() {
  local res="$ROOT/sc-res" file="SwgClient_r.exe.d9mtstate" own
  plant_stub_engine
  plant_stub_d3dx9
  mkdir -p "$res/d9mt"
  cp "$SWG_SH" "$REPO/src/wine-wrapper.sh" "$res/"
  FX_SC_ID="$(/bin/bash "$res/swg.sh" server-create --name "State Cache" --source installer --driver d9mt --launcher "Launcher.exe" | sed -n 's/^id=//p' | head -1)"
  own="$APP_SUP/servers/$FX_SC_ID/d9mt/$file"

  check "D9MT_STATE_CACHE_MAX is 2048" test "$(fx_sc_env D9MT_STATE_CACHE_MAX)" = 2048
  check "the caller's D9MT_STATE_CACHE_MAX wins" test "$(fx_sc_env D9MT_STATE_CACHE_MAX D9MT_STATE_CACHE_MAX=4096)" = 4096

  check "no seed file: no D9MT_STATE_CACHE_SEED" test "$(fx_sc_env D9MT_STATE_CACHE_SEED)" = none
  echo seed >"$res/d9mt/$file"
  check "a seed in the app is used" test "$(fx_sc_env D9MT_STATE_CACHE_SEED)" = "$res/d9mt/$file"
  mkdir -p "${own%/*}"
  echo seed >"$own"
  check "the server's own seed comes first" test "$(fx_sc_env D9MT_STATE_CACHE_SEED)" = "$own"
  check "the caller's D9MT_STATE_CACHE_SEED wins" test "$(fx_sc_env D9MT_STATE_CACHE_SEED D9MT_STATE_CACHE_SEED=/mine)" = /mine
  check "an empty D9MT_STATE_CACHE_SEED turns it off" test "$(fx_sc_env D9MT_STATE_CACHE_SEED D9MT_STATE_CACHE_SEED=)" = empty

  /bin/bash "$res/swg.sh" server-set "$FX_SC_ID" driver mullion >/dev/null
  check "Mullion gets no cap" test "$(fx_sc_env D9MT_STATE_CACHE_MAX)" = none
  check "Mullion gets no seed" test "$(fx_sc_env D9MT_STATE_CACHE_SEED)" = none
  /bin/bash "$res/swg.sh" server-remove "$FX_SC_ID" --delete-game >/dev/null
}

# --- Group 8: prefix-lifecycle-and-installer
fx_prefix_lifecycle_and_installer() {
  plant_stub_engine
  plant_stub_d3dx9
  : >"$ROOT/stub-wine-trace.log"

  # The first launch prepares the prefix
  local out id prefix
  id="$(/bin/bash "$SWG_SH" server-create --name "SWG Infinity" --source installer --driver d9mt | sed -n 's/^id=//p' | head -1)"
  prefix="$APP_SUP/servers/$id/prefix"
  /bin/bash "$SWG_SH" server-update "$id" --launcher Launcher.exe >/dev/null
  out="$(/bin/bash "$SWG_SH" launch "$id")"
  check "first launch emits @phase 2" grep -qx '@phase 2' <<<"$out"
  check "first launch emits @step" grep -q '^@step ' <<<"$out"
  check "prefix/.engine-stamp created" test -f "$prefix/.engine-stamp"
  check "prefix/.engine-stamp records engine_id" grep -qx 'engine_id=cx-26.3.0-8-x86_64' "$prefix/.engine-stamp"
  check "prefix/.engine-stamp records driver_applied=d9mt" grep -qx 'driver_applied=d9mt' "$prefix/.engine-stamp"
  check "prefix/.engine-stamp records d3dx_installed=true" grep -qx 'd3dx_installed=true' "$prefix/.engine-stamp"
  check "d3dx9_31.dll installed into system32" test -f "$prefix/drive_c/windows/system32/d3dx9_31.dll"
  check "user.reg records d3dx9_31 override" grep -q '"d3dx9_31"="native,builtin"' "$prefix/user.reg"
  check "user.reg enables RawMouseWhenCursorHidden" grep -q '"RawMouseWhenCursorHidden"="y"' "$prefix/user.reg"
  check "user.reg enables IgnoreStaleCursorWarps alongside RawMouseWhenCursorHidden" grep -q '"IgnoreStaleCursorWarps"="y"' "$prefix/user.reg"
  check "sandbox Wine ran with HOME inside SWG_ON_MAC_ROOT" grep -q "WINE HOME=$SWG_ON_MAC_ROOT/home " "$ROOT/stub-wine-trace.log"

  # Toggling mouse.rawMouseLook updates both RawMouseWhenCursorHidden and IgnoreStaleCursorWarps
  /bin/bash "$SWG_SH" server-set "$id" mouse.rawMouseLook false >/dev/null
  check "disabling mouse.rawMouseLook clears RawMouseWhenCursorHidden" grep -q '"RawMouseWhenCursorHidden"="n"' "$prefix/user.reg"
  check "disabling mouse.rawMouseLook clears IgnoreStaleCursorWarps" grep -q '"IgnoreStaleCursorWarps"="n"' "$prefix/user.reg"
  /bin/bash "$SWG_SH" server-set "$id" mouse.rawMouseLook true >/dev/null

  # In-place repair on driver switch (must NOT delete prefix/)
  printf 'keep-prefix' >"$prefix/in-place-sentinel"
  /bin/bash "$SWG_SH" server-set "$id" driver mullion >/dev/null
  /bin/bash "$SWG_SH" launch "$id" >/dev/null
  check "driver switch repairs prefix in place without deleting sentinel" test -f "$prefix/in-place-sentinel"
  check "repaired .engine-stamp updates driver_applied=mullion" grep -qx 'driver_applied=mullion' "$prefix/.engine-stamp"

  # No silent prefix deletion on engine mismatch or missing .engine-stamp (ADR 0004)
  plant_stub_engine "arm64-fex-test" "arm64"
  refuses "refuses engine mismatch without deleting prefix" "belongs to engine" env SWG_ON_MAC_ENGINE_ID="arm64-fex-test" SWG_ON_MAC_ENGINE_ARCH="arm64" /bin/bash "$SWG_SH" launch "$id"
  check "sentinel intact after refused engine mismatch" test -f "$prefix/in-place-sentinel"

  mv "$prefix/.engine-stamp" "$ROOT/saved-stamp"
  refuses "refuses missing .engine-stamp without deleting prefix" "without a valid .engine-stamp" /bin/bash "$SWG_SH" launch "$id"
  check "sentinel intact after refused missing stamp" test -f "$prefix/in-place-sentinel"
  mv "$ROOT/saved-stamp" "$prefix/.engine-stamp"

  # Run Installer flow (NSIS detection -> /D=S:\, auto-detection of executable, existing instance reuse)
  /bin/bash "$SWG_SH" server-update "$id" --clear-launcher >/dev/null
  local nsis_exe="$ROOT/Infinity-Setup.exe"
  printf 'MZ....NullsoftInst....' >"$nsis_exe"
  : >"$ROOT/stub-wine-trace.log"
  out="$(SWG_STUB_INSTALL_DROP="$APP_SUP/servers/$id/game/infinity-launcher.exe" /bin/bash "$SWG_SH" run-installer --id "$id" --installer "$nsis_exe")"
  check "run-installer passes /D=S:\\ for NSIS installers" grep -q '/D=S:\\' "$ROOT/stub-wine-trace.log"
  check "run-installer discovers and records launcher executable" grep -qx 'launcher_executable=infinity-launcher.exe' <<<"$(/bin/bash "$SWG_SH" server-inspect "$id")"

  # Re-running installer on existing instance must not duplicate instances or wipe game/
  printf 'player-config' >"$APP_SUP/servers/$id/game/user.cfg"
  /bin/bash "$SWG_SH" run-installer --id "$id" --installer "$nsis_exe" >/dev/null
  check "re-running installer preserves existing game files" test -f "$APP_SUP/servers/$id/game/user.cfg"
  check "re-running installer does not create duplicate server" test "$(/bin/bash "$SWG_SH" server-list | wc -l | tr -d ' ')" = "1"

  # Reset Wine Prefix safety: nested drive_c items, duplicate folder names across locations,
  # atomic pre-move validation (no partial move), --confirm gate, and --preserve-drive-c
  mkdir -p "$prefix/drive_c/Program Files/InfinityApp/bin" \
           "$prefix/drive_c/users/crossover/AppData/Roaming/InfinityApp" \
           "$prefix/drive_c/users/crossover/AppData/Local/InfinityData" \
           "$prefix/drive_c/SWGCustom" \
           "$CACHES/shaders/$id/mullion"
  printf 'MZ-dc' >"$prefix/drive_c/Program Files/InfinityApp/bin/InfinityLauncher.exe"
  printf 'MZ-client' >"$prefix/drive_c/Program Files/InfinityApp/SwgClient_r.exe"
  printf 'game-tre' >"$prefix/drive_c/Program Files/InfinityApp/data.tre"
  printf '{"opt":1}\n' >"$prefix/drive_c/users/crossover/AppData/Roaming/InfinityApp/settings.json"
  printf 'save-dat' >"$prefix/drive_c/users/crossover/AppData/Local/InfinityData/save.dat"
  printf 'custom-tre' >"$prefix/drive_c/SWGCustom/mod.tre"
  printf 'cached-shader' >"$CACHES/shaders/$id/mullion/shader.bin"

  # Unrewritten C:/windows/... entry point must refuse BEFORE moving any drive_c folder
  /bin/bash "$SWG_SH" server-update "$id" \
    --launcher "C:/windows/unlisted-launcher.exe" >/dev/null
  check_fail "preserve refuses unrewritten C:/windows entry before moving anything" \
    /bin/bash "$SWG_SH" reset-prefix "$id" --confirm --preserve-drive-c
  check "no partial move occurred when preserve pre-check failed" \
    test -f "$prefix/drive_c/Program Files/InfinityApp/data.tre"

  /bin/bash "$SWG_SH" server-update "$id" \
    --launcher "C:/Program Files/InfinityApp/bin/InfinityLauncher.exe" \
    --direct-client "C:/Program Files/InfinityApp/SwgClient_r.exe" >/dev/null

  refuses "reset-prefix without --confirm refuses" "Pass --confirm" /bin/bash "$SWG_SH" reset-prefix "$id"
  check "reset-prefix without --confirm warns about drive_c" grep -q '^@warn .*prefix/drive_c/' <<<"$OUT"
  check "reset-prefix warning lists top-level drive_c/SWGCustom" grep -q 'drive_c:SWGCustom' <<<"$OUT"
  check "reset-prefix warning lists last item (AppData/Roaming/InfinityApp)" grep -q 'AppData/Roaming/InfinityApp' <<<"$OUT"
  check "unconfirmed reset-prefix keeps prefix intact" test -f "$prefix/in-place-sentinel"

  /bin/bash "$SWG_SH" reset-prefix "$id" --confirm --preserve-drive-c >/dev/null
  check "confirmed reset-prefix rebuilds prefix (old sentinel gone)" test ! -f "$prefix/in-place-sentinel"
  check "confirmed reset-prefix clears shader cache" test ! -f "$CACHES/shaders/$id/mullion/shader.bin"
  check "confirmed reset-prefix preserves managed game/user.cfg" test -f "$APP_SUP/servers/$id/game/user.cfg"
  check "--preserve-drive-c moves entire InfinityApp dir including data.tre" test -f "$APP_SUP/servers/$id/game/InfinityApp/data.tre"
  check "--preserve-drive-c moves nested launcher binary" test -f "$APP_SUP/servers/$id/game/InfinityApp/bin/InfinityLauncher.exe"
  check "--preserve-drive-c disambiguates same-name AppData/Roaming/InfinityApp" test -f "$APP_SUP/servers/$id/game/InfinityApp (AppData Roaming)/settings.json"
  check "--preserve-drive-c moves AppData/Local/InfinityData" test -f "$APP_SUP/servers/$id/game/InfinityData/save.dat"
  check "--preserve-drive-c moves top-level drive_c/SWGCustom" test -f "$APP_SUP/servers/$id/game/SWGCustom/mod.tre"
  check "--preserve-drive-c updates launcher.executable" grep -qx 'launcher_executable=InfinityApp/bin/InfinityLauncher.exe' <<<"$(/bin/bash "$SWG_SH" server-inspect "$id")"
  check "--preserve-drive-c updates directClient.executable" grep -qx 'direct_client_executable=InfinityApp/SwgClient_r.exe' <<<"$(/bin/bash "$SWG_SH" server-inspect "$id")"
  check "rebuilt prefix re-establishes dosdevices/s:" test "$(readlink "$prefix/dosdevices/s:")" = "$APP_SUP/servers/$id/game"

  # Launch via wine-wrapper.sh (launcher + directClient + log rotation + lastPlayedAt)
  /bin/bash "$SWG_SH" server-update "$id" --direct-client-arg "--windowed" >/dev/null
  : >"$ROOT/stub-wine-trace.log"
  /bin/bash "$SWG_SH" launch "$id" >/dev/null
  check "launch runs launcher via wine-wrapper with S:\\ path" grep -q 'S:\\InfinityApp\\bin\\InfinityLauncher.exe' "$ROOT/stub-wine-trace.log"
  check "launch writes wine.log header" grep -q '^SWG on Mac ' "$LOGS/servers/$id/wine.log"
  check "launch writes effective-env.txt" test -f "$LOGS/servers/$id/effective-env.txt"
  check "launch updates lastPlayedAt in instance.json" grep -q '^lastPlayedAt=20' <<<"$(/bin/bash "$SWG_SH" server-inspect "$id")"

  /bin/bash "$SWG_SH" launch "$id" --direct >/dev/null
  check "second launch rotates previous wine.log to wine.log.1" test -f "$LOGS/servers/$id/wine.log.1"
  check "launch --direct runs preserved SwgClient_r.exe with args" grep -q 'S:\\InfinityApp\\SwgClient_r.exe --windowed' "$ROOT/stub-wine-trace.log"

  /bin/bash "$SWG_SH" server-remove "$id" --delete-game >/dev/null
}

# --- Group 9: wine-wrapper (its environment; its Game Mode part is in group 5)
fx_wine_wrapper() {
  local d="$ROOT/wrapper" wrapper="$REPO/src/wine-wrapper.sh" rc=0 envlog="$ROOT/wrapper/logs/effective-env.txt"
  # A root whose name means something to the shell
  local SWG_ON_MAC_ROOT="$ROOT/a\$HOME\`touch pwn\`\"q\\z'" id
  local APP_SUP="$SWG_ON_MAC_ROOT/home/Library/Application Support/SWG on Mac"
  local CACHES="$SWG_ON_MAC_ROOT/home/Library/Caches/SWG on Mac"
  mkdir -p "$d/prefix"
  plant_stub_engine
  plant_stub_d3dx9
  : >"$ROOT/stub-wine-trace.log"
  id="$(/bin/bash "$SWG_SH" server-create --name "Quoted" --source installer --launcher "Launcher.exe" | sed -n 's/^id=//p' | head -1)"
  (cd "$d" && /bin/bash "$SWG_SH" launch "$id" >/dev/null)
  check "runtime/env: Wine gets the exact prefix path" grep -qxF "SWG_PREFIX=$APP_SUP/servers/$id/prefix" \
    "$SWG_ON_MAC_ROOT/home/Library/Logs/SWG on Mac/servers/$id/effective-env.txt"
  check "runtime/env: Wine gets the exact cache path" grep -qxF "D9MT_AIR_CACHE=$CACHES/shaders/$id/d9mt/air-cache.sqlite3" \
    "$SWG_ON_MAC_ROOT/home/Library/Logs/SWG on Mac/servers/$id/effective-env.txt"
  check "runtime/env: no command in the path runs" test ! -e "$d/pwn"

  # An env file named "env", which is also a program in PATH, and a caller with another sandbox root
  {
    printf 'SWG_ENGINE=%q\nSWG_PREFIX=%q\nSWG_LOG_DIR=%q\n' "$APP_SUP/engines/cx-26.3.0-8-x86_64" "$d/prefix" "$d/logs"
    printf 'SWG_ON_MAC_ROOT=%q\nSWG_HOME=%q\n' "$d/env-root" "$d/env-root/home"
    printf "WINE_COMPATDB='v=5\nname=swg-on-mac;exe=*;dxgi=wined3d'\n"
  } >"$d/env"
  mkdir "$d/caller-root"
  (cd "$d" && WINESERVER=/other/wineserver DYLD_FALLBACK_LIBRARY_PATH=/other/lib SWG_ON_MAC_ROOT="$d/caller-root" \
    /bin/bash "$wrapper" --env env --mode game -- 'S:\Client.exe') || rc=$?
  check "--env env reads the file in the current folder" test "$rc" = 0 -a -f "$envlog"
  check "the caller's SWG_ON_MAC_ROOT sets SWG_HOME" grep -qxF "SWG_HOME=$d/caller-root/home" "$envlog"
  check "the caller's SWG_ON_MAC_ROOT sets Wine's HOME" grep -qF "WINE HOME=$d/caller-root/home " "$ROOT/stub-wine-trace.log"
  check "an inherited WINESERVER is cleared" lacks '^WINESERVER=' "$envlog"
  check "an inherited DYLD_FALLBACK_LIBRARY_PATH is cleared" lacks '^DYLD_FALLBACK_LIBRARY_PATH=' "$envlog"
  check "effective-env.txt has all of WINE_COMPATDB on one line" \
    grep -qxF 'WINE_COMPATDB=v=5\nname=swg-on-mac;exe=*;dxgi=wined3d' "$envlog"
  rc=0
  (cd "$d" && SWG_ON_MAC_ROOT=relative /bin/bash "$wrapper" --env env -- 'S:\Client.exe' 2>/dev/null) || rc=$?
  check "a relative SWG_ON_MAC_ROOT is refused" test "$rc" = 2
}

# --- Group 10: collect-logs-redaction
# fx_cl_app_log <collector> <new dir>: collect for the user "admin" and unzip; FX_CL_LOG is where app.log goes
fx_cl_app_log() {
  local zip
  mkdir "$2"
  zip="$(SWG_COLLECT_USER=admin SWG_COLLECT_FULLNAME="Alice Example" SWG_COLLECT_HOSTNAMES="Alices-MacBook-Pro" \
    /bin/bash "$1" "$2")"
  unzip -q "$zip" -d "$2/out"
  FX_CL_LOG="$(echo "$2/out"/*)/app.log"
}

fx_collect_logs_redaction() {
  local id zip_path unzip_dir z script
  id="$(/bin/bash "$SWG_SH" server-create --name "SWG Redact Test" --source installer --driver d9mt --launcher "Launcher.exe" | sed -n 's/^id=//p' | head -1)"
  mkdir -p "$APP_SUP/servers/$id/prefix" "$LOGS/servers/$id" "$ROOT/zip-out"

  # Plant credential files that must NEVER be copied (only read for account redaction)
  cat >"$APP_SUP/servers/$id/game/legends.cfg" <<'EOF'
loginClientID=galaxyskywalker
loginClientEncHashedPassword=TOPSECRETBASE64PASSWORD==
EOF
  cat >"$APP_SUP/servers/$id/game/launchersettings.ini" <<'EOF'
[login]
username=secondpilot
AccountName = "galaxyskywalker-alt"
password=PlainTextSecretPassword99
EOF

  printf 'engine_id=cx-26.3.0-8-x86_64\nengine_arch=x86_64\ndriver_applied=d9mt\nd3dx_installed=true\n' >"$APP_SUP/servers/$id/prefix/.engine-stamp"
  printf 'SENSITIVE-PREFIX-REGISTRY-SECRET\n' >"$APP_SUP/servers/$id/prefix/user.reg"

  cat >"$LOGS/app.log" <<EOF
2026-12-07 01:00:00 Starting app for Alice Example on Alices-MacBook-Pro
2026-12-07 01:00:01 Home path: $HOME/Library/Logs/SWG on Mac and /Users/testalice/Documents
2026-12-07 01:00:02 Contact: alice.skywalker@example.com
2026-12-07 01:00:03 Serial Number (system): C02XYZ123456
2026-12-07 01:00:04 Hardware UUID: 12345678-1234-1234-1234-123456789ABC
2026-12-07 01:00:05 Provisioning UDID: 00008112-000123456789001E
2026-12-07 01:00:06 cfg: loginClientEncHashedPassword=MIDLINEBASE64PASSWORD==
2026-12-07 01:00:07 accounts: galaxyskywalker-alt galaxyskywalker end
EOF

  cat >"$LOGS/servers/$id/wine.log" <<'EOF'
SWG on Mac dev: server swg-redact-test, engine cx-26.3.0-8-x86_64 (x86_64), driver d9mt
user=testalice account=galaxyskywalker secondpilot C:\users\testalice\AppData
auth header: password=SuperSecretPass123! "password": "two secret words" token=eyJhbGciOiJIUzI1NiJ9.eyJ1c2VyIjoiYWxpY2UifQ.signature123
network: local 127.0.0.1 remote 192.168.42.99 mac aa:bb:cc:dd:ee:ff version 4.1.2.0
EOF

  # Crash reports of the Game Mode program and of the shader compiler working for it
  local diag="$SWG_ON_MAC_ROOT/home/Library/Logs/DiagnosticReports"
  mkdir -p "$diag"
  echo '{"procName":"SWGGame"}' >"$diag/SWGGame-2026-12-07.ips"
  echo '{"responsibleProc":"SWGGame"}' >"$diag/MTLCompilerService-swg.ips"
  echo '{"responsibleProc":"Safari"}' >"$diag/MTLCompilerService-other.ips"
  plant_mac_bin

  zip_path="$(
    PATH="$MAC_PATH" \
    SWG_COLLECT_USER="testalice" \
    SWG_COLLECT_FULLNAME="Alice Example" \
    SWG_COLLECT_HOSTNAMES="Alices-MacBook-Pro" \
    /bin/bash "$COLLECT_SH" "$ROOT/zip-out"
  )"
  check "collect-logs creates zip archive" test -f "$zip_path"

  unzip_dir="$ROOT/unzipped"
  mkdir -p "$unzip_dir"
  unzip -q "$zip_path" -d "$unzip_dir"
  z="$(echo "$unzip_dir"/*)"

  check "zip includes app.log" test -f "$z/app.log"
  check "zip includes system-info.txt" test -f "$z/system-info.txt"
  check "zip includes server instance.json" test -f "$z/servers/$id/instance.json"
  check "zip includes prefix .engine-stamp" test -f "$z/servers/$id/prefix-engine-stamp.txt"
  check "zip includes server wine.log" test -f "$z/servers/$id/logs/wine.log"
  check "zip never includes legends.cfg" test -z "$(find "$unzip_dir" -name 'legends.cfg')"
  check "zip never includes launchersettings.ini" test -z "$(find "$unzip_dir" -name 'launchersettings.ini')"
  check "zip never includes prefix user.reg" test -z "$(find "$unzip_dir" -name 'user.reg')"
  check "no files left out on clean redaction" test -z "$(find "$unzip_dir" -name 'left-out.txt')"

  # Assert ZERO leaks across every file in the unzipped archive
  local secret
  for secret in \
    "testalice" \
    "Alice Example" \
    "Alices-MacBook-Pro" \
    "galaxyskywalker" \
    "secondpilot" \
    "SuperSecretPass123" \
    "two secret words" \
    "secret words" \
    "TOPSECRETBASE64PASSWORD" \
    "MIDLINEBASE64PASSWORD" \
    "PlainTextSecretPassword99" \
    "alice.skywalker@example.com" \
    "eyJhbGciOiJIUzI1NiJ9" \
    "C02XYZ123456" \
    "12345678-1234-1234-1234-123456789ABC" \
    "00008112-000123456789001E" \
    "192.168.42.99" \
    "aa:bb:cc:dd:ee:ff" \
    "SENSITIVE-PREFIX-REGISTRY-SECRET"; do
    check "redacted zip contains no '$secret'" lacks -r -i -F -- "$secret" "$unzip_dir"
  done

  # Positive preservation checks
  check "redacted zip preserves engine id" grep -r -q -F 'cx-26.3.0-8-x86_64' "$unzip_dir"
  check "redacted zip preserves 127.0.0.1 and version 4.1.2.0" grep -q 'local 127.0.0.1 remote IP mac MAC-ADDRESS version 4.1.2.0' "$z/servers/$id/logs/wine.log"
  check "redacted zip replaces email with EMAIL" grep -q 'Contact: EMAIL' "$z/app.log"
  check "an account name that starts with another is redacted whole" grep -q 'accounts: ACCOUNT ACCOUNT end$' "$z/app.log"
  check "zip includes the crash report of SWGGame" test -f "$z/crash-reports/SWGGame-2026-12-07.ips"
  check "zip includes the shader compiler's report for SWGGame" test -f "$z/crash-reports/MTLCompilerService-swg.ips"
  check "zip has no other shader compiler reports" test ! -e "$z/crash-reports/MTLCompilerService-other.ips"

  # A user name too common to redact everywhere still goes from paths, also below another folder
  cat >"$LOGS/app.log" <<'EOF'
mac /System/Volumes/Data/Users/admin/x
wine Z:\System\Volumes\Data\Users\admin\y
EOF
  fx_cl_app_log "$COLLECT_SH" "$ROOT/zip-admin"
  check "a common user name goes from a path below another folder" grep -qx 'mac /System/Volumes/Data/Users/USER/x' "$FX_CL_LOG"
  check "a common user name goes from a Windows path" grep -qix 'wine Z:\\System\\Volumes\\Data\\Users\\USER\\y' "$FX_CL_LOG"

  # The leak check, with a collector that doesn't redact JWTs
  script="$ROOT/collect-no-jwt.sh"
  sed '/gsub(\/eyJ/d' "$COLLECT_SH" >"$script"
  check_fail "leak check fixture: the JWT redaction is gone" cmp -s "$COLLECT_SH" "$script"
  echo 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.c2lnbmF0dXJl' >"$LOGS/app.log"
  fx_cl_app_log "$script" "$ROOT/zip-jwt"
  check "a file that still has a JWT is left out" test ! -e "$FX_CL_LOG"
  check "left-out.txt names it" grep -qx '  app.log' "${FX_CL_LOG%/*}/left-out.txt"

  /bin/bash "$SWG_SH" server-remove "$id" --delete-game >/dev/null
}

# --- Group 11: driver-pins (check-d9mt-pin.sh and check-mullion-pin.sh on planted trees)
fx_pin_run() {
  local script=$1 d=$2
  shift 2
  rm -f "$d/gh/asked.txt" "$d/gh/runs.n"
  FX_PIN_RC=0
  PIN_ROOT="$d/tree" GH="$ROOT/driver-pins/gh" FX_PIN="$d/gh" PIN_RETRY_SLEEP=0 PIN_POLL_SLEEP=0 \
    /bin/bash "$script" "$@" >"$d/out.txt" 2>&1 || FX_PIN_RC=$?
}

fx_pin_asked() {
  if [ -f "$1/gh/asked.txt" ]; then wc -l <"$1/gh/asked.txt" | tr -d ' '; else echo 0; fi
}

# fx_pin_is <dir> <exit status> <number of requests, or any> [grep args for a line of its output]
fx_pin_is() {
  local d=$1 rc=$2 asked=$3
  shift 3
  [ "$FX_PIN_RC" = "$rc" ] || return 1
  [ "$asked" = any ] || [ "$(fx_pin_asked "$d")" = "$asked" ] || return 1
  [ $# -eq 0 ] || grep -q "$@" "$d/out.txt"
}

fx_pin_runs() {
  printf '{"workflow_runs":[{"status":"%s","conclusion":%s,"event":"%s","html_url":"https://github.example/runs/%s"}]}\n' \
    "$1" "$2" "$3" "$4"
}

fx_mlp_tree() {
  local d=$1 commit=$2
  mkdir -p "$d/tree/src"
  cat >"$d/tree/src/swg.sh" <<EOF
MULLION_COMMIT="$commit"
MULLION_URL="https://github.com/jdrly/mullion/releases/download/swtor-builds/mullion-swtor-$commit.tar.xz"
MULLION_API_URL="https://api.github.com/repos/jdrly/mullion/releases/assets/42"
MULLION_SIZE=1000
MULLION_SHA256="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
EOF
}

# fx_mlp_asset <commit> <size> <sha256> [tag]: GitHub's answer for the asset
fx_mlp_asset() {
  printf '{"name":"mullion-swtor-%s.tar.xz","size":%s,"digest":"sha256:%s","browser_download_url":"https://github.com/jdrly/mullion/releases/download/%s/mullion-swtor-%s.tar.xz"}\n' \
    "$1" "$2" "$3" "${4:-swtor-builds}" "$1"
}

fx_driver_pins() {
  check "driver-pins: jq is available for stand-in gh" command -v jq >/dev/null 2>&1

  # Answers from the files in $FX_PIN
  mkdir -p "$ROOT/driver-pins"
  cat >"$ROOT/driver-pins/gh" <<'GH'
#!/bin/bash
[ "${1:-}" = api ] && [ "${2:-}" = --jq ] && [ $# = 4 ] || { echo "stand-in gh: unexpected args: $*" >&2; exit 64; }
filter=$3 path=$4
echo "$path" >>"$FX_PIN/asked.txt"
case "$path" in
  repos/jdrly/d9mt/compare/*...main) f=main ;;
  repos/jdrly/mullion/compare/*...swtor-on-mac) f=branch ;;
  repos/jdrly/mullion/releases/assets/*) f=asset ;;
  repos/jdrly/d9mt/actions/workflows/checks.yml/runs\?head_sha=* | \
  repos/jdrly/mullion/actions/workflows/swtor.yml/runs\?head_sha=*)
    n=$(( $(cat "$FX_PIN/runs.n" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$FX_PIN/runs.n"
    f=runs; [ ! -f "$FX_PIN/runs.$n" ] || f=runs.$n ;;
  *) echo "stand-in gh: unexpected path: $path" >&2; exit 64 ;;
esac
[ -f "$FX_PIN/$f" ] || { echo "error connecting to api.github.com" >&2; exit 1; }
[ -s "$FX_PIN/$f" ] || { echo "unexpected end of JSON input" >&2; exit 1; }
case "$(head -n 1 "$FX_PIN/$f")" in
  "HTTP "*) echo "gh: planted error ($(head -n 1 "$FX_PIN/$f"))" >&2; exit 1 ;;
esac
exec jq -r "$filter" "$FX_PIN/$f"
GH
  chmod 755 "$ROOT/driver-pins/gh"

  # --- d9mt-pin
  local d="$ROOT/driver-pins/d9mt" g="$ROOT/driver-pins/d9mt/gh"
  local pin="1111111111111111111111111111111111111111"
  local d9script="$REPO/scripts/check-d9mt-pin.sh"
  mkdir -p "$d/tree/scripts" "$d/tree/prebuilt/d9mt" "$g"

  echo "COMMIT=$pin" >"$d/tree/scripts/build-d9mt.sh"
  echo "1111111" >"$d/tree/prebuilt/d9mt/VERSION"
  echo '{"status":"ahead"}' >"$g/main"

  fx_pin_runs completed '"success"' push 1 >"$g/runs"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: on main with green push run passes" test "$FX_PIN_RC" = 0
  check "d9mt-pin: queried exact commit runs" grep -qx "repos/jdrly/d9mt/actions/workflows/checks.yml/runs?head_sha=$pin&per_page=100" "$g/asked.txt"

  # prebuilt/d9mt absent: passes by default, fails with --require-prebuilt
  rm -rf "$d/tree/prebuilt/d9mt"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: missing prebuilt/d9mt passes without --require-prebuilt" fx_pin_is "$d" 0 any 'skipping VERSION check'
  fx_pin_run "$d9script" "$d" --require-prebuilt
  check "d9mt-pin: missing prebuilt/d9mt fails with --require-prebuilt before GitHub" fx_pin_is "$d" 1 0

  # prebuilt/d9mt exists without VERSION or with wrong VERSION: fails before GitHub
  mkdir -p "$d/tree/prebuilt/d9mt"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: prebuilt/d9mt dir without VERSION fails before GitHub" fx_pin_is "$d" 1 0
  echo "2222222" >"$d/tree/prebuilt/d9mt/VERSION"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: mismatched prebuilt/d9mt/VERSION fails before GitHub" fx_pin_is "$d" 1 0 'is not the pin'
  echo "1111111" >"$d/tree/prebuilt/d9mt/VERSION"

  fx_pin_runs completed '"success"' pull_request 2 >"$g/runs"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: PR-only green run fails" fx_pin_is "$d" 1 any 'has no green run of the pin'

  fx_pin_runs completed '"failure"' push 3 >"$g/runs"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: failed push run fails and names URL" fx_pin_is "$d" 1 any -x '\[d9mt pin\]   push: failure https://github.example/runs/3'

  printf '{"workflow_runs":[{"status":"completed","conclusion":"cancelled","event":"push","html_url":"https://github.example/runs/4"},{"status":"completed","conclusion":"success","event":"workflow_dispatch","html_url":"https://github.example/runs/5"}]}\n' >"$g/runs"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: workflow_dispatch green run passes" fx_pin_is "$d" 0 any 'https://github.example/runs/5$'

  fx_pin_runs in_progress null push 6 >"$g/runs"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: in-progress run without --wait exits 2 (NO VERDICT)" fx_pin_is "$d" 2 any 'NO VERDICT'
  cp "$g/runs" "$g/runs.1"
  fx_pin_runs completed '"success"' push 6 >"$g/runs.2"
  fx_pin_run "$d9script" "$d" --wait 1
  check "d9mt-pin: in-progress then green with --wait passes" fx_pin_is "$d" 0 any 'still going'
  rm -f "$g/runs.1" "$g/runs.2"
  fx_pin_runs completed '"success"' push 6 >"$g/runs"
  fx_pin_run "$d9script" "$d" --wait 08
  check "d9mt-pin: --wait 08 is 8 minutes, not a bad octal" test "$FX_PIN_RC" = 0

  echo "HTTP 502" >"$g/runs"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: HTTP 502 retries 3 times and exits 2 (NO VERDICT)" fx_pin_is "$d" 2 4 'NO VERDICT'

  rm -f "$g/runs"
  echo '{"status":"diverged"}' >"$g/main"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: commit diverged from main fails" test "$FX_PIN_RC" = 1
  echo "HTTP 404" >"$g/main"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: 404 fails on first attempt" fx_pin_is "$d" 1 1
  echo '{"status":"ahead"}' >"$g/main"

  echo "COMMIT=1111111" >"$d/tree/scripts/build-d9mt.sh"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: short COMMIT fails before GitHub" fx_pin_is "$d" 1 0

  # Repo's committed scripts/build-d9mt.sh pin
  rm -rf "$d/tree"
  mkdir -p "$d/tree/scripts"
  cp "$REPO/scripts/build-d9mt.sh" "$d/tree/scripts/"
  fx_pin_runs completed '"success"' push 7 >"$g/runs"
  fx_pin_run "$d9script" "$d"
  check "d9mt-pin: repo scripts/build-d9mt.sh COMMIT is valid 40-hex" fx_pin_is "$d" 0 any -E '^\[d9mt pin\] pin [0-9a-f]{40}'

  # --- mullion-pin
  local md="$ROOT/driver-pins/mullion" mg="$ROOT/driver-pins/mullion/gh"
  local mlscript="$REPO/scripts/check-mullion-pin.sh"
  local sha_a="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  mkdir -p "$mg"
  fx_mlp_tree "$md" "$pin"
  echo '{"status":"ahead"}' >"$mg/branch"
  fx_mlp_asset "$pin" 1000 "$sha_a" >"$mg/asset"
  fx_pin_runs completed '"success"' push 1 >"$mg/runs"

  fx_pin_run "$mlscript" "$md"
  check "mullion-pin: on swtor-on-mac with matching asset and green push run passes" test "$FX_PIN_RC" = 0
  check "mullion-pin: queried exact commit runs" grep -qx "repos/jdrly/mullion/actions/workflows/swtor.yml/runs?head_sha=$pin&per_page=100" "$mg/asked.txt"
  check "mullion-pin: queried the asset" grep -qx 'repos/jdrly/mullion/releases/assets/42' "$mg/asked.txt"

  fx_pin_runs completed '"failure"' push 2 >"$mg/runs"
  fx_pin_run "$mlscript" "$md"
  check "mullion-pin: failed push run fails and names URL" fx_pin_is "$md" 1 any -x '\[Mullion pin\]   push: failure https://github.example/runs/2'

  fx_pin_runs completed '"success"' pull_request 3 >"$mg/runs"
  fx_pin_run "$mlscript" "$md"
  check "mullion-pin: PR-only green run fails" test "$FX_PIN_RC" = 1

  fx_pin_runs completed '"success"' workflow_dispatch 4 >"$mg/runs"
  fx_pin_run "$mlscript" "$md"
  check "mullion-pin: workflow_dispatch-only green run fails" test "$FX_PIN_RC" = 1

  fx_pin_runs in_progress null push 5 >"$mg/runs"
  fx_pin_run "$mlscript" "$md"
  check "mullion-pin: in-progress run without --wait exits 2 (NO VERDICT)" fx_pin_is "$md" 2 any 'NO VERDICT'
  cp "$mg/runs" "$mg/runs.1"
  fx_pin_runs completed '"success"' push 5 >"$mg/runs.2"
  fx_pin_run "$mlscript" "$md" --wait 1
  check "mullion-pin: in-progress then green with --wait passes" fx_pin_is "$md" 0 any 'still going'
  rm -f "$mg/runs.1" "$mg/runs.2"
  fx_pin_runs completed '"success"' push 1 >"$mg/runs"

  fx_mlp_asset "$pin" 1001 "$sha_a" >"$mg/asset"
  fx_pin_run "$mlscript" "$md"
  check "mullion-pin: mismatched asset size fails" test "$FX_PIN_RC" = 1
  fx_mlp_asset "$pin" 1000 "$sha_a" other-tag >"$mg/asset"
  fx_pin_run "$mlscript" "$md"
  check "mullion-pin: the same asset on another release fails" test "$FX_PIN_RC" = 1
  fx_pin_run "$mlscript" "$md" ""
  check "mullion-pin: an empty argument is a usage error" test "$FX_PIN_RC" = 64
  fx_mlp_asset "$pin" 1000 "$sha_a" >"$mg/asset"

  echo '{"status":"diverged"}' >"$mg/branch"
  fx_pin_run "$mlscript" "$md"
  check "mullion-pin: commit diverged from swtor-on-mac fails" test "$FX_PIN_RC" = 1
  rm -f "$mg/branch"
  fx_pin_run "$mlscript" "$md"
  check "mullion-pin: network failure retries 3 times and exits 2" fx_pin_is "$md" 2 3 'NO VERDICT'
  echo '{"status":"ahead"}' >"$mg/branch"

  fx_mlp_tree "$md" "1111111"
  fx_pin_run "$mlscript" "$md"
  check "mullion-pin: short MULLION_COMMIT fails before GitHub" fx_pin_is "$md" 1 0

  # Repo's committed src/swg.sh MULLION_* pin lines
  rm -rf "$md/tree"
  mkdir -p "$md/tree/src"
  cp "$REPO/src/swg.sh" "$md/tree/src/"
  local repo_pin repo_size repo_sha
  repo_pin="$(sed -n 's/^MULLION_COMMIT=//p' "$REPO/src/swg.sh" | head -n 1 | tr -d '"')"
  repo_size="$(sed -n 's/^MULLION_SIZE=//p' "$REPO/src/swg.sh" | head -n 1 | tr -d '"')"
  repo_sha="$(sed -n 's/^MULLION_SHA256=//p' "$REPO/src/swg.sh" | head -n 1 | tr -d '"')"
  fx_mlp_asset "$repo_pin" "$repo_size" "$repo_sha" >"$mg/asset"
  fx_pin_run "$mlscript" "$md"
  check "mullion-pin: repo src/swg.sh MULLION_* lines agree" fx_pin_is "$md" 0 any -Ex '\[Mullion pin\] pin [0-9a-f]{40}'
}

# --- Group 12: build-ntdll (build.sh's check of prebuilt/ntdll, in a copy of the files it reads)
# fx_bn <strict: 1 or empty> <text>: build.sh fails, and its last line has <text>. Nothing is
# built: a release build refuses SWG_ON_MAC_MULLION_DIR right after the prebuilt checks.
FX_BN_PASSED="SWG_ON_MAC_MULLION_DIR is for development builds only"
fx_bn() {
  local t="$ROOT/build-ntdll"
  if env -u SWG_ON_MAC_COMPILE_ONLY PATH="$t/bin:$PATH" SWG_ON_MAC_VERSION=0.1.0 SWG_ON_MAC_MULLION_DIR="$t" \
    SWG_ON_MAC_REQUIRE_DRIVERS="$1" /bin/bash "$t/build.sh" >"$t/out.txt" 2>&1; then return 1; fi
  tail -n 1 "$t/out.txt" | grep -qF "$2"
}
fx_bn_plant() {
  local nt="$ROOT/build-ntdll/prebuilt/ntdll" f p
  rm -rf "$nt"
  mkdir -p "$nt"
  for f in ntdll.so COPYING.LIB LICENSE; do echo "$f" >"$nt/$f"; done
  fx_bn_patches ntdll >"$nt/VERSION"
}
fx_bn_patches() { # <winemac|ntdll>: the VERSION lines of its current patches
  local p
  for p in $(sed -n 's/^PATCHES="\(.*\)"$/\1/p' "$REPO/scripts/build-$1.sh"); do
    echo "  patches/$p.patch sha256 $(sha256_file "$REPO/patches/$p.patch")"
  done
}

fx_build_ntdll() {
  local t="$ROOT/build-ntdll" nt="$ROOT/build-ntdll/prebuilt/ntdll" f p
  mkdir -p "$t/bin" "$t/src" "$t/scripts/lib" "$t/prebuilt/d9mt/bridge" "$t/prebuilt/d9mt/LICENSES" "$t/prebuilt/winemac/x86_64-windows" "$t/prebuilt/winemac/i386-windows" \
    "$t/.cache/sparkle-$(sed -n 's/^SPARKLE_VERSION="\(.*\)"$/\1/p' "$REPO/build.sh")/Sparkle.framework"
  cp "$REPO/build.sh" "$t/"
  cp "$SWG_SH" "$t/src/"
  cp "$REPO/scripts/build-ntdll.sh" "$REPO/scripts/build-winemac.sh" "$t/scripts/"
  cp "$REPO/scripts/lib/common.sh" "$t/scripts/lib/"
  cp -R "$REPO/patches" "$t/"
  printf '#!/bin/bash\necho 26.5\n' >"$t/bin/xcrun"
  chmod 755 "$t/bin/xcrun"
  local d9="d9mt/d3d9.dll d9mt/d3d9-x64.dll d9mt/winemetal32.dll d9mt/winemetal64.dll d9mt/winemetal.so d9mt/VERSION
    d9mt/LICENSE d9mt/THIRD_PARTY_NOTICES.md d9mt/LICENSES/DXVK-LICENSE.txt d9mt/bridge/LICENSE d9mt/bridge/COPYING.LIB"
  for f in $d9 winemac/winemac.so winemac/x86_64-windows/winemac.drv winemac/i386-windows/winemac.drv \
    winemac/COPYING.LIB winemac/LICENSE; do echo "$f" >"$t/prebuilt/$f"; done
  fx_bn_patches winemac >"$t/prebuilt/winemac/VERSION"

  check "no prebuilt/ntdll: a release build with required drivers fails" fx_bn 1 "Missing prebuilt/ntdll"
  check "no prebuilt/ntdll: another build goes on" fx_bn "" "$FX_BN_PASSED"
  check "no prebuilt/ntdll: with a note" grep -q '^Note: prebuilt/ntdll not present' "$t/out.txt"

  fx_bn_plant
  check "prebuilt/ntdll from the current patches passes" fx_bn 1 "$FX_BN_PASSED"
  for f in ntdll.so VERSION COPYING.LIB LICENSE; do
    fx_bn_plant
    rm "$nt/$f"
    check "prebuilt/ntdll without $f fails" fx_bn 1 "missing prebuilt/ntdll/$f"
  done
  for p in ntdll-msync-alert-fd ntdll-foreign-thread-faults; do
    fx_bn_plant
    echo changed >>"$t/patches/$p.patch"
    check "prebuilt/ntdll from another $p.patch fails" fx_bn 1 "not built from current patches/$p.patch"
    rm "$t/patches/$p.patch"
    check "a missing $p.patch fails" fx_bn 1 "Missing patches/$p.patch"
    cp "$REPO/patches/$p.patch" "$t/patches/"
  done
  fx_bn_plant

  # prebuilt/d9mt and prebuilt/winemac
  for f in $d9; do
    mv "$t/prebuilt/$f" "$t/moved"
    check "prebuilt/d9mt without ${f#d9mt/} fails" fx_bn 1 "Incomplete prebuilt/d9mt"
    mv "$t/moved" "$t/prebuilt/$f"
  done
  p=winemac-app-icon
  echo changed >>"$t/patches/$p.patch"
  check "prebuilt/winemac from another $p.patch fails" fx_bn 1 "not built from current patches/$p.patch"
  rm "$t/patches/$p.patch"
  check "a missing $p.patch fails" fx_bn 1 "Missing patches/$p.patch"
  cp "$REPO/patches/$p.patch" "$t/patches/"
  sed 's/^PATCHES=.*/PATCHES=/' "$REPO/scripts/build-winemac.sh" >"$t/scripts/build-winemac.sh"
  check "no PATCHES in build-winemac.sh fails" fx_bn 1 "names no PATCHES"
  cp "$REPO/scripts/build-winemac.sh" "$t/scripts/"
  printf '#!/bin/bash\nexit 1\n' >"$t/bin/shasum"
  chmod 755 "$t/bin/shasum"
  check_fail "a failing shasum doesn't pass the patch check" fx_bn 1 "$FX_BN_PASSED"
  rm "$t/bin/shasum"
  sed 's/^MULLION_SHA256=.*/MULLION_SHA256=/' "$SWG_SH" >"$t/src/swg.sh"
  check "an empty MULLION_* pin fails without required drivers" fx_bn "" "src/swg.sh is missing MULLION_SHA256"
  cp "$SWG_SH" "$t/src/swg.sh"
}

# --- Group 13: arm64-staging (stage-components.sh and build.sh's checks of the ARM64 components, offline)
# fx_st <args>: stage-components.sh with the lock FX_ST_LOCK and this group's own download cache
fx_st() {
  SWG_ON_MAC_PREBUILT_LOCK="$FX_ST_LOCK" SWG_ON_MAC_CACHE_DIR="$ROOT/staging/cache" \
    /bin/bash "$REPO/scripts/stage-components.sh" "$@"
}
# fx_st_fails <text> <args>: stage-components.sh fails and says so. Its output is in OUT.
fx_st_fails() {
  local text=$1 rc=0
  shift
  OUT="$(trap - ERR; fx_st "$@" 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] && grep -qF -- "$text" <<<"$OUT" && return 0
  echo "  exit $rc: $OUT" >&2
  return 1
}
# fx_st_tree: a new release tree in staging/tree, every file with its own content
fx_st_tree() {
  rm -rf "$ROOT/staging/tree"
  cp -R "$ROOT/staging/release" "$ROOT/staging/tree"
}
# fx_st_lock <what> <error text> <sed script>: the lock with that edit is refused, and nothing is staged
fx_st_lock() {
  local d="$ROOT/staging" what=$1 text=$2 FX_ST_LOCK="$ROOT/staging/edited.lock"
  sed "$3" "$REPO/prebuilt.lock" >"$FX_ST_LOCK"
  check_fail "prebuilt.lock, $what: the edit changed it" cmp -s "$REPO/prebuilt.lock" "$FX_ST_LOCK"
  check "prebuilt.lock, $what: refused" fx_st_fails "$text" --standin "$d/from-edited"
  check "prebuilt.lock, $what: nothing staged" fx_st_no_dest "$d/from-edited"
}
# fx_st_no_dest <dest>: neither it nor its unfinished copy is there
fx_st_no_dest() {
  [ ! -e "$1" ] && [ -z "$(find "${1%/*}" -name "${1##*/}*")" ]
}
# fx_st_pack <component> <dir> <member>: pack it into the cache and pin it in staging/fake.lock
fx_st_pack() {
  local d="$ROOT/staging" name="$1-fake.tar.xz" sha
  tar -cJf "$d/$name" -C "$2" "$3"
  sha="$(sha256_file "$d/$name")"
  mkdir -p "$d/cache/$sha"
  mv "$d/$name" "$d/cache/$sha/$name"
  sed -e "s|^$1_url=.*|$1_url=https://github.com/jdrly/fake/releases/download/fixture/$name|" \
    -e "s|^$1_sha256=.*|$1_sha256=$sha|" "$d/fake.lock" >"$d/fake.lock.new"
  mv "$d/fake.lock.new" "$d/fake.lock"
}
# fx_st_archive <component>: its pinned archive in the cache
fx_st_archive() {
  echo "$ROOT/staging/cache/$(sed -n "s/^$1_sha256=//p" "$ROOT/staging/fake.lock")/$1-fake.tar.xz"
}
# fx_st_build <text> [VAR=value...] [-- <build.sh args>]: build.sh fails, and its last line has <text>
fx_st_build() {
  local t="$ROOT/staging/build" text=$1 vars=()
  shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do vars[${#vars[@]}]=$1; shift; done
  [ $# -eq 0 ] || shift
  if env -u SWG_ON_MAC_COMPILE_ONLY PATH="$t/bin:$PATH" "${vars[@]}" /bin/bash "$t/build.sh" ${1+"$@"} >"$t/out.txt" 2>&1; then return 1; fi
  tail -n 1 "$t/out.txt" | grep -qF -- "$text"
}

fx_arm64_staging() {
  local d="$ROOT/staging" t="$ROOT/staging/tree" files f missed k c v sum
  local FX_ST_LOCK="$REPO/prebuilt.lock"
  mkdir -p "$d"
  files="$(awk '/^files="/ { on = 1; sub(/^files="/, "") } on { end = sub(/"$/, ""); print; if (end) exit }' "$REPO/scripts/stage-components.sh")"

  # Stand-ins
  fx_st --standin "$d/standin"
  missed=""
  for f in $files; do [ -s "$d/standin/$f" ] || missed="$missed $f"; done
  check "--standin makes every required file" test -n "$files" -a -z "$missed"
  check "--standin copies the lock to VERSION" cmp -s "$REPO/prebuilt.lock" "$d/standin/VERSION"
  check "--standin marks the tree" test -f "$d/standin/STANDIN"
  echo kept >"$d/standin/sentinel"
  check "--standin refuses a destination that exists" fx_st_fails "destination exists" --standin "$d/standin"
  check "the refused destination stays as it was" grep -qx kept "$d/standin/sentinel"
  rm "$d/standin/sentinel"
  ln -s "$d/nowhere" "$d/dangling"
  check "--standin refuses a dangling link as its destination" fx_st_fails "destination exists" --standin "$d/dangling"
  rm "$d/dangling"

  # --verify-release
  cp -R "$d/standin" "$d/release"
  rm "$d/release/STANDIN"
  check "--verify-release takes a complete tree" fx_st --verify-release "$d/release"
  check "--verify-release refuses stand-ins" fx_st_fails "not release components" --verify-release "$d/standin"
  SWG_ON_MAC_COMPONENTS_DIR="$d/release" fx_st --bundle "$d/local"
  check "local components are marked" test -f "$d/local/LOCAL"
  check "--verify-release refuses local components" fx_st_fails "not release components" --verify-release "$d/local"

  missed=""
  for f in VERSION $files; do
    mv "$d/release/$f" "$d/moved"
    fx_st_fails "missing or empty $f" --verify-release "$d/release" || missed="$missed missing:$f"
    : >"$d/release/$f"
    fx_st_fails "missing or empty $f" --verify-release "$d/release" || missed="$missed empty:$f"
    mv "$d/moved" "$d/release/$f"
  done
  check "--verify-release refuses a tree with any file missing or empty${missed:+ (not$missed)}" test -z "$missed"
  check "--verify-release takes the tree with all of them back" fx_st --verify-release "$d/release"

  fx_st_tree
  mv "$t/fex/LICENSE" "$d/moved"
  ln -s "$d/moved" "$t/fex/LICENSE"
  check "--verify-release refuses a link in place of a file" fx_st_fails "link or special file" --verify-release "$t"
  fx_st_tree
  mv "$t/mullion/i386-windows" "$d/moved-dir"
  ln -s "$d/moved-dir" "$t/mullion/i386-windows"
  check "--verify-release refuses a link in place of a folder" fx_st_fails "link or special file" --verify-release "$t"
  fx_st_tree
  ln -s nowhere "$t/fex/extra"
  check "--verify-release refuses a link beside the files" fx_st_fails "link or special file" --verify-release "$t"
  check "local components with a link are refused" env SWG_ON_MAC_COMPONENTS_DIR="$t" /bin/bash -c \
    'if out="$("$1" --bundle "$2" 2>&1)"; then exit 1; fi; grep -q "link or special file" <<<"$out"' _ \
    "$REPO/scripts/stage-components.sh" "$d/local-link"
  check "local components with a link leave nothing" fx_st_no_dest "$d/local-link"

  # The two Metal bridges: a copy is as wrong as a link
  fx_st_tree
  cp "$t/mullion/aarch64-unix/winemetal.so" "$t/d9mt/aarch64-unix/d9mtmetal.so"
  check_fail "the copied bridge is a file of its own" test "$t/mullion/aarch64-unix/winemetal.so" -ef "$t/d9mt/aarch64-unix/d9mtmetal.so"
  check "--verify-release refuses a copied .so bridge" fx_st_fails "share a bridge" --verify-release "$t"
  fx_st_tree
  cp "$t/mullion/aarch64-windows/winemetal.dll" "$t/d9mt/aarch64-windows/d9mtmetal.dll"
  check "--verify-release refuses a copied .dll bridge" fx_st_fails "share a bridge" --verify-release "$t"
  fx_st_tree
  echo obsolete >"$t/d9mt/aarch64-unix/winemetal.so"
  check "--verify-release refuses d9mt's obsolete winemetal.so" fx_st_fails "obsolete winemetal.so" --verify-release "$t"
  fx_st_tree
  sed 's/^mach9_size=.*/mach9_size=1/' "$REPO/prebuilt.lock" >"$t/VERSION"
  check "--verify-release refuses the VERSION of another lock" fx_st_fails "VERSION is not a copy" --verify-release "$t"

  # The lock: every key exactly once, with a value of its kind
  fx_st_lock "a line without =" "malformed lock line" '1s/^/garbage\
/'
  fx_st_lock "a malformed key" "malformed lock key" 's/^fex_url=/fex-url=/'
  fx_st_lock "an unknown key" "unknown lock key: extra_url" '1s/^/extra_url=x\
/'
  fx_st_lock "a duplicate key" "duplicate lock key: mach9_version" '1s/^/mach9_version=v0.8.1\
/'
  while IFS='=' read -r k _; do
    fx_st_lock "no $k" "missing lock key: $k" "/^$k=/d"
  done <"$REPO/prebuilt.lock"
  sum="$(sed -n 's/^fex_sha256=//p' "$REPO/prebuilt.lock")"
  while read -r k v; do
    fx_st_lock "$k=$v" "invalid value for $k" "s|^$k=.*|$k=$v|"
  done <<LOCK
mach9_version 0.8.1
mach9_version v0.8
mach9_version v0.8.1/../x
mach9_size 0
mach9_size 12a
mach9_url http://github.com/athei/mach9/wine.tar.xz
mach9_url https://github.com/athei/mach9/wine.zip
mach9_api_url https://api.github.com/repos/athei/mach9/releases/latest
fex_url https://example.com/fex.tar.xz
fex_url https://github.com.example.com/fex.tar.xz
fex_sha256 ${sum%?}
fex_sha256 ${sum}0
fex_sha256 ${sum%?}G
fex_sha256
LOCK

  # Pinned archives, already in the cache
  cp "$REPO/prebuilt.lock" "$d/fake.lock"
  for c in ntdll macdrv; do fx_st_pack "$c" "$d/release/wine/$c" .; done
  for c in fex d9mt mullion; do fx_st_pack "$c" "$d/release/$c" .; done
  FX_ST_LOCK="$d/fake.lock"
  fx_st --bundle "$d/bundle"
  missed=""
  for f in $files; do cmp -s "$d/release/$f" "$d/bundle/$f" || missed="$missed $f"; done
  check "--bundle unpacks every library to its place" test -z "$missed"
  check "--bundle needs no Mach9 and leaves it out" test ! -e "$d/bundle/wine/wine.app"
  check "--verify-release takes the bundled tree" fx_st --verify-release "$d/bundle"
  mkdir -p "$d/mach9/wine/wine.app/Contents" "$d/mach9/wine/other"
  echo mach9 >"$d/mach9/wine/wine.app/Contents/Info.plist"
  echo other >"$d/mach9/wine/other/file"
  fx_st_pack mach9 "$d/mach9" wine
  fx_st --mach9 "$d/only-mach9"
  check "--mach9 unpacks only wine.app" test "$(cd "$d/only-mach9" && find . -type f)" = ./wine/wine.app/Contents/Info.plist
  for c in ntdll macdrv fex d9mt mullion; do
    f="$(fx_st_archive "$c")"
    cp "$f" "$d/good.tar.xz"
    echo corrupt >>"$f"
    check "a corrupt $c archive is refused" fx_st_fails "SHA-256 mismatch" --bundle "$d/corrupt"
    check "a corrupt $c archive leaves nothing" fx_st_no_dest "$d/corrupt"
    mv "$d/good.tar.xz" "$f"
  done
  fx_st_tree
  rm "$t/fex/aarch64-unix/libwow64fex.so"
  fx_st_pack fex "$t/fex" .
  check "a pinned archive without a required file is refused" \
    fx_st_fails "missing or empty fex/aarch64-unix/libwow64fex.so" --bundle "$d/incomplete"
  check "a pinned archive without a required file leaves nothing" fx_st_no_dest "$d/incomplete"

  # build.sh, in a copy whose xcrun has an SDK that is too old: a build past these checks stops there
  local refused="are for development builds only" passed="Needs macOS 26 SDK"
  mkdir -p "$d/build/bin" "$d/build/scripts/lib"
  cp "$REPO/build.sh" "$d/build/"
  cp "$REPO/scripts/lib/common.sh" "$d/build/scripts/lib/"
  printf '#!/bin/bash\necho 15.0\n' >"$d/build/bin/xcrun"
  chmod 755 "$d/build/bin/xcrun"
  for v in SWG_ON_MAC_ARM64_STANDIN=1 "SWG_ON_MAC_COMPONENTS_DIR=$d/release"; do
    k="${v%%=*}"
    check "build.sh refuses $k in a release build" fx_st_build "$refused" "$v" SWG_ON_MAC_VERSION=0.1.0
    check "build.sh refuses $k with required drivers" \
      fx_st_build "$refused" "$v" SWG_ON_MAC_VERSION=0.1.0-dev.1 SWG_ON_MAC_REQUIRE_DRIVERS=1
    check "build.sh refuses $k with --install" fx_st_build "$refused" "$v" SWG_ON_MAC_VERSION=0.1.0-dev.1 -- --install
    check "build.sh takes $k in a development build" fx_st_build "$passed" "$v" SWG_ON_MAC_VERSION=0.1.0-dev.1
  done
  check "build.sh takes a release build without them" fx_st_build "$passed" SWG_ON_MAC_VERSION=0.1.0
}

# --- Group 14: arm64-engine (Mach9 on macOS 27: the scripts as in the app bundle, with stand-ins for
# the engine, its libraries and an icon)
fx_a64_swg() { /bin/bash "$ROOT/a64-res/swg.sh" "$@"; }
# fx_a64_same <component file> <engine file>
fx_a64_same() { [ ! -L "$FX_A64_RT/$2" ] && cmp -s "$SWG_ON_MAC_ARM64_COMPONENTS/$1" "$FX_A64_RT/$2"; }
# fx_a64_env <program>: the environment the last Wine start of that program got
fx_a64_env() { cat "$ROOT/a64-trace/$1.env"; }
fx_a64_has() { fx_a64_env "$1" | grep -qxF -- "$2"; }
# fx_a64_none <program> <regex of names>: it ran, and got none of them
fx_a64_none() { [ -s "$ROOT/a64-trace/$1.env" ] && ! fx_a64_env "$1" | grep -qE "^($2)="; }
# fx_a64_wrapper <server id> <mode>: wine-wrapper.sh starts Client.exe, with leftovers in its environment
fx_a64_wrapper() {
  rm -rf "$ROOT/a64-trace" "$LOGS/servers/$1" "$CACHES/shaders/$1/fex"
  mkdir "$ROOT/a64-trace"
  env "${FX_A64_STALE[@]}" /bin/bash "$ROOT/a64-res/wine-wrapper.sh" --env "$APP_SUP/servers/$1/runtime/env" --mode "$2" -- 'S:\Client.exe'
}

# fx_a64_pack: pack a stand-in Mach9 as the download the staged swg.sh expects, already in the cache.
# As in the real one, bin/wine and the loader are links to the app's executable, and Mullion's
# winemetal.so is a link to Wine's own.
fx_a64_pack() {
  local pkg="$ROOT/a64-pkg" app="$ROOT/a64-pkg/wine/wine.app/Contents" lib name
  lib="$app/SharedSupport/wine/lib/wine"
  mkdir -p "$app/MacOS" "$app/SharedSupport/wine/bin" "$lib/aarch64-unix" "$lib/aarch64-windows" "$lib/i386-windows" \
    "$lib/dxgi/dxmt/aarch64-unix" "$lib/dxgi/dxmt/aarch64-windows" "$lib/dxgi/dxmt/i386-windows" "$CACHES/downloads"
  cat >"$app/MacOS/wine" <<EOF
#!/bin/bash
mkdir -p "$ROOT/a64-trace"
name="\${1##*[/\\\\]}"
env | LC_ALL=C sort >"$ROOT/a64-trace/\$name.env"
[ "\$name" = wineboot ] || exit 0
echo "\$*" >"$ROOT/a64-trace/wineboot.args"
mkdir -p "\$WINEPREFIX/drive_c/windows/system32" "\$WINEPREFIX/drive_c/windows/syswow64" "\$WINEPREFIX/dosdevices"
printf 'WINE REGISTRY Version 2\n\n[Software\\\\\\\\Wine] 1700000000\n' >"\$WINEPREFIX/user.reg"
EOF
  printf '#!/bin/bash\nexit 0\n' >"$app/SharedSupport/wine/bin/wineserver"
  chmod 755 "$app/MacOS/wine" "$app/SharedSupport/wine/bin/wineserver"
  ln -s ../../../MacOS/wine "$app/SharedSupport/wine/bin/wine"
  ln -s ../../../../../MacOS/wine "$lib/aarch64-unix/wine"
  for name in ntdll.so winemac.so winemetal.so; do echo "mach9 $name" >"$lib/aarch64-unix/$name"; done
  for name in xtajit64.dll xtajit.dll; do echo "mach9 $name" >"$lib/aarch64-windows/$name"; done
  ln -s ../../../aarch64-unix/winemetal.so "$lib/dxgi/dxmt/aarch64-unix/winemetal.so"
  name="$(sed -n 's|^mach9_url=.*/||p' "$REPO/prebuilt.lock")"
  tar -cJf "$CACHES/downloads/$name" -C "$pkg" wine
  sed -e "s/^mach9_size=.*/mach9_size=$(wc -c <"$CACHES/downloads/$name" | tr -d ' ')/" \
    -e "s/^mach9_sha256=.*/mach9_sha256=$(sha256_file "$CACHES/downloads/$name")/" "$REPO/prebuilt.lock" >"$ROOT/a64-res/prebuilt.lock"
}

fx_arm64_engine() {
  local -x SWG_ON_MAC_ROOT="$ROOT/a64-root" SWG_ON_MAC_MACOS_VERSION="27.2" SWG_ON_MAC_ARM64_COMPONENTS="$ROOT/a64-components"
  local APP_SUP="$SWG_ON_MAC_ROOT/home/Library/Application Support/SWG on Mac"
  local CACHES="$SWG_ON_MAC_ROOT/home/Library/Caches/SWG on Mac"
  local LOGS="$SWG_ON_MAC_ROOT/home/Library/Logs/SWG on Mac"
  local eid="mach9-v0.8.1-arm64" old="cx-26.3.0-8-x86_64" res="$ROOT/a64-res" out id prefix f n ux gm fex envlog driver
  local FX_A64_RT="$APP_SUP/engines/mach9-v0.8.1-arm64/wine.app/Contents/SharedSupport/wine" FX_A64_STALE
  ux="$FX_A64_RT/lib/wine/aarch64-unix"
  FX_A64_STALE=(FEX_HARDWARE_TSO=0 FEX_APP_DATA_LOCATION="$ROOT/a64-inherited" WINE_COMPATDB=stale
    WINE_MAC_APP_NAME=stale WINE_MAC_APP_ICON=stale WINE_MAC_APP_BUNDLE=stale WINE_MAC_APP_BUNDLE_ID=stale
    WINE_MACDRV_MOUSE_SCALE=9 WINE_MAC_STEAM_OVERLAY=stale WINEDLLPATH=stale
    SWG_APP_NAME=stale SWG_APP_ICON=stale SWG_APP_BUNDLE=stale SWG_APP_BUNDLE_ID=stale)
  mkdir -p "$SWG_ON_MAC_ROOT" "$res"
  cp "$SWG_SH" "$REPO/src/wine-wrapper.sh" "$res/"
  cp "$REPO/prebuilt.lock" "$res/"
  echo "the app's icon" >"$res/AppIcon.icns"
  /bin/bash "$REPO/scripts/stage-components.sh" --standin "$SWG_ON_MAC_ARM64_COMPONENTS"
  plant_stub_d3dx9

  # The engine follows the macOS version, and its paths are known before it is there
  out="$(/bin/bash "$SWG_SH" status)"
  for f in "engine_id=$eid" engine_arch=aarch64 "engine_title=Mach9 v0.8.1 (ARM64EC + FEX)" "engine_bin_dir=$FX_A64_RT/bin" engine_ready=no; do
    check "macOS 27.2, before setup: $f" grep -qxF "$f" <<<"$out"
  done
  out="$(SWG_ON_MAC_MACOS_VERSION=26.4 /bin/bash "$SWG_SH" status)"
  for f in "engine_id=$old" engine_arch=x86_64 "engine_bin_dir=$APP_SUP/engines/$old/bin"; do
    check "macOS 26.4: $f" grep -qxF "$f" <<<"$out"
  done
  id="$(fx_a64_swg server-create --name "Early" --source installer --launcher Launcher.exe | sed -n 's/^id=//p' | head -1)"
  check "server-create before setup: runtime/env has the engine's path to come" \
    grep -qxF "SWG_ENGINE=\"$FX_A64_RT\"" "$APP_SUP/servers/$id/runtime/env"
  check "server-create doesn't install the engine" test ! -e "$APP_SUP/engines/$eid"
  fx_a64_swg server-remove "$id" --delete-game >/dev/null

  # Mach9's pins come only from prebuilt.lock, and only macOS 27 needs them
  mkdir -p "$ROOT/a64-nolock/res"
  cp "$SWG_SH" "$ROOT/a64-nolock/res/"
  refuses "no prebuilt.lock: refused" "prebuilt.lock is missing or invalid" /bin/bash "$ROOT/a64-nolock/res/swg.sh" status
  check "no prebuilt.lock: macOS 26 doesn't need it" \
    env SWG_ON_MAC_MACOS_VERSION=26.4 /bin/bash "$ROOT/a64-nolock/res/swg.sh" status >/dev/null
  sed '/^mach9_sha256=/d' "$REPO/prebuilt.lock" >"$ROOT/a64-nolock/res/prebuilt.lock"
  refuses "prebuilt.lock without mach9_sha256: refused" "prebuilt.lock is missing or invalid" /bin/bash "$ROOT/a64-nolock/res/swg.sh" status

  # Mach9 from its archive, with the ARM64 components over it
  fx_a64_pack
  fx_a64_swg setup-engine >/dev/null
  check "setup-engine: engine_ready=yes" grep -qx engine_ready=yes <<<"$(fx_a64_swg status)"
  check "setup-engine: the engine's stamp" grep -qx engine_arch=aarch64 "$APP_SUP/engines/$eid/.engine-stamp"
  check "Mullion's winemetal.so replaces the link" fx_a64_same mullion/aarch64-unix/winemetal.so lib/wine/dxgi/dxmt/aarch64-unix/winemetal.so
  check "Mach9's own winemetal.so isn't written through it" grep -qx "mach9 winemetal.so" "$ux/winemetal.so"
  while read -r f n; do
    check "overlay: $n" fx_a64_same "$f" "lib/wine/$n"
  done <<'EOF'
wine/ntdll/ntdll.so aarch64-unix/ntdll.so
wine/macdrv/winemac.so aarch64-unix/winemac.so
fex/aarch64-unix/libarm64ecfex.so aarch64-unix/libarm64ecfex.so
fex/aarch64-unix/libwow64fex.so aarch64-unix/libwow64fex.so
d9mt/aarch64-unix/d9mtmetal.so aarch64-unix/d9mtmetal.so
fex/aarch64-windows/libarm64ecfex.dll aarch64-windows/libarm64ecfex.dll
fex/aarch64-windows/libarm64ecfex.dll aarch64-windows/xtajit64.dll
fex/aarch64-windows/libwow64fex.dll aarch64-windows/libwow64fex.dll
fex/aarch64-windows/libwow64fex.dll aarch64-windows/xtajit.dll
d9mt/aarch64-windows/d9mtmetal.dll aarch64-windows/d9mtmetal.dll
mullion/aarch64-windows/d3d10core.dll dxgi/dxmt/aarch64-windows/d3d10core.dll
mullion/aarch64-windows/d3d11.dll dxgi/dxmt/aarch64-windows/d3d11.dll
mullion/aarch64-windows/d3d12.dll dxgi/dxmt/aarch64-windows/d3d12.dll
mullion/aarch64-windows/d3d12core.dll dxgi/dxmt/aarch64-windows/d3d12core.dll
mullion/aarch64-windows/dxgi.dll dxgi/dxmt/aarch64-windows/dxgi.dll
mullion/aarch64-windows/winemetal.dll dxgi/dxmt/aarch64-windows/winemetal.dll
mullion/i386-windows/d3d10core.dll dxgi/dxmt/i386-windows/d3d10core.dll
mullion/i386-windows/d3d11.dll dxgi/dxmt/i386-windows/d3d11.dll
mullion/i386-windows/dxgi.dll dxgi/dxmt/i386-windows/dxgi.dll
mullion/i386-windows/winemetal.dll dxgi/dxmt/i386-windows/winemetal.dll
EOF
  check_fail "d9mt's bridge and Mullion's differ" cmp -s "$ux/d9mtmetal.so" "$FX_A64_RT/lib/wine/dxgi/dxmt/aarch64-unix/winemetal.so"
  check "the overlaid .so files are executable" test -x "$ux/ntdll.so" -a -x "$ux/d9mtmetal.so"
  cp "$APP_SUP/engines/$eid/.overlay-stamp" "$ROOT/a64-stamp"
  echo corrupt >"$ux/ntdll.so"
  fx_a64_swg setup-engine >/dev/null
  check "another ntdll.so under a matching stamp: setup-engine repairs it" fx_a64_same wine/ntdll/ntdll.so lib/wine/aarch64-unix/ntdll.so
  check "another ntdll.so under a matching stamp: the stamp is as before" cmp -s "$ROOT/a64-stamp" "$APP_SUP/engines/$eid/.overlay-stamp"

  # A link to a file with the same content is replaced too: the next Mullion would be written through it
  cp "$SWG_ON_MAC_ARM64_COMPONENTS/mullion/aarch64-unix/winemetal.so" "$ux/winemetal.so"
  ln -sfn ../../../aarch64-unix/winemetal.so "$FX_A64_RT/lib/wine/dxgi/dxmt/aarch64-unix/winemetal.so"
  rm "$APP_SUP/engines/$eid/.overlay-stamp"
  fx_a64_swg setup-engine >/dev/null
  check "a winemetal.so link with Mullion's content is replaced" \
    fx_a64_same mullion/aarch64-unix/winemetal.so lib/wine/dxgi/dxmt/aarch64-unix/winemetal.so

  # The Game Mode bundle holds only an identity
  gm="$APP_SUP/gamemode/$eid/Star Wars Galaxies.app"
  check "Game Mode bundle: Info.plist" test -s "$gm/Contents/Info.plist"
  check "Game Mode bundle: Info.plist names no executable" lacks CFBundleExecutable "$gm/Contents/Info.plist"
  check "Game Mode bundle: the app's icon" cmp -s "$res/AppIcon.icns" "$gm/Contents/Resources/app.icns"
  check "Game Mode bundle: .source has mode=identity" grep -qx mode=identity "$gm/Contents/.source"
  check "Game Mode bundle: no loader and no ntdll.so" \
    test ! -e "$gm/Contents/MacOS" -a -z "$(find "$gm" -name SWGGame -o -name ntdll.so)"
  check "Game Mode bundle: gamemode_ready=yes" grep -qx gamemode_ready=yes <<<"$(fx_a64_swg status)"

  # A DirectX 9 server's prefix
  mkdir -p "$ROOT/a64-game"
  printf 'MZ' >"$ROOT/a64-game/Launcher.exe"
  id="$(env "${FX_A64_STALE[@]}" /bin/bash "$res/swg.sh" link-folder --path "$ROOT/a64-game" --name "Mach Nine" --driver d9mt | sed -n 's/^id=//p' | head -1)"
  prefix="$APP_SUP/servers/$id/prefix"
  fex="$CACHES/shaders/$id/fex"
  check "link-folder runs wineboot -u" grep -qx 'wineboot -u' "$ROOT/a64-trace/wineboot.args"
  check "wineboot: FEX_HARDWARE_TSO=1" fx_a64_has wineboot FEX_HARDWARE_TSO=1
  check "wineboot: the server's own FEX cache" fx_a64_has wineboot "FEX_APP_DATA_LOCATION=$fex"
  check "wineboot: Mach9's WINE_COMPATDB" fx_a64_has wineboot 'WINE_COMPATDB=exe=*;dxgi=wined3d'
  check "wineboot: no app identity" fx_a64_none wineboot 'WINE_MAC_[A-Z_]*|WINE_MACDRV_MOUSE_SCALE|SWG_APP_[A-Z_]*'
  check "system32 gets d9mt's ARM64EC d3d9.dll" \
    cmp -s "$SWG_ON_MAC_ARM64_COMPONENTS/d9mt/aarch64-windows/d3d9.dll" "$prefix/drive_c/windows/system32/d3d9.dll"
  check "syswow64 gets no d3d9.dll" test -d "$prefix/drive_c/windows/syswow64" -a ! -e "$prefix/drive_c/windows/syswow64/d3d9.dll"
  check "the prefix stamp names the engine" grep -qx "engine_id=$eid" "$prefix/.engine-stamp"
  check "the prefix stamp names its architecture" grep -qx engine_arch=aarch64 "$prefix/.engine-stamp"
  check "instance.json mirrors it" grep -qF '"engineArch": "aarch64"' "$APP_SUP/servers/$id/instance.json"
  echo builtin >"$prefix/drive_c/windows/syswow64/d3d9.dll"
  echo older >"$prefix/drive_c/windows/system32/d3d9.dll"
  fx_a64_swg launch "$id" >/dev/null
  check "launch updates the 64-bit d3d9.dll" \
    cmp -s "$SWG_ON_MAC_ARM64_COMPONENTS/d9mt/aarch64-windows/d3d9.dll" "$prefix/drive_c/windows/system32/d3d9.dll"
  check "launch keeps Wine's 32-bit d3d9.dll" grep -qx builtin "$prefix/drive_c/windows/syswow64/d3d9.dll"

  # wine-wrapper.sh
  envlog="$LOGS/servers/$id/effective-env.txt"
  # Speeds as plutil prints them, given to server-set and read back from instance.json
  local json="$APP_SUP/servers/$id/instance.json" want
  while read -r f want; do
    fx_a64_swg server-set "$id" mouse.mouseLookSpeed "$f" >/dev/null
    check "mouseLookSpeed $f: server-set saves $want" grep -qx " *\"mouseLookSpeed\": $want" "$json"
    sed "s/\"mouseLookSpeed\": .*/\"mouseLookSpeed\": $f/" "$json" >"$ROOT/a64-speed.json"
    cp "$ROOT/a64-speed.json" "$json"
    fx_a64_swg server-set "$id" graphics.vsync true >/dev/null
    check "mouseLookSpeed $f: a reload saves $want" grep -qx " *\"mouseLookSpeed\": $want" "$json"
    check "mouseLookSpeed $f: runtime/env has $want" grep -qx "SWG_MOUSE_SPEED=\"$want\"" "$APP_SUP/servers/$id/runtime/env"
    check "mouseLookSpeed $f: user.reg has $want" grep -qxF "\"RawMouseGameControllerScale\"=\"$want\"" "$prefix/user.reg"
  done <<'EOF'
1.000000 1.0
1.750000 1.75
2 2
10.000000 10.0
2.500000 2.5
EOF
  for driver in d9mt mullion; do
    fx_a64_swg server-set "$id" driver "$driver" >/dev/null
    fx_a64_swg server-set "$id" game.gameMode true >/dev/null
    fx_a64_wrapper "$id" game
    for f in FEX_HARDWARE_TSO=1 "FEX_APP_DATA_LOCATION=$fex" "WINE_MAC_APP_NAME=Star Wars Galaxies" "WINE_MAC_APP_BUNDLE=$gm" \
      WINE_MAC_APP_BUNDLE_ID=cz.jandrly.swgonmac.swg "WINE_MAC_APP_ICON=$gm/Contents/Resources/app.icns" WINE_MACDRV_MOUSE_SCALE=2.5; do
      check "$driver, game: ${f%%=*}" fx_a64_has Client.exe "$f"
    done
    check "$driver, game: the FEX cache folder is made" test -d "$fex"
    check "$driver, game: no x86_64 engine's variables" fx_a64_none Client.exe 'SWG_APP_[A-Z_]*|WINEDLLPATH'
    check "$driver, game: gamemode.log names the bundle" grep -qF "game mode: bundle=$gm (WINE_MAC_APP_BUNDLE)" "$LOGS/servers/$id/gamemode.log"
    check "$driver, game: effective-env.txt has FEX_HARDWARE_TSO" grep -qx FEX_HARDWARE_TSO=1 "$envlog"
    check "$driver, game: effective-env.txt has FEX_APP_DATA_LOCATION" grep -qxF "FEX_APP_DATA_LOCATION=$fex" "$envlog"
    if [ "$driver" = d9mt ]; then
      check "d9mt: WINE_COMPATDB" fx_a64_has Client.exe 'WINE_COMPATDB=exe=*;dxgi=wined3d;dll_overrides=d3d9=n,b;dll_overrides=d3dx9_31=n,b'
    else
      check "mullion: WINE_COMPATDB" grep -q '^WINE_COMPATDB=.*dxgi=dxmt' <<<"$(fx_a64_env Client.exe)"
      check "mullion: WINEDLLOVERRIDES" grep -q '^WINEDLLOVERRIDES=.*d3d12,d3d12core,dxgi,winemetal=b' <<<"$(fx_a64_env Client.exe)"
    fi

    fx_a64_wrapper "$id" installer
    check "$driver, installer: no app identity or mouse speed" fx_a64_none Client.exe 'WINE_MAC_[A-Z_]*|WINE_MACDRV_MOUSE_SCALE|SWG_APP_[A-Z_]*'
    check "$driver, installer: the server's own FEX cache" fx_a64_has Client.exe "FEX_APP_DATA_LOCATION=$fex"
    check "$driver, installer: no Game Mode" test ! -e "$LOGS/servers/$id/gamemode.log"

    fx_a64_swg server-set "$id" game.gameMode false >/dev/null
    fx_a64_wrapper "$id" game
    check "$driver, Game Mode off: WINE_MAC_APP_NAME" fx_a64_has Client.exe "WINE_MAC_APP_NAME=Star Wars Galaxies"
    check "$driver, Game Mode off: WINE_MAC_APP_ICON" fx_a64_has Client.exe "WINE_MAC_APP_ICON=$gm/Contents/Resources/app.icns"
    check "$driver, Game Mode off: no bundle" fx_a64_none Client.exe 'WINE_MAC_APP_BUNDLE|WINE_MAC_APP_BUNDLE_ID'
  done
  fx_a64_swg server-set "$id" mouse.rawMouseLook false >/dev/null
  fx_a64_wrapper "$id" game
  check "raw mouse-look off: no WINE_MACDRV_MOUSE_SCALE" fx_a64_none Client.exe WINE_MACDRV_MOUSE_SCALE
  fx_a64_swg server-remove "$id" >/dev/null

  # A server from macOS 26, after the update to macOS 27
  plant_stub_engine "$old"
  id="$(SWG_ON_MAC_MACOS_VERSION=26.4 fx_a64_swg server-create --name "Upgraded" --source installer --launcher Launcher.exe | sed -n 's/^id=//p' | head -1)"
  prefix="$APP_SUP/servers/$id/prefix"
  SWG_ON_MAC_MACOS_VERSION=26.4 fx_a64_swg launch "$id" >/dev/null
  check "macOS 26 prefix: from the x86_64 engine" test "$(grep -cxE "engine_id=$old|engine_arch=x86_64" "$prefix/.engine-stamp")" = 2
  echo kept >"$prefix/sentinel"
  echo kept >"$APP_SUP/servers/$id/game/user.cfg"
  check "macOS 27: prefix_state=engine-mismatch" grep -qx prefix_state=engine-mismatch <<<"$(fx_a64_swg server-inspect "$id")"
  refuses "macOS 27: launch refuses to delete the prefix and names reset-prefix" \
    "Refusing automatic deletion; run 'reset-prefix $id --confirm'" /bin/bash "$res/swg.sh" launch "$id"
  check "macOS 27: the refused launch keeps the prefix" test -f "$prefix/sentinel"
  fx_a64_swg reset-prefix "$id" --confirm >/dev/null
  check "macOS 27: reset-prefix makes one for Mach9" grep -qx prefix_state=ready <<<"$(fx_a64_swg server-inspect "$id")"
  check "macOS 27: the old prefix is gone, the game folder stays" \
    test ! -e "$prefix/sentinel" -a -f "$APP_SUP/servers/$id/game/user.cfg"
  fx_a64_swg server-remove "$id" --delete-game >/dev/null
}

# --- Group 15: protocol-and-self
fx_dry() { SWG_ON_MAC_DRY_RUN=1 /bin/bash "$SWG_SH" "$@" >/dev/null; }
fx_tree() { (cd "$SWG_ON_MAC_ROOT" && find . -exec ls -ld {} + | LC_ALL=C sort); }
fx_protocol_and_self() {
  local out id before
  plant_stub_engine
  refuses "unknown command is refused" "Unknown command: unknown-command" /bin/bash "$SWG_SH" unknown-command
  out="$(SWG_ON_MAC_DRY_RUN=1 /bin/bash "$SWG_SH" server-create --name "Dry Run Server" --source installer)"
  check "dry-run server-create emits @done" grep -q '^@done ' <<<"$out"
  check "dry-run server-create writes no files" test ! -d "$APP_SUP/servers/dry-run-server"

  id="$(/bin/bash "$SWG_SH" server-create --name "Kept" --source installer | sed -n 's/^id=//p' | head -1)"
  mkdir -p "$APP_SUP/servers/$id/prefix/drive_c/Mine" "$ROOT/dry-game"
  printf 'MZ' >"$ROOT/Setup.exe"
  before="$(fx_tree)"
  check "dry-run run-installer succeeds" fx_dry run-installer --installer "$ROOT/Setup.exe" --name "New"
  check "dry-run link-folder succeeds" fx_dry link-folder --path "$ROOT/dry-game"
  check "dry-run reset-prefix succeeds" fx_dry reset-prefix "$id" --confirm --preserve-drive-c
  check "dry-run server-remove succeeds" fx_dry server-remove "$id" --delete-game
  check "dry runs change nothing" test "$(fx_tree)" = "$before"
  /bin/bash "$SWG_SH" server-remove "$id" --delete-game >/dev/null
}

# --- Group 16: swgl-migration (a stand-in SWGL on Mac install in a sandbox of its own)
FX_MG_ID=""
fx_mg_plant() {
  rm -rf "$FX_MG_SWGL"
  mkdir -p "$FX_MG_GAME/sub dir" "$FX_MG_SWGL/Prefix"
  printf 'MZlauncher' >"$FX_MG_GAME/SWGLegendsLauncher.exe"
  printf 'MZsetup' >"$FX_MG_GAME/SwgClientSetup_r.exe"
  printf 'MZclient' >"$FX_MG_GAME/SwgClient_r.exe"
  printf 'screenWidth=3024\n' >"$FX_MG_GAME/options.cfg"
  printf 'hidden' >"$FX_MG_GAME/.patch-state"
  printf 'tre' >"$FX_MG_GAME/sub dir/bottom one.tre"
  printf '#!/bin/sh\n' >"$FX_MG_GAME/tool.sh"
  chmod 755 "$FX_MG_GAME/tool.sh"
  chmod 600 "$FX_MG_GAME/.patch-state"
}
# fx_mg_migrate: OUT is its output, FX_MG_ID the new server
fx_mg_migrate() {
  local rc=0
  OUT="$(trap - ERR; /bin/bash "$SWG_SH" migrate-swgl 2>&1)" || rc=$?
  FX_MG_ID="$(sed -n 's/^id=//p' <<<"$OUT")"
  return "$rc"
}
# fx_mg_mac: as on macOS, with the stand-ins for cp, df and du
fx_mg_mac() {
  : >"$ROOT/mg-cp.log"
  PATH="$ROOT/mg-bin:$MAC_PATH" fx_mg_migrate
}
# fx_mg_refused <what> <text>: like refuses, for fx_mg_mac, and nothing of the new server is left
fx_mg_refused() {
  local rc=0
  fx_mg_mac || rc=$?
  check "$1: refused" test "$rc" -ne 0
  check "$1: says why" grep -q "^@error .*$2" <<<"$OUT"
  check "$1: no server folder left" fx_mg_no_servers
}
fx_mg_no_servers() { [ -z "$(find "$APP_SUP/servers" -mindepth 1 2>/dev/null)" ]; }
fx_mg_remove() { /bin/bash "$SWG_SH" server-remove "$FX_MG_ID" --delete-game >/dev/null; }
# fx_mg_settings <printf format of settings.conf> [retina= of .swgl-applied]
fx_mg_settings() {
  # shellcheck disable=SC2059 # the callers write line endings in the format
  printf "$1" >"$FX_MG_SWGL/settings.conf"
  rm -f "$FX_MG_SWGL/Prefix/.swgl-applied"
  [ $# -lt 2 ] || printf 'retina=%s baseline=d9mt-1 mouse=1\n' "$2" >"$FX_MG_SWGL/Prefix/.swgl-applied"
}
# fx_mg_has <key=value...>: the migrated server's server-inspect has each line
fx_mg_has() {
  local insp line
  insp="$(/bin/bash "$SWG_SH" server-inspect "$FX_MG_ID")"
  for line in "$@"; do
    grep -qxF -- "$line" <<<"$insp" || { echo "  no $line" >&2; return 1; }
  done
}
# fx_mg_status <detected> <game path> <has settings>
fx_mg_status() {
  [ "$(/bin/bash "$SWG_SH" status | grep '^swgl_')" = "swgl_detected=$1
swgl_game_path=$2
swgl_has_settings=$3" ]
}
# fx_mg_files <dir>: each file's mode, checksum and path
fx_mg_files() {
  (cd "$1" && find . -type f -exec ls -ld {} + | awk '{ print $1, $5 }' | LC_ALL=C sort &&
    find . -type f -exec cksum {} + | LC_ALL=C sort)
}
# Everything of SWGL on Mac's, with times, owners and links
fx_mg_source() {
  (cd "$SWG_ON_MAC_ROOT/home/Library" && find "Application Support/SWGLonMac" Caches/SWGLonMac -exec ls -ldn {} + | LC_ALL=C sort)
  fx_mg_files "$FX_MG_SWGL"
}

fx_swgl_migration() {
  local -x SWG_ON_MAC_ROOT="$ROOT/mg-root"
  local -x FX_DF_GAME="/dev/disk3s5" FX_DF_SERVERS="/dev/disk3s5" FX_DF_FREE=99999999 FX_DU_KB="" FX_CP_CLONE_FAILS=""
  local lib="$SWG_ON_MAC_ROOT/home/Library"
  local APP_SUP="$lib/Application Support/SWG on Mac" CACHES="$lib/Caches/SWG on Mac" LOGS="$lib/Logs/SWG on Mac"
  local FX_MG_SWGL="$lib/Application Support/SWGLonMac"
  local FX_MG_GAME="$FX_MG_SWGL/Game"
  local MAC_PATH before game id wine free value zip_path z secret pwned="$ROOT/mg-pwned"
  mkdir -p "$SWG_ON_MAC_ROOT" "$ROOT/mg-bin" "$ROOT/mg-outside"
  plant_mac_bin
  plant_stub_engine
  plant_stub_d3dx9

  cat >"$ROOT/mg-bin/df" <<'EOF'
#!/bin/bash
case "$2" in */SWGLonMac/*) dev=$FX_DF_GAME ;; *) dev=$FX_DF_SERVERS ;; esac
[ -n "$dev" ] || exit 1
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "$dev 99999999 1 $FX_DF_FREE 1% /"
EOF
  printf '#!/bin/bash\n[ -n "$FX_DU_KB" ] || exec /usr/bin/du "$@"\nprintf "%%s\\t%%s\\n" "$FX_DU_KB" "$2"\n' >"$ROOT/mg-bin/du"
  # A clone that fails leaves a part of the files behind
  cat >"$ROOT/mg-bin/cp" <<EOF
#!/bin/bash
echo "\$*" >>"$ROOT/mg-cp.log"
if [ "\$1" = -c ]; then
  shift
  if [ -n "\$FX_CP_CLONE_FAILS" ]; then
    for dst in "\$@"; do :; done
    echo partial >"\$dst/partial-clone"
    exit 1
  fi
fi
exec /bin/cp "\$@"
EOF
  chmod 755 "$ROOT/mg-bin/df" "$ROOT/mg-bin/du" "$ROOT/mg-bin/cp"

  # Detection and dismissal
  check "status: no SWGLonMac" fx_mg_status no "" no
  refuses "migrate-swgl without SWGLonMac" "No readable SWGL on Mac game folder" /bin/bash "$SWG_SH" migrate-swgl
  mkdir -p "$FX_MG_GAME"
  printf 'tre' >"$FX_MG_GAME/bottom.tre"
  check "status: a Game folder without an .exe" fx_mg_status no "" no
  fx_mg_plant
  check "status: a game without settings.conf" fx_mg_status yes "$FX_MG_GAME" no
  fx_mg_settings 'RETINA=on\n'
  check "status: a game with settings.conf" fx_mg_status yes "$FX_MG_GAME" yes
  printf '{ "schemaVersion": 1, "checkForUpdates": false }\n' >"$APP_SUP/app.json"
  check "status: an app.json from before the migration loads" fx_mg_status yes "$FX_MG_GAME" yes
  refuses "app-set swglMigrationDismissed maybe" "swglMigrationDismissed must be true or false" \
    /bin/bash "$SWG_SH" app-set swglMigrationDismissed maybe
  /bin/bash "$SWG_SH" app-set swglMigrationDismissed true >/dev/null
  check "status: dismissed" fx_mg_status no "" no
  check "dismissing keeps the other app settings" grep -q '"checkForUpdates": false' "$APP_SUP/app.json"
  /bin/bash "$SWG_SH" app-set swglMigrationDismissed false >/dev/null
  check "status: dismissal taken back" fx_mg_status yes "$FX_MG_GAME" yes
  FX_MG_ID="$(/bin/bash "$SWG_SH" link-folder --path "$FX_MG_GAME" | sed -n 's/^id=//p')"
  check "status: linked to the same folder" fx_mg_status no "" no
  check "link-folder takes SwgClient_r.exe, not SwgClientSetup_r.exe" \
    fx_mg_has direct_client_executable=SwgClient_r.exe launcher_executable=SWGLegendsLauncher.exe
  /bin/bash "$SWG_SH" server-remove "$FX_MG_ID" >/dev/null
  check "status: the linked server is removed" fx_mg_status yes "$FX_MG_GAME" yes

  # The source stays as it is, and links can't lead out of the copy
  ln -s "sub dir/bottom one.tre" "$FX_MG_GAME/inner-link"
  ln -s ../Prefix "$FX_MG_GAME/outer-link"
  ln -s "$ROOT/mg-outside" "$FX_MG_GAME/sub dir/outer-link"
  ln -s "$FX_MG_GAME/options.cfg" "$FX_MG_GAME/original-link"
  mkdir -p "$lib/Caches/SWGLonMac/d3dx9"
  mv "$CACHES/downloads/d3dx9/d3dx9_31.dll" "$lib/Caches/SWGLonMac/d3dx9/"
  before="$(fx_mg_source)"

  value="$(fx_tree)"
  check "dry run succeeds" fx_dry migrate-swgl
  check "dry run writes nothing" test "$(fx_tree)" = "$value"

  check "migrate-swgl succeeds" fx_mg_migrate
  game="$APP_SUP/servers/$FX_MG_ID/game"
  check "migrate-swgl: id and @done" test "$FX_MG_ID" = swg-legends -a "$(grep -c '^@done ' <<<"$OUT")" = 1
  check "migrate-swgl: SWGL on Mac's folders are as before" test "$(fx_mg_source)" = "$before"
  check "migrate-swgl: the copy has the same files, dotfiles and modes" test "$(fx_mg_files "$game")" = "$(fx_mg_files "$FX_MG_GAME")"
  check_fail "migrate-swgl: the copy is independent" test "$game/options.cfg" -ef "$FX_MG_GAME/options.cfg"
  check "migrate-swgl: a relative link inside the game folder stays" test "$(readlink "$game/inner-link")" = "sub dir/bottom one.tre"
  for value in outer-link "sub dir/outer-link" original-link; do
    check "migrate-swgl: $value is left out" test ! -e "$game/$value" -a ! -L "$game/$value"
    check "migrate-swgl: $value gets a warning" grep -qF "@warn Left out $value:" <<<"$OUT"
  done
  check "migrate-swgl: takes SwgClient_r.exe, not SwgClientSetup_r.exe" fx_mg_has source=installer driver=d9mt \
    direct_client_executable=SwgClient_r.exe direct_client_enabled=false launcher_executable=SWGLegendsLauncher.exe \
    d9mt_videoMemoryProfile=unlimited prefix_state=ready
  check "migrate-swgl: SWGL on Mac's d3dx9_31.dll is reused" \
    cmp -s "$lib/Caches/SWGLonMac/d3dx9/d3dx9_31.dll" "$APP_SUP/servers/$FX_MG_ID/prefix/drive_c/windows/system32/d3dx9_31.dll"
  check "migrate-swgl: nothing is downloaded" test ! -s "$ROOT/started.txt"
  check "migrate-swgl: the server is active" grep -q '"activeServerId": "swg-legends"' "$APP_SUP/app.json"
  check "migrate-swgl: dismisses the offer" grep -q '"swglMigrationDismissed": true' "$APP_SUP/app.json"
  check "migrate-swgl: status no longer offers it" fx_mg_status no "" no

  # The Java launcher's logs go through the collector's redaction
  id="$FX_MG_ID"
  printf 'username=secondpilot\n' >"$game/launchersettings.ini"
  mkdir -p "$LOGS/servers/$id"
  cat >"$LOGS/servers/$id/launcher.log" <<'EOF'
launcher started
signed in as secondpilot from /Users/testalice/Games, mail pilot@example.com
request: {"password": "Launcher Secret 1"} token=LauncherToken2
username=thirdpilot
EOF
  cat >"$LOGS/servers/$id/wine-shim.log" <<'EOF'
wine-wrapper: started
login secondpilot password=ShimSecret3 mail shim@example.com /Users/testalice/x
EOF
  mkdir "$ROOT/mg-zip"
  zip_path="$(SWG_COLLECT_USER=testalice SWG_COLLECT_FULLNAME="Alice Example" SWG_COLLECT_HOSTNAMES=Alices-Mac \
    /bin/bash "$COLLECT_SH" "$ROOT/mg-zip")"
  unzip -q "$zip_path" -d "$ROOT/mg-zip/out"
  z="$(echo "$ROOT/mg-zip/out"/*)/servers/$id/logs"
  check "collect-logs: launcher.log" grep -qx 'signed in as ACCOUNT from /Users/USER/Games, mail EMAIL' "$z/launcher.log"
  check "collect-logs: wine-shim.log" grep -qx 'login ACCOUNT password=REDACTED mail EMAIL /Users/USER/x' "$z/wine-shim.log"
  for secret in secondpilot thirdpilot testalice example.com "Launcher Secret 1" LauncherToken2 ShimSecret3; do
    check "collect-logs: no '$secret' in the zip" lacks -r -i -F -- "$secret" "$ROOT/mg-zip/out"
  done
  check "collect-logs: the leak check leaves nothing out" test -z "$(find "$ROOT/mg-zip/out" -name left-out.txt)"
  fx_mg_remove

  # settings.conf is read as text
  rm "$FX_MG_GAME/outer-link" "$FX_MG_GAME/sub dir/outer-link" "$FX_MG_GAME/original-link"
  fx_mg_settings '# RETINA=on\r\n\r\nRETINA=off\r\nFPS_HUD=on\r\nGAME_MODE=off\r\nDEBUG=on\r\nD3D9=wined3d\r\nMOUSE_SPEED=1.75'
  fx_mg_migrate
  check "settings: CRLF, comments and no newline at the end" \
    fx_mg_has retinaMode=false metalHud=true gameMode=false debugLogging=true driver=d9mt mouseLookSpeed=1.75
  check "settings: wined3d gets a warning" grep -q '^@warn .*wined3d.*d9mt' <<<"$OUT"
  fx_mg_remove
  fx_mg_settings 'RETINA=off\nRETINA=on\nFPS_HUD=on\nFPS_HUD=off\nGAME_MODE=off\nGAME_MODE=on\nDEBUG=on\nDEBUG=off\nD3D9=d9mt\nMOUSE_SPEED=2.500000\n' on
  fx_mg_migrate
  check "settings: LF, the last value counts, 2.500000 is 2.5" \
    fx_mg_has retinaMode=true metalHud=false gameMode=true debugLogging=false mouseLookSpeed=2.5
  check "settings: nothing to warn about" lacks '^@warn .*SWGL on Mac' <<<"$OUT"
  fx_mg_remove

  fx_mg_settings 'MOUSE_SPEED=99\n'
  fx_mg_migrate
  check "settings: an invalid mouse speed stays 1.0" fx_mg_has mouseLookSpeed=1.0
  check "settings: an invalid mouse speed gets a warning" grep -q '^@warn .*mouse-look speed is not valid.*1\.0' <<<"$OUT"
  fx_mg_remove

  fx_mg_settings "RETINA=\$(touch $pwned)\nFPS_HUD=\`touch $pwned\`\nMOUSE_SPEED=\$(touch $pwned)\nGAME_MODE=off; touch $pwned\ntouch $pwned\n"
  fx_mg_migrate
  check "settings: shell code doesn't run" test ! -e "$pwned"
  check "settings: shell code is no value" fx_mg_has retinaMode=true metalHud=false gameMode=true mouseLookSpeed=1.0
  fx_mg_remove
  /bin/bash "$FX_MG_SWGL/settings.conf" 2>/dev/null
  check "settings: control: as a script it would run" test -e "$pwned"

  while read -r value free; do
    fx_mg_settings "RETINA=$value\n" "$free"
    fx_mg_migrate
    check "settings: RETINA=$value after retina=$free: a warning" grep -q '^@warn .*Retina setting had a pending change' <<<"$OUT"
    check "settings: RETINA=$value after retina=$free: options.cfg is as it was" \
      cmp -s "$FX_MG_GAME/options.cfg" "$APP_SUP/servers/$FX_MG_ID/game/options.cfg"
    fx_mg_remove
  done <<'EOF'
off on
on off
EOF
  rm "$FX_MG_SWGL/settings.conf" "$FX_MG_SWGL/Prefix/.swgl-applied"

  # The clone, and the copy when there is none. FX_DF_FREE is in KiB.
  FX_DF_FREE=1
  check "clone: succeeds, whatever space is free" fx_mg_mac
  check "clone: made with cp -c, no second copy" test "$(grep -c -- "-R -P .*SWGLonMac/Game/\." "$ROOT/mg-cp.log")" = 1 -a \
    "$(grep -c -- "^-c -R -P .*SWGLonMac/Game/\." "$ROOT/mg-cp.log")" = 1
  check "clone: has the files" test "$(fx_mg_files "$APP_SUP/servers/$FX_MG_ID/game")" = "$(fx_mg_files "$FX_MG_GAME")"
  fx_mg_remove
  FX_CP_CLONE_FAILS=1
  fx_mg_refused "a failed clone and a full disk" "Not enough free disk space"
  FX_DF_FREE=99999999
  check "a failed clone: copied instead" fx_mg_mac
  check "a failed clone: the copy has the files and nothing of the clone" \
    test "$(fx_mg_files "$APP_SUP/servers/$FX_MG_ID/game")" = "$(fx_mg_files "$FX_MG_GAME")"
  fx_mg_remove
  FX_CP_CLONE_FAILS=""

  FX_DF_SERVERS="/dev/disk 9"
  FX_DU_KB=4194304   # 4 GiB, and 1 GiB has to stay free
  FX_DF_FREE=5242879
  fx_mg_refused "another volume, 1 KiB short" "(5 GB needed, 4 GB free)"
  check "another volume: no clone is tried" lacks '^-c' "$ROOT/mg-cp.log"
  FX_DF_FREE=5242880
  check "another volume, just enough space: copied" fx_mg_mac
  fx_mg_remove
  FX_DU_KB=""
  FX_DF_FREE="-"
  fx_mg_refused "df without a number" "Could not check the free disk space"
  FX_DF_GAME="" FX_DF_SERVERS=""
  fx_mg_refused "df without output" "Could not check the free disk space"
  check "df without output: no clone is tried" lacks '^-c' "$ROOT/mg-cp.log"

  # A failure after the copy removes it too
  wine="$APP_SUP/engines/cx-26.3.0-8-x86_64/bin/wine"
  mv "$wine" "$ROOT/mg-wine"
  printf '#!/bin/bash\nexit 1\n' >"$wine"
  chmod 755 "$wine"
  refuses "wineboot fails" "Wine could not initialize prefix" /bin/bash "$SWG_SH" migrate-swgl
  check "wineboot fails: no server folder left" fx_mg_no_servers
  mv "$ROOT/mg-wine" "$wine"

  # Another d3dx9_31.dll in SWGL on Mac's cache is no substitute for the download
  rm "$CACHES/downloads/d3dx9/d3dx9_31.dll"
  echo another >"$lib/Caches/SWGLonMac/d3dx9/d3dx9_31.dll"
  mkdir "$ROOT/mg-no-net"
  printf '#!/bin/bash\nexit 6\n' >"$ROOT/mg-no-net/curl"
  chmod 755 "$ROOT/mg-no-net/curl"
  refuses "an unverified d3dx9_31.dll isn't reused" "Could not download and verify d3dx9_31.dll" \
    env PATH="$ROOT/mg-no-net:$PATH" /bin/bash "$SWG_SH" migrate-swgl
  check "an unverified d3dx9_31.dll: no server folder left" fx_mg_no_servers
}

# --- Group 17: jar-launcher
# fx_jl_swg <swg.sh args>: with the stub java
fx_jl_swg() { SWG_ON_MAC_JRE_HOME="$ROOT/jl-java" /bin/bash "$SWG_SH" "$@"; }
# fx_jl_exe <.exe> <printf format of its manifest>: a real JAR behind a start that isn't one
fx_jl_exe() {
  rm -rf "$ROOT/jl-jar"
  mkdir -p "$ROOT/jl-jar/META-INF" "$ROOT/jl-jar/launcher"
  # shellcheck disable=SC2059 # the callers write line endings in the format
  printf "$2" >"$ROOT/jl-jar/META-INF/MANIFEST.MF"
  printf 'class' >"$ROOT/jl-jar/launcher/Main.class"
  (cd "$ROOT/jl-jar" && zip -q -r launcher.jar META-INF launcher)
  { printf 'MZ%0510d' 0; cat "$ROOT/jl-jar/launcher.jar"; } >"$1"
}
# fx_jl_wine <what> <program> [launch args]: the server starts it in Wine, and no Java
fx_jl_wine() {
  local what=$1 program=$2
  shift 2
  : >"$ROOT/jl-java.log"
  rm -f "$LOGS/servers/$FX_JL_ID/effective-env.txt"
  fx_jl_swg launch "$FX_JL_ID" ${1+"$@"} >/dev/null
  check "$what: Wine runs it" grep -qx "target=$program" "$LOGS/servers/$FX_JL_ID/effective-env.txt"
  check "$what: Java doesn't" test ! -s "$ROOT/jl-java.log"
}
# fx_jl_shim <mode> <args...>: the wine shim runs them in that mode and prints nothing
fx_jl_shim() {
  local mode=$1 out logs="$LOGS/servers/$FX_JL_ID"
  shift
  rm -f "$logs/effective-env.txt"
  : >"$ROOT/stub-wine-trace.log"
  out="$("$FX_JL_BIN/wine" "$@" 2>&1)" && [ -z "$out" ] &&
    grep -qx "mode=$mode" "$logs/effective-env.txt" &&
    grep -qF "ARGS=$*" "$ROOT/stub-wine-trace.log"
}
# fx_jl_resumes <first bytes already there> <archive> <.part file> <swg.sh args>: whether curl went on
# after them ("resume") or started again ("anew")
fx_jl_resumes() {
  local want=$1 from=$2 part=$3 have
  shift 3
  mkdir -p "${part%/*}"
  rm -f "${part%.part}"
  head -c 20 "$from" >"$part"
  : >"$ROOT/jl-curl.log"
  OUT="$(trap - ERR; PATH="$ROOT/jl-bin:$PATH" /bin/bash "$ROOT/jl-res/swg.sh" "$@" 2>&1)" || true
  have=20
  [ "$want" = resume ] || have=0
  [ "$(cat "$ROOT/jl-curl.log")" = "$have" ] && cmp -s "$FX_JL_DOWNLOAD" "${part%.part}" && [ ! -e "$part" ]
}

fx_jar_launcher() {
  local -x SWG_ON_MAC_ROOT="$ROOT/jl-root" FX_JL_DOWNLOAD=""
  local lib="$SWG_ON_MAC_ROOT/home/Library"
  local APP_SUP="$lib/Application Support/SWG on Mac" CACHES="$lib/Caches/SWG on Mac" LOGS="$lib/Logs/SWG on Mac"
  local game="$ROOT/jl-game" exe="$ROOT/jl-game/SWGLegendsLauncher.exe" res="$ROOT/jl-res"
  local FX_JL_ID FX_JL_BIN out before n jre gz xz name
  mkdir -p "$SWG_ON_MAC_ROOT" "$game" "$ROOT/jl-java/bin" "$ROOT/jl-bin" "$res"
  plant_stub_engine
  plant_stub_d3dx9
  # With jl-restart there, it does what the launcher does after updating itself
  cat >"$ROOT/jl-java/bin/java" <<EOF
#!/bin/bash
log="$ROOT/jl-java.log"
{
  echo "start"
  echo "cwd=\$PWD"
  echo "home=\$HOME"
  echo "path=\$PATH"
  for a in "\$@"; do echo "arg=\$a"; done
} >>"\$log"
echo "java output"
if [ -e "$ROOT/jl-restart" ]; then
  rm "$ROOT/jl-restart"
  SWGLegendsLauncher.exe
  sleep 3
fi
echo "end" >>"\$log"
EOF
  chmod 755 "$ROOT/jl-java/bin/java"

  # The manifest wraps the class name, as Java does after 72 bytes
  fx_jl_exe "$exe" 'Manifest-Version: 1.0\r\nMain-Class: launc\r\n her.Main\r\nCreated-By: fixture\r\n\r\nName: other\r\nMain-Class: other.Main\r\n'
  cp "$exe" "$game/SwgClient_r.exe"
  FX_JL_ID="$(fx_jl_swg link-folder --path "$game" --name "SWG Legends" | sed -n 's/^id=//p')"
  FX_JL_BIN="$APP_SUP/servers/$FX_JL_ID/runtime/bin"

  before="$(fx_tree)"
  out="$(SWG_ON_MAC_DRY_RUN=1 fx_jl_swg launch "$FX_JL_ID")"
  check "dry run: names java and the class" grep -q "^\[dry-run\] $ROOT/jl-java/bin/java .* launcher\.Main$" <<<"$out"
  check "dry run: writes nothing" test "$(fx_tree)" = "$before" -a ! -e "$ROOT/jl-java.log"

  : >"$ROOT/stub-wine-trace.log"
  out="$(fx_jl_swg launch "$FX_JL_ID")"
  check "JAR in an .exe: java's arguments" test "$(grep '^arg=' "$ROOT/jl-java.log")" = "arg=-Xdock:name=SWG Legends
arg=-Xdock:icon=$REPO/src/AppIcon.icns
arg=-Dfile.encoding=UTF-8
arg=-Duser.home=$SWG_ON_MAC_ROOT/home
arg=-cp
arg=$exe
arg=launcher.Main"
  check "JAR in an .exe: PATH starts with the shims" grep -q "^path=$FX_JL_BIN:" "$ROOT/jl-java.log"
  check "JAR in an .exe: HOME is the sandbox's" grep -qxF "home=$SWG_ON_MAC_ROOT/home" "$ROOT/jl-java.log"
  check "JAR in an .exe: runs in the launcher's folder" grep -qxF "cwd=$game" "$ROOT/jl-java.log"
  check "JAR in an .exe: Wine doesn't run it" lacks 'ARGS=.*Launcher' "$ROOT/stub-wine-trace.log"
  check "JAR in an .exe: java's output goes to launcher.log" grep -qx "java output" "$LOGS/servers/$FX_JL_ID/launcher.log"
  check "JAR in an .exe: and not to the app" lacks "java output" <<<"$out"

  # The shims
  check "wine shim: SwgClient_r.exe is the game" fx_jl_shim game SwgClient_r.exe -- -s "ClientGame a=b c"
  check "wine shim: S:\\SWGClient_r.exe is the game" fx_jl_shim game 'S:\SWGClient_r.exe'
  check "wine shim: a client with a macOS path is the game" fx_jl_shim game "$game/SwgClient_r.exe"
  check "wine shim: SwgClientSetup_r.exe isn't" fx_jl_shim launcher SwgClientSetup_r.exe
  check "wine shim: another program isn't" fx_jl_shim launcher 'S:\SwgClient_r\Other.exe'
  mv "$APP_SUP/servers/$FX_JL_ID/runtime/env" "$ROOT/jl-env"
  n=0
  out="$(trap - ERR; "$FX_JL_BIN/wine" SwgClient_r.exe 2>&1)" || n=$?
  check "wine shim: an error keeps its exit status and prints nothing" test "$n" -ne 0 -a -z "$out"
  check "wine shim: the error is in wine-shim.log" grep -q '^wine-wrapper: missing env file' "$LOGS/servers/$FX_JL_ID/wine-shim.log"
  mv "$ROOT/jl-env" "$APP_SUP/servers/$FX_JL_ID/runtime/env"

  : >"$ROOT/jl-java.log"
  : >"$ROOT/jl-restart"
  fx_jl_swg launch "$FX_JL_ID" >/dev/null
  n=0
  while [ "$(grep -c '^end$' "$ROOT/jl-java.log")" -lt 2 ] && [ "$n" -lt 150 ]; do
    sleep 0.2
    n=$((n + 1))
  done
  check "restart shim: the launcher opens again, after the first one ended" \
    test "$(grep -xE 'start|end' "$ROOT/jl-java.log" | tr '\n' ' ')" = "start end start end "
  check "restart shim: as the same launcher" test "$(grep -cxF "arg=$exe" "$ROOT/jl-java.log")" = 2

  # Not for Java
  fx_jl_wine "launch --direct" SwgClient_r.exe --direct
  mkdir -p "$game/lib/jre"
  fx_jl_wine "a launcher with its own lib/jre" SWGLegendsLauncher.exe
  rm -r "${game:?}/lib"
  fx_jl_exe "$exe" 'Manifest-Version: 1.0\r\nMain-Class: launcher.Main; rm -rf /\r\n\r\n'
  fx_jl_wine "a Main-Class that is no class name" SWGLegendsLauncher.exe
  fx_jl_exe "$exe" 'Manifest-Version: 1.0\r\n\r\nName: other\r\nMain-Class: other.Main\r\n'
  fx_jl_wine "a Main-Class outside the main section" SWGLegendsLauncher.exe
  printf 'MZlauncher' >"$exe"
  fx_jl_wine "an .exe without a JAR" SWGLegendsLauncher.exe
  fx_jl_exe "$exe" 'Main-Class: launcher.Main\n'

  # Downloads: this swg.sh expects small archives, and curl continues after what is there
  cat >"$ROOT/jl-bin/curl" <<EOF
#!/bin/bash
while [ \$# -gt 1 ]; do
  [ "\$1" != -o ] || out=\$2
  shift
done
have=0
[ ! -f "\$out" ] || have=\$((\$(wc -c <"\$out")))
echo "\$have" >>"$ROOT/jl-curl.log"
tail -c +\$((have + 1)) "\$FX_JL_DOWNLOAD" >>"\$out"
EOF
  chmod 755 "$ROOT/jl-bin/curl"
  jre="$ROOT/jl-pkg/zulu/Contents/Home"
  mkdir -p "$jre" "$ROOT/jl-pkg/wine/wine.app"
  cp -R "$ROOT/jl-java/bin" "$jre/"
  gz="$ROOT/jl-pkg/java.tar.gz"
  xz="$ROOT/jl-pkg/wine.tar.xz"
  tar -czf "$gz" -C "$ROOT/jl-pkg" zulu
  tar -cJf "$xz" -C "$ROOT/jl-pkg" wine
  printf '<html>a page of some proxy server</html>' >"$ROOT/jl-pkg/junk"
  cp "$REPO/src/wine-wrapper.sh" "$res/"
  sed -e "s/^JRE8_SIZE=.*/JRE8_SIZE=$(($(wc -c <"$gz")))/" -e "s/^JRE8_SHA256=.*/JRE8_SHA256=\"$(sha256_file "$gz")\"/" "$SWG_SH" >"$res/swg.sh"
  sed -e "s/^mach9_size=.*/mach9_size=$(($(wc -c <"$xz")))/" -e "s/^mach9_sha256=.*/mach9_sha256=$(sha256_file "$xz")/" \
    "$REPO/prebuilt.lock" >"$res/prebuilt.lock"

  jre="$APP_SUP/engines/$(sed -n 's/^JRE8_ID="\(.*\)"$/\1/p' "$SWG_SH")"
  name="$CACHES/downloads/$(sed -n 's|^JRE8_URL=.*/\(.*\)"$|\1|p' "$SWG_SH").part"
  FX_JL_DOWNLOAD="$gz"
  : >"$ROOT/jl-java.log"
  check ".tar.gz: a partial download goes on" fx_jl_resumes resume "$gz" "$name" launch "$FX_JL_ID"
  check ".tar.gz: the downloaded Java runs the launcher" grep -qx arg=launcher.Main "$ROOT/jl-java.log"
  : >"$ROOT/jl-curl.log"
  PATH="$ROOT/jl-bin:$PATH" /bin/bash "$res/swg.sh" launch "$FX_JL_ID" >/dev/null
  check "the next launch downloads nothing" test ! -s "$ROOT/jl-curl.log"
  rm -r "$jre"
  check ".tar.gz: something else starts again" fx_jl_resumes anew "$ROOT/jl-pkg/junk" "$name" launch "$FX_JL_ID"
  rm -r "$jre"
  check ".tar.gz: the start of a .tar.xz starts again" fx_jl_resumes anew "$xz" "$name" launch "$FX_JL_ID"

  # The engine for macOS 27, whose archive here has nothing to run
  local -x SWG_ON_MAC_MACOS_VERSION=27.2
  name="$CACHES/downloads/$(sed -n 's|^mach9_url=.*/||p' "$res/prebuilt.lock").part"
  FX_JL_DOWNLOAD="$xz"
  check ".tar.xz: a partial download goes on" fx_jl_resumes resume "$xz" "$name" setup-engine
  check ".tar.xz: an engine without its programs is refused" grep -q '^@error Unpacked Wine engine is incomplete' <<<"$OUT"
  check ".tar.xz: something else starts again" fx_jl_resumes anew "$ROOT/jl-pkg/junk" "$name" setup-engine
  check ".tar.xz: the start of a .tar.gz starts again" fx_jl_resumes anew "$gz" "$name" setup-engine
}

for g in $FX_GROUPS; do
  echo "== $g"
  case "$g" in
    sandbox-isolation) fx_sandbox_isolation ;;
    instance-crud) fx_instance_crud ;;
    link-existing-folder) fx_link_existing_folder ;;
    drivers-and-settings) fx_drivers_and_settings ;;
    game-mode-and-app-identity) fx_game_mode_and_app_identity ;;
    engine-overlays) fx_engine_overlays ;;
    state-cache) fx_state_cache ;;
    prefix-lifecycle-and-installer) fx_prefix_lifecycle_and_installer ;;
    wine-wrapper) fx_wine_wrapper ;;
    collect-logs-redaction) fx_collect_logs_redaction ;;
    driver-pins) fx_driver_pins ;;
    build-ntdll) fx_build_ntdll ;;
    arm64-staging) fx_arm64_staging ;;
    arm64-engine) fx_arm64_engine ;;
    protocol-and-self) fx_protocol_and_self ;;
    swgl-migration) fx_swgl_migration ;;
    jar-launcher) fx_jar_launcher ;;
  esac
done

echo "== end"
if [ -s "$ROOT/started.txt" ]; then
  sed 's/^/  started: /' "$ROOT/started.txt"
fi
check "HOME untouched outside SWG_ON_MAC_ROOT" test -z "$(find "$HOME" -name 'SWG*on*Mac*')"
check "no test invoked system wine, open, osascript or curl" test ! -s "$ROOT/started.txt"
echo "== $pass passed, $fail failed"

if [ -z "${KEEP:-}" ] && [ "$fail" -eq 0 ]; then
  chmod -R u+w "$ROOT" 2>/dev/null || true
  rm -rf "$ROOT"
else
  echo "(root kept at $ROOT)"
fi
trap - ERR
[ "$fail" -eq 0 ]
