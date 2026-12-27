#!/bin/bash
# Stages the macOS 27+ ARM64 components pinned in prebuilt.lock (ADR 0005) into a new directory.
# The app bundles only the replacement libraries; Mach9 itself is downloaded on the player's Mac.
#
#   scripts/stage-components.sh <dest>                   the replacement libraries and Mach9
#   scripts/stage-components.sh --bundle <dest>          only the replacement libraries
#   scripts/stage-components.sh --mach9 <dest>           only Mach9 (<dest>/wine/wine.app)
#   scripts/stage-components.sh --standin <dest>         offline text stand-ins, marked STANDIN
#   scripts/stage-components.sh --verify-release <dest>  check an already staged tree
#
# Env:
#   SWG_ON_MAC_COMPONENTS_DIR=/path  copy the replacement libraries from there, marked LOCAL
#   SWG_ON_MAC_CACHE_DIR=/path       download cache (default .cache/)
#   SWG_ON_MAC_PREBUILT_LOCK=/path   another lock file, for tests
#
# Runs under macOS's /bin/bash 3.2, and on Linux.
set -euo pipefail
export LC_ALL=C
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC2034 # read by common.sh
ROOT="$(cd "$here/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
. "$here/lib/common.sh"
lock="${SWG_ON_MAC_PREBUILT_LOCK:-$here/../prebuilt.lock}"
die() { echo "stage-components: $*" >&2; exit 1; }

mode=full
case "${1:-}" in
  --bundle|--mach9|--standin|--verify-release) mode=$1; shift ;;
  -*) die "unknown option $1" ;;
esac
[ "$#" = 1 ] && [ -n "${1%/}" ] || die "expected one staging directory"
dest=${1%/}

# --- The lock: every key exactly once, nothing else

keys="mach9_version mach9_url mach9_api_url mach9_size mach9_sha256 ntdll_url ntdll_sha256
macdrv_url macdrv_sha256 fex_url fex_sha256 d9mt_url d9mt_sha256 mullion_url mullion_sha256"
[ -f "$lock" ] || die "missing lock file $lock"
seen=" "
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    ''|'#'*) continue ;;
    *=*) ;;
    *) die "malformed lock line: $line" ;;
  esac
  key=${line%%=*} value=${line#*=}
  [[ $key =~ ^[a-z0-9_]+$ ]] || die "malformed lock key: $key"
  case " ${keys//$'\n'/ } " in *" $key "*) ;; *) die "unknown lock key: $key" ;; esac
  case "$seen" in *" $key "*) die "duplicate lock key: $key" ;; esac
  case "$key" in
    mach9_version) re='^v[0-9]+\.[0-9]+\.[0-9]+$' ;;
    mach9_size) re='^[1-9][0-9]*$' ;;
    mach9_api_url) re='^https://api\.github\.com/repos/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/releases/assets/[0-9]+$' ;;
    *_url) re='^https://github\.com/[A-Za-z0-9_./-]+\.tar\.xz$' ;;
    *_sha256) re='^[0-9a-f]{64}$' ;;
    *) die "no rule for lock key: $key" ;;
  esac
  [[ $value =~ $re ]] || die "invalid value for $key"
  seen="$seen$key "
  printf -v "$key" '%s' "$value"
done <"$lock"
for key in $keys; do
  case "$seen" in *" $key "*) ;; *) die "missing lock key: $key" ;; esac
done

# --- The staged tree

files="wine/ntdll/ntdll.so wine/ntdll/VERSION wine/ntdll/LICENSE wine/ntdll/COPYING.LIB
wine/macdrv/winemac.so wine/macdrv/VERSION wine/macdrv/LICENSE wine/macdrv/COPYING.LIB
fex/aarch64-unix/libarm64ecfex.so fex/aarch64-unix/libwow64fex.so
fex/aarch64-windows/libarm64ecfex.dll fex/aarch64-windows/libwow64fex.dll
fex/VERSION fex/LICENSE fex/NOTICES
d9mt/aarch64-unix/d9mtmetal.so d9mt/aarch64-windows/d3d9.dll d9mt/aarch64-windows/d9mtmetal.dll
d9mt/VERSION d9mt/LICENSE d9mt/THIRD_PARTY_NOTICES.md d9mt/bridge/LICENSE d9mt/bridge/COPYING.LIB
d9mt/LICENSES/DXVK-LICENSE.txt d9mt/LICENSES/LLVM-ConvertUTF-Unicode.txt
d9mt/LICENSES/LLVM-LICENSE.txt d9mt/LICENSES/LLVM-regex-COPYRIGHT.txt
d9mt/LICENSES/dxbc-spirv-LICENSE.txt d9mt/LICENSES/mingw-w64-COPYING.txt
d9mt/LICENSES/mingw-w64-winpthreads-COPYING.txt
mullion/aarch64-unix/winemetal.so mullion/aarch64-windows/d3d10core.dll
mullion/aarch64-windows/d3d11.dll mullion/aarch64-windows/d3d12.dll
mullion/aarch64-windows/d3d12core.dll mullion/aarch64-windows/dxgi.dll
mullion/aarch64-windows/winemetal.dll mullion/i386-windows/d3d10core.dll
mullion/i386-windows/d3d11.dll mullion/i386-windows/dxgi.dll mullion/i386-windows/winemetal.dll
mullion/VERSION mullion/LICENSE mullion/NOTICES"

