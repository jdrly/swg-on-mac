#!/bin/bash
# SWG on Mac log collector (SWG on Mac > Collect Logs…).
#
# Collects app, engine, and per-server Wine/d9mt/Mullion logs plus system info
# into ~/Desktop/SWG-on-Mac-logs-<YYYY-MM-DD-HHMM>.zip (or the logs folder if
# the Desktop is not writable), printing the zip path to stdout.
#
#   collect-logs.sh [output-folder]
#
# Every file is redacted on the way in: home paths -> ~, usernames -> USER,
# full/host names -> NAME, discovered account names -> ACCOUNT, emails -> EMAIL,
# passwords/tokens/sessions/secrets -> REDACTED or dropped, serial numbers and
# hardware UUIDs stripped, IPv4 (except 127.0.0.1 and versions) -> IP, MAC -> MAC-ADDRESS.
# A fail-closed leak check runs before zipping: any file that still retains a raw
# home path, literal name, account, JWT, or hardware identifier is omitted and
# recorded in left-out.txt.
#
# Environment:
#   SWG_ON_MAC_ROOT=/abs/dir   sandbox root override (never touches ~/Library/...)
#
# Runs under macOS's /bin/bash 3.2 (and bash on Linux for sandbox fixture tests).
set -euo pipefail

RES="$(cd "$(dirname "$0")" && pwd)"
ROOT="${SWG_ON_MAC_ROOT:-}"
if [ -n "$ROOT" ]; then
  case "$ROOT" in
    /*) ;;
    *) echo "collect-logs: SWG_ON_MAC_ROOT must be an absolute POSIX path" >&2; exit 2 ;;
  esac
  if [ -d "$ROOT" ]; then
    ROOT="$(cd "$ROOT" && pwd -P)"
  fi
  H="$ROOT/home"
else
  H="$HOME"
fi

SWG_APP_SUPPORT="$H/Library/Application Support/SWG on Mac"
SWG_LOGS="$H/Library/Logs/SWG on Mac"
DIAG="$H/Library/Logs/DiagnosticReports"
SERVERS_DIR="$SWG_APP_SUPPORT/servers"
ENGINES_DIR="$SWG_APP_SUPPORT/engines"
GAMEMODE_BASE="$SWG_APP_SUPPORT/gamemode"

VERSION="$(sed -n 's/^version=//p' "$RES/app.properties" 2>/dev/null || true)"
VERSION="${VERSION:-dev}"

stamp="$(date '+%Y-%m-%d-%H%M')"
name="SWG-on-Mac-logs-$stamp"
dest="${1:-$H/Desktop}"

work="$(mktemp -d "${TMPDIR:-/tmp}/swg-collect.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
out="$work/$name"
mkdir -p "$out/servers" "$out/crash-reports"

file_size() {
  if [ "$(uname -s)" = "Darwin" ]; then
    stat -f %z "$1" 2>/dev/null || echo 0
  else
    stat -c %s "$1" 2>/dev/null || echo 0
  fi
}

# Identity values to redact (sandbox overrides allow deterministic fixture tests)
USER_NAME="$(id -un)"
FULL_NAME="$(id -F 2>/dev/null || true)"
if [ -n "$ROOT" ]; then
  [ -z "${SWG_COLLECT_USER:-}" ] || USER_NAME="$SWG_COLLECT_USER"
  [ -z "${SWG_COLLECT_FULLNAME:-}" ] || FULL_NAME="$SWG_COLLECT_FULLNAME"
fi

# Discover account names from server game folders solely to redact them (files themselves are NEVER copied)
discover_accounts() {
  local sdir gpath cfg ini
  if [ -n "$ROOT" ] && [ -n "${SWG_COLLECT_ACCOUNTS:-}" ]; then
    printf '%s\n' "$SWG_COLLECT_ACCOUNTS"
  fi
  [ -d "$SERVERS_DIR" ] || return 0
  for sdir in "$SERVERS_DIR"/*; do
    [ -d "$sdir" ] || continue
    for gpath in "$sdir/game" "$sdir/prefix/dosdevices/s:"; do
      [ -d "$gpath" ] || continue
      cfg="$gpath/legends.cfg"
      if [ -f "$cfg" ]; then
        awk '{ sub(/\r$/, "") } /^[ \t]*loginClientID[ \t]*=/ { sub(/^[^=]*=[ \t]*/, ""); print }' "$cfg" 2>/dev/null || true
      fi
      ini="$gpath/launchersettings.ini"
      if [ -f "$ini" ]; then
        awk '{ sub(/\r$/, "") } /^[ \t]*(username|accountname)[ \t]*=/ { sub(/^[^=]*=[ \t]*/, ""); print }' "$ini" 2>/dev/null || true
      fi
    done
  done
}

