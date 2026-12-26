#!/bin/bash
# Builds the d9mt pieces SWG on Mac ships into prebuilt/d9mt/, from Jan's public fork
# https://github.com/jdrly/d9mt at a pinned commit, in a scratch clone (never in a working
# checkout). SWG community servers run both 32-bit and 64-bit DirectX 9 clients (ADR 0002 /
# ADR 0003), so both x86 and x86_64 drivers and bridges are built:
#   d3d9.dll         32-bit D3D9 -> Metal driver (PE, i686), stripped; goes into each DX9
#                    server prefix's drive_c/windows/syswow64/d3d9.dll
#   d3d9-x64.dll     64-bit D3D9 -> Metal driver (PE, x86_64), stripped; goes into each DX9
#                    server prefix's drive_c/windows/system32/d3d9.dll
#   winemetal32.dll  bridge, PE side (i686, builtin-marked); replaces the engine's
#                    lib/wine/i386-windows/winemetal.dll
#   winemetal64.dll  bridge, PE side (x86_64, builtin-marked); replaces the engine's
#                    lib/wine/x86_64-windows/winemetal.dll
#   winemetal.so     bridge, macOS side (x86_64, includes the AIR shader compiler); replaces
#                    the engine's lib/wine/x86_64-unix/winemetal.so
#   LICENSE, LICENSES/, THIRD_PARTY_NOTICES.md, bridge/{LICENSE,COPYING.LIB}
#                    (a binary release must carry them)
#   VERSION          the short commit hash
#
# Needs Homebrew bash, mingw-w64, cmake and ninja, and Xcode for the metal compiler.
# LLVM 15 (x86_64, static) is needed for the bridge; it is not built here:
#   D9MT_LLVM=<an llvm-x86_64 install prefix built for macOS $MACOS_MIN>
# d9mt's scripts/build-llvm-unixside.sh builds one (LLVM 15.0.7, for macOS 26.0 unless
# MACOSX_DEPLOYMENT_TARGET says otherwise). The deployment target of everything built here is
# MACOS_MIN below: this script exports it, and refuses an LLVM or a winemetal.so built for a
# newer macOS. No path on the build machine decides it.
#
#   D9MT_SRC=<git url or local clone>  (default: GitHub)
#   D9MT_WORK=<scratch dir>            (default: /tmp/swg-on-mac-d9mt)
#
# Every run builds from scratch (d9mt's build does not track every header dependency,
# jdrly/d9mt#15) after d9mt's scripts/fetch-deps.sh has put its dxbc-spirv checkout at the
# pin with patches/dxbc-spirv applied (build-driver.sh refuses an unpatched tree). The output
# is reproducible: SOURCE_DATE_EPOCH is the pinned commit's time, and fixed image bases keep
# d3d9.dll and d3d9-x64.dll independent of the checkout path.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
REPO="${D9MT_SRC:-https://github.com/jdrly/d9mt.git}"
COMMIT=bb1072f1ecef9f9f9b6543d3c48afadeb8f2c493
MACOS_MIN=26.0
V="${D9MT_WORK:-/tmp/swg-on-mac-d9mt}"
OUT="$ROOT/prebuilt/d9mt"

