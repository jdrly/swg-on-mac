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
#   game-mode-and-app-identity engine-overlays state-cache prefix-lifecycle-and-installer wine-wrapper collect-logs-redaction driver-pins build-ntdll protocol-and-self
#
# Env:
#   FIXTURE_ROOT=/abs/new/dir   use a specific non-existent directory as the test root
#   KEEP=1                      keep the test root after a passing run
set -Eeuo pipefail
trap 'rc=$?; echo "  FAIL test-fixtures aborted at line $LINENO (exit $rc)" >&2' ERR

REPO="$(cd "$(dirname "$0")/.." && pwd)"
SWG_SH="$REPO/src/swg.sh"
COLLECT_SH="$REPO/src/collect-logs.sh"

FX_ALL="sandbox-isolation instance-crud link-existing-folder drivers-and-settings game-mode-and-app-identity engine-overlays state-cache prefix-lifecycle-and-installer wine-wrapper collect-logs-redaction driver-pins build-ntdll protocol-and-self"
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

# --- Group 13: protocol-and-self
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
    protocol-and-self) fx_protocol_and_self ;;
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