accounts="$(discover_accounts | tr -d '\r' | sed '/^$/d' | LC_ALL=C sort -u)"
accounts_file="$work/accounts"
printf '%s\n' "$accounts" | awk 'length($0) >= 2' >"$accounts_file"

# Hostnames and literal sensitive names (longest first; 2-3 char names matched as whole words)
literals="$work/literals"
literals_short="$work/literals-short"
{
  if [ -n "$ROOT" ] && [ -n "${SWG_COLLECT_HOSTNAMES:-}" ]; then
    printf '%s\n' "$SWG_COLLECT_HOSTNAMES"
  else
    if command -v scutil >/dev/null 2>&1; then
      scutil --get ComputerName 2>/dev/null || true
      scutil --get LocalHostName 2>/dev/null || true
      scutil --get HostName 2>/dev/null || true
    fi
    hostname -s 2>/dev/null || true
    hostname 2>/dev/null || true
  fi
} | tr -d '\r' | LC_ALL=C awk '
  { l = tolower($0); sub(/\.local$/, "", l); gsub(/-/, " ", l) }
  length($0) >= 2 &&
  l !~ /^(mac|imac|macbook|macbook air|macbook pro|mac mini|mac studio|mac pro|localhost)( [0-9]+)?$/ &&
  l !~ /^(admin|user|users|test|game|wine|guest|root|home|apple|swg|shared|crossover|ubuntu|linux)$/ {
    print length($0) "\t" $0
  }' | LC_ALL=C sort -rn | cut -f2- | uniq >"$work/names"
awk 'length($0) >= 4' "$work/names" >"$literals"
awk 'length($0) < 4' "$work/names" >"$literals_short"