only_files() { # <dir>: a real directory of plain files and directories
  local unsafe
  [ -d "$1" ] && [ ! -L "$1" ] || die "missing component tree $1"
  unsafe="$(find "$1" ! -type d ! -type f -print)"
  [ -z "$unsafe" ] || die "link or special file in the component tree: $unsafe"
}
validate() { # <dir>
  local root=$1 f
  only_files "$root"
  for f in VERSION $files; do
    [ -f "$root/$f" ] && [ -s "$root/$f" ] || die "missing or empty $f"
  done
  cmp -s "$lock" "$root/VERSION" || die "VERSION is not a copy of prebuilt.lock"
  # d9mt's bridge and Mullion's have different interfaces, so neither may stand in for the other,
  # as a link or as a copy
  for f in unix/%.so windows/%.dll; do
    ! cmp -s "$root/d9mt/aarch64-${f/\%/d9mtmetal}" "$root/mullion/aarch64-${f/\%/winemetal}" ||
      die "d9mt and Mullion share a bridge"
  done
  [ ! -e "$root/d9mt/aarch64-unix/winemetal.so" ] || die "d9mt has an obsolete winemetal.so bridge"
}

if [ "$mode" = --verify-release ]; then
  validate "$dest"
  markers="$(find "$dest" \( -name STANDIN -o -name LOCAL \) -print)"
  [ -z "$markers" ] || die "not release components: $markers"
  exit 0
fi

# --- Staging

[ ! -e "$dest" ] && [ ! -L "$dest" ] || die "destination exists: $dest"
mkdir -p "$(dirname "$dest")"
tmp=""
trap '[ -z "$tmp" ] || rm -rf "$tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
tmp="$(mktemp -d "$dest.part.XXXXXX")"
chmod 755 "$tmp"   # mktemp makes it private, but other accounts on the Mac run the app too

unpack_pin() { # <component> <dir> [members]: download, verify and extract
  local url=${1}_url sha=${1}_sha256 dir=$2 archive
  shift 2
  archive="$(fetch "${!url}" "${!sha}")"
  mkdir -p "$dir"
  tar -xJf "$archive" -C "$dir" ${1+"$@"}
}

case "$mode" in
  --mach9) ;;
  --standin)
    for f in $files; do
      mkdir -p "$tmp/${f%/*}"
      echo "$f" >"$tmp/$f"
    done
    echo STANDIN >"$tmp/STANDIN"
    ;;
  *)
    if [ -n "${SWG_ON_MAC_COMPONENTS_DIR:-}" ]; then
      only_files "$SWG_ON_MAC_COMPONENTS_DIR"
      cp -RP "$SWG_ON_MAC_COMPONENTS_DIR/." "$tmp/"
      echo LOCAL >"$tmp/LOCAL"
    else
      unpack_pin ntdll "$tmp/wine/ntdll"
      unpack_pin macdrv "$tmp/wine/macdrv"
      for kind in fex d9mt mullion; do unpack_pin "$kind" "$tmp/$kind"; done
    fi
    ;;
esac
if [ "$mode" != --mach9 ]; then
  cp -f "$lock" "$tmp/VERSION"
  validate "$tmp"
fi
case "$mode" in full|--mach9) unpack_pin mach9 "$tmp" wine/wine.app ;; esac

[ ! -e "$dest" ] && [ ! -L "$dest" ] || die "destination exists: $dest"
mv "$tmp" "$dest"
tmp=""