if [ $# -gt 0 ]; then
  echo "usage: $0" >&2
  exit 64
fi

export PATH="/opt/homebrew/bin:$PATH"   # the d9mt scripts need bash >= 4.3
export MACOSX_DEPLOYMENT_TARGET=$MACOS_MIN
: "${D9MT_LLVM:?set D9MT_LLVM to an llvm-x86_64 install prefix (see the header)}"

newer_than_min() {  # <version>: true if above MACOS_MIN (trailing ".0"s don't count)
  local v="$1" m="$MACOS_MIN"
  while [[ $v == *.0 ]]; do v="${v%.0}"; done
  while [[ $m == *.0 ]]; do m="${m%.0}"; done
  [ "$v" != "$m" ] && [ "$(printf '%s\n%s\n' "$v" "$m" | sort -V | tail -1)" = "$v" ]
}
check_min() {  # <what> <its deployment targets, one a line>
  local newest
  newest="$(printf '%s\n' "$2" | sort -V | tail -1)"
  [ -n "$newest" ] || { echo "$1: found no deployment target" >&2; exit 1; }
  if newer_than_min "$newest"; then
    echo "$1 is built for macOS $newest, newer than $MACOS_MIN" >&2
    exit 1
  fi
}

[ ! -d "$REPO" ] || REPO="$(cd "$REPO" && pwd)"   # git resolves a remote's path from the clone
[ -d "$V/.git" ] || git clone -q "$REPO" "$V"
changes="$(git -C "$V" status --porcelain --untracked-files=no)"
[ -z "$changes" ] || { echo "$V has local changes" >&2; exit 1; }
if [ "$(git -C "$V" rev-parse HEAD)" != "$COMMIT" ]; then
  git -C "$V" remote set-url origin "$REPO"
  git -C "$V" fetch -q origin
  git -C "$V" checkout -q --detach "$COMMIT"
fi

cd "$V"
scripts/fetch-deps.sh
rm -rf build
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git show -s --format=%ct HEAD)}"
mkdir -p toolchains && ln -sfn "$D9MT_LLVM" toolchains/llvm-x86_64
llvm_min="$(otool -l toolchains/llvm-x86_64/lib/libLLVMSupport.a | awk '/minos/ { print $2 }')"
check_min "LLVM in $D9MT_LLVM" "$llvm_min"

echo "[d9mt] bridge"
SMOKE=0 scripts/build-bridge.sh >build-bridge.log 2>&1 || { tail -20 build-bridge.log; exit 1; }
echo "[d9mt] driver (i686)"
ARCH=x86 scripts/build-driver.sh >build-driver-x86.log 2>&1 || { tail -20 build-driver-x86.log; exit 1; }
echo "[d9mt] driver (x86_64)"
ARCH=x64 scripts/build-driver.sh >build-driver-x64.log 2>&1 || { tail -20 build-driver-x64.log; exit 1; }

so_min="$(vtool -show-build build/bridge/winemetal.so | awk '/minos/ { print $2 }')"
check_min winemetal.so "$so_min"

# Every embedded metallib for a newer macOS needs a Compat one for MACOS_MIN next to it,
# or macOS 26 shows a black screen. Verify both builds before modifying prebuilt/d9mt.
for dll in build/driver/d3d9.dll build/driver-x64/d3d9.dll; do
  newer=0 compat=0
  for t in $(strings -a "$dll" | sed -n 's/.*air64[_a-z0-9]*-apple-macosx\([0-9][0-9.]*\).*/\1/p'); do
    if newer_than_min "$t"; then newer=$((newer + 1)); else compat=$((compat + 1)); fi
  done
  if [ "$compat" -eq 0 ] || [ "$compat" -lt "$newer" ]; then
    echo "$dll: $newer metallibs for macOS newer than $MACOS_MIN but $compat Compat ones" >&2
    exit 1
  fi
done

rm -rf "$OUT"
mkdir -p "$OUT"
install -m 644 build/driver/d3d9.dll "$OUT/d3d9.dll"
i686-w64-mingw32-strip "$OUT/d3d9.dll"
install -m 644 build/driver-x64/d3d9.dll "$OUT/d3d9-x64.dll"
x86_64-w64-mingw32-strip "$OUT/d3d9-x64.dll"
install -m 644 build/bridge/winemetal32.dll "$OUT/winemetal32.dll"
install -m 644 build/bridge/winemetal64.dll "$OUT/winemetal64.dll"
install -m 755 build/bridge/winemetal.so "$OUT/winemetal.so"
strip -x "$OUT/winemetal.so"
cp -R LICENSE LICENSES THIRD_PARTY_NOTICES.md "$OUT/"
# the bridge is LGPL-2.1-or-later: its license texts travel with winemetal.so/.dll
mkdir -p "$OUT/bridge" && cp bridge/LICENSE bridge/COPYING.LIB "$OUT/bridge/"
git rev-parse --short HEAD >"$OUT/VERSION"

echo "[d9mt] built for macOS $MACOS_MIN (winemetal.so minos $so_min); $(cat build/bridge/air-codegen-id.txt)"
echo "[d9mt] prebuilt/d9mt: $(ls "$OUT" | tr '\n' ' ')"