redact() {
  SWG_HOME_PATH="$HOME" \
  SWG_ROOT_HOME="$H" \
  SWG_USER="$USER_NAME" \
  SWG_NAME="$FULL_NAME" \
  SWG_ACCOUNTS="$accounts" \
  LC_ALL=C awk -v litfile="$literals" -v shortfile="$literals_short" '
    function rep(s, w, r, whole,    ls, lw, res, p, n, before, after, last) {
      if (w == "") return s
      ls = tolower(s); lw = tolower(w); n = length(lw); res = ""; last = ""
      while ((p = index(ls, lw)) > 0) {
        before = p > 1 ? substr(ls, p - 1, 1) : last
        after = substr(ls, p + n, 1)
        if (!whole || (before !~ /[a-z0-9_]/ && after !~ /[a-z0-9_]/))
          res = res substr(s, 1, p - 1) r
        else
          res = res substr(s, 1, p - 1 + n)
        last = substr(ls, p + n - 1, 1)
        s = substr(s, p + n); ls = substr(ls, p + n)
      }
      return res s
    }
    function secrets(s,    ls, res, p, q, k, ch, endq) {
      ls = tolower(s); res = ""
      while (match(ls, secret_key)) {
        p = RSTART + RLENGTH - 1
        res = res substr(s, 1, p); s = substr(s, p + 1); ls = substr(ls, p + 1)
        q = substr(res, length(res), 1)
        if (q == "\"" || q == "\047") {
          endq = 0
          for (k = 1; k <= length(s); k++) {
            ch = substr(s, k, 1)
            if (ch == "\\") { k++; continue }
            if (ch == q) { endq = k; break }
          }
          if (endq > 0) {
            res = res "REDACTED" q
            s = substr(s, endq + 1); ls = substr(ls, endq + 1)
          } else {
            res = res "REDACTED"; s = ""; ls = ""
          }
        } else if (match(ls, secret_value)) {
          res = res "REDACTED"; s = substr(s, RLENGTH + 1); ls = substr(ls, RLENGTH + 1)
        }
      }
      return res s
    }
    function ipv4(s,    out, pre, m) {
      out = ""
      while (match(s, /[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?/)) {
        pre = substr(s, 1, RSTART - 1); m = substr(s, RSTART, RLENGTH)
        if (m == "127.0.0.1" || tolower(" " pre) ~ /[^a-z](version|ver|v)[:= ]*$/ || pre ~ /[0-9.]$/)
          out = out pre m
        else
          out = out pre "IP"
        s = substr(s, RSTART + RLENGTH)
      }
      return out s
    }
    BEGIN {
      secret_key = "(password|passwd|pwd|loginclientid|loginclientenchashedpassword|convertedpassword|" \
        "username|user_name|accountname|account|email|token|ticket|session|session_id|access_token|" \
        "auth_token|api_key|secret|crashreporterkey|deviceidentifierforvendor|bootsessionuuid|sleepwakeuuid)" \
        "[\"\047]?[ \t]*[:=][ \t]*[\"\047]?"
      secret_value = "^[^\"\047&,; \t}\r\n]+"
      home = ENVIRON["SWG_HOME_PATH"]
      rhome = ENVIRON["SWG_ROOT_HOME"]
      user = ENVIRON["SWG_USER"]
      fullname = ENVIRON["SWG_NAME"]
      split("admin user users mac test game wine java guest root home apple swg shared crossover ubuntu", w, " ")
      for (i in w) common[w[i]] = 1
      n = split(ENVIRON["SWG_ACCOUNTS"], accts, "\n")
      nl = 0; while ((getline l < litfile) > 0) lit[++nl] = l
      ns = 0; while ((getline l < shortfile) > 0) short[++ns] = l
    }
    {
      line = tolower($0)
      if (line ~ /^[ \t]*(loginclientid|loginclientenchashedpassword|password|passwd|username|convertedpassword|accountname)[ \t]*=/) next
      if (line ~ /serial number|hardware uuid|provisioning udid|ioplatformserialnumber|ioplatformuuid/) next
      s = $0
      if (rhome != "" && rhome != home) s = rep(s, rhome, "~", 0)
      if (home != "") s = rep(s, home, "~", 0)
      if (user != "") {
        s = rep(s, "/Users/" user, "/Users/USER", 1)
        s = rep(s, "/home/" user, "/home/USER", 1)
        s = rep(s, "\\users\\" user, "\\users\\USER", 1)
      }
      if (length(user) >= 2 && !(tolower(user) in common)) s = rep(s, user, "USER", 1)
      if (length(fullname) >= 3) s = rep(s, fullname, "NAME", 1)
      for (i = 1; i <= n; i++) if (length(accts[i]) >= 2) s = rep(s, accts[i], "ACCOUNT", 1)
      for (i = 1; i <= nl; i++) s = rep(s, lit[i], "NAME", 0)
      for (i = 1; i <= ns; i++) s = rep(s, short[i], "NAME", 1)
      gsub(/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)?/, "TOKEN", s)
      gsub(/[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]/, "MAC-ADDRESS", s)
      s = secrets(s)
      gsub(/[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z][A-Za-z]+/, "EMAIL", s)
      s = ipv4(s)
      print s
    }'
}

add_file() {
  local src=$1 dst="$out/$2"
  [ -f "$src" ] || return 0
  mkdir -p "${dst%/*}"
  redact <"$src" >"$dst"
}

add_log_tailed() {
  local src=$1 max_bytes=$2 dst="$out/$3" sz
  [ -f "$src" ] || return 0
  mkdir -p "${dst%/*}"
  sz="$(file_size "$src")"
  if [ "$sz" -gt "$max_bytes" ]; then
    {
      case "${src##*/}" in
        wine.log|wine.log.[0-9]) head -n 6 "$src" | LC_ALL=C grep -a '^SWG on Mac ' || true ;;
      esac
      echo "[SWG on Mac: only the last $((max_bytes / 1000000)) MB of ${src##*/}]"
      tail -c "$max_bytes" "$src" | awk 'NR > 1'
    } | redact >"$dst"
  else
    redact <"$src" >"$dst"
  fi
}

# 1. App-level files
add_log_tailed "$SWG_LOGS/app.log" 5000000 "app.log"
add_file "$SWG_APP_SUPPORT/app.json" "app.json"
[ ! -f "$RES/VERSIONS" ] || add_file "$RES/VERSIONS" "VERSIONS"

# 2. Per-server metadata, stamp, runtime, and logs (never game credentials or prefix files)
if [ -d "$SERVERS_DIR" ]; then
  for sdir in "$SERVERS_DIR"/*; do
    [ -d "$sdir" ] || continue
    sid="${sdir##*/}"
    add_file "$sdir/instance.json" "servers/$sid/instance.json"
    add_file "$sdir/prefix/.engine-stamp" "servers/$sid/prefix-engine-stamp.txt"
    add_file "$sdir/runtime/env" "servers/$sid/runtime-env.txt"
    add_file "$sdir/runtime/d9mt.conf" "servers/$sid/d9mt.conf"

    slog="$SWG_LOGS/servers/$sid"
    if [ -d "$slog" ]; then
      for lf in wine.log wine.log.1 wine.log.2 wine.log.3 wine.log.4; do
        add_log_tailed "$slog/$lf" 10000000 "servers/$sid/logs/$lf"
      done
      for lf in hold.log wineserver.log gamemode.log effective-env.txt d9mt-debug.log mullion.log mullion.prev.log; do
        add_log_tailed "$slog/$lf" 5000000 "servers/$sid/logs/$lf"
      done
      for lf in "$slog"/*_d3d12.log "$slog"/*_dxgi.log "$slog"/*.flight; do
        [ -f "$lf" ] || continue
        add_log_tailed "$lf" 5000000 "servers/$sid/logs/${lf##*/}"
      done
    fi
  done
fi

# 3. Recent macOS crash reports (7 days, capped by count and size)
CRASH_MAX=15
CRASH_FILE_MAX=3000000
CRASH_TOTAL_MAX=10000000
if [ "$(uname -s)" = "Darwin" ] && [ -d "$DIAG" ]; then
  n=0
  total=0
  while read -r _ sz f; do
    [ -n "${f:-}" ] && [ -f "$f" ] || continue
    case "${f##*/}" in
      MTLCompilerService*) LC_ALL=C grep -q -E '"responsibleProc" : "(SwgClient|wine)' "$f" || continue ;;
    esac
    if [ "$n" -lt "$CRASH_MAX" ] && [ "$sz" -le "$CRASH_FILE_MAX" ] && [ $((total + sz)) -le "$CRASH_TOTAL_MAX" ]; then
      add_file "$f" "crash-reports/${f##*/}"
      n=$((n + 1))
      total=$((total + sz))
    fi
  done < <(find "$DIAG" -maxdepth 1 -type f \
    \( -iname '*wine*' -o -iname 'SwgClient*' -o -name 'SWG on Mac*' -o -name 'SWGonMac*' -o -name 'hold-launcher*' -o -name 'MTLCompilerService*' \) \
    \( -name '*.ips' -o -name '*.crash' -o -name '*.hang' -o -name '*.spin' \) \
    -mtime -7 -exec stat -f '%m %z %N' {} + 2>/dev/null | sort -rn)
fi

# 4. System and environment summary
{
  echo "SWG on Mac logs collected $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
  echo "Version: $VERSION"
  echo "OS: $(uname -s) $(uname -r) ($(uname -m))"
  if [ "$(uname -s)" = "Darwin" ]; then
    echo "macOS: $(sw_vers -productVersion 2>/dev/null || echo unknown) ($(sw_vers -buildVersion 2>/dev/null || echo unknown))"
    echo "Hardware: $(sysctl -n hw.model 2>/dev/null || echo unknown), $(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo unknown)"
    system_profiler SPHardwareDataType SPDisplaysDataType 2>/dev/null | grep -v -i -E 'serial|uuid|udid|activation lock' || true
  fi
  echo "Free space: $(df -h "$SWG_APP_SUPPORT" 2>/dev/null | awk 'NR == 2 { print $4 " of " $2 }' || echo unknown)"
  echo ""
  echo "Engines:"
  if [ -d "$ENGINES_DIR" ]; then
    for ed in "$ENGINES_DIR"/*; do
      [ -d "$ed" ] || continue
      echo "  ${ed##*/}:"
      if [ -f "$ed/.engine-stamp" ]; then
        sed 's/^/    /' "$ed/.engine-stamp"
      else
        echo "    (no .engine-stamp)"
      fi
    done
  else
    echo "  none"
  fi
  echo ""
  echo "Game Mode bundles:"
  if [ -d "$GAMEMODE_BASE" ]; then
    for gd in "$GAMEMODE_BASE"/*; do
      [ -d "$gd" ] || continue
      echo "  ${gd##*/}: $([ -f "$gd/Star Wars Galaxies.app/Contents/.source" ] && echo assembled || echo missing)"
    done
  else
    echo "  none"
  fi
  echo ""
  echo "Server instances:"
  if [ -d "$SERVERS_DIR" ]; then
    for sdir in "$SERVERS_DIR"/*; do
      [ -d "$sdir" ] || continue
      echo "  ${sdir##*/}: metadata=$([ -f "$sdir/instance.json" ] && echo present || echo missing), prefix=$([ -d "$sdir/prefix" ] && echo present || echo missing)"
    done
  else
    echo "  none"
  fi
  echo ""
  echo "Running SWG / Wine processes (executable name only, never arguments):"
  ps -ax -o pid=,etime=,rss=,comm= 2>/dev/null | awk '/[Ww]ine|SwgClient|SWG on Mac|SWGonMac|hold-launcher/ && !/awk|collect-logs/' || true
} 2>&1 | redact >"$out/system-info.txt"

# 5. Fail-closed leak check: omit any file that still contains raw sensitive data
cat >"$work/leak-patterns" <<'EOF'
eyJ[A-Za-z0-9_-]{8}\.[A-Za-z0-9_-]{4}
[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z][A-Za-z]+
[Ss]erial[[:space:]]+[Nn]umber
[Hh]ardware[[:space:]]+UUID
[Pp]rovisioning[[:space:]]+UDID
[Ll]ogin[Cc]lient[Ee]nc[Hh]ashed[Pp]assword[[:space:]]*=
EOF

identities_file="$work/identities"
SWG_USER="$USER_NAME" SWG_NAME="$FULL_NAME" LC_ALL=C awk 'BEGIN {
  split("admin user users mac test game wine java guest root home apple swg shared crossover ubuntu", w, " ")
  for (i in w) common[w[i]] = 1
  u = ENVIRON["SWG_USER"]; fn = ENVIRON["SWG_NAME"]
  if (length(u) >= 2 && !(tolower(u) in common)) print u
  if (length(fn) >= 3) print fn
}' >"$identities_file"

found_match() {
  local rc=0
  LC_ALL=C grep "$@" >/dev/null || rc=$?
  [ "$rc" -ne 1 ]
}

found_name() {
  local f=$1
  shift
  local rc=0
  LC_ALL=C sed -E 's/NAME|ACCOUNT|USER|REDACTED|TOKEN|EMAIL|MAC-ADDRESS|IP//g' "$f" | LC_ALL=C grep "$@" >/dev/null || rc=$?
  [ "$rc" -ne 1 ]
}

leaks="$work/leaks"
: >"$leaks"
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  f="$out/$rel"
  if { [ -s "$literals" ] && found_name "$f" -i -F -f "$literals"; } ||
     { [ -s "$literals_short" ] && found_name "$f" -i -w -F -f "$literals_short"; } ||
     { [ -s "$identities_file" ] && found_name "$f" -i -w -F -f "$identities_file"; } ||
     { [ -s "$accounts_file" ] && found_name "$f" -i -w -F -f "$accounts_file"; } ||
     { [ -n "$HOME" ] && found_match -F -e "$HOME/" "$f"; } ||
     { [ -n "$H" ] && found_match -F -e "$H/" "$f"; } ||
     { [ -n "$USER_NAME" ] && found_match -F -e "/Users/$USER_NAME/" -e "/home/$USER_NAME/" "$f"; } ||
     found_match -E -f "$work/leak-patterns" "$f"; then
    rm -f "$f"
    echo "$rel" >>"$leaks"
  fi
done < <(cd "$out" && find . -type f | sed 's|^\./||' | LC_ALL=C sort)

if [ -s "$leaks" ]; then
  {
    echo "Left out: raw identifying or sensitive data remained after redaction in these files:"
    sed 's/^/  /' "$leaks"
  } >"$out/left-out.txt"
fi

# 6. Create zip archive
mkdir -p "$dest" 2>/dev/null || true
zip_path="$dest/$name.zip"
( cd "$work" && zip -q -r -X "$name.zip" "$name" ) || { echo "collect-logs: could not create zip archive" >&2; exit 1; }
if ! mv -f "$work/$name.zip" "$zip_path" 2>/dev/null; then
  mkdir -p "$SWG_LOGS"
  zip_path="$SWG_LOGS/$name.zip"
  mv -f "$work/$name.zip" "$zip_path" || exit 1
fi
echo "$zip_path"
