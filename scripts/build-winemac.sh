#!/bin/bash
# Builds the Wine Mac driver SWG on Mac ships into prebuilt/winemac/ from the sources of the
# app's Wine engine (CrossOver 26.3 / Wine 11.0, cx-26.3.0-8: athei/wine at the commit its
# release notes name, mirrored with its source archive in jdrly/wine-engine), with these
# patches, in this order (all LGPL-2.1-or-later):
#   winemac-physical-keys.patch       the PhysicalKeyboard option (off by default)
#   winemac-swgl-relative-mouse.patch SWGL on Mac's patches/winemac-swg.patch, unchanged: raw
#                                     mouse moves while the game hides the cursor, the macOS
#                                     cursor frozen (RawMouseWhenCursorHidden), and stale
#                                     SetCursorPos filtering (IgnoreStaleCursorWarps)
#   winemac-swgl-input-thread.patch   SWGL on Mac's patches/winemac-input.patch, unchanged: those
#                                     moves from GameController's GCMouse, sent by an input
#                                     thread of the driver
#   winemac-swtor-mouse.patch         options off unless set in registry, pointer-speed-matched
#                                     GCMouse scaling (RawMouseMatchPointerSpeed), active-Space
#                                     guards, PE/unix init handshake, and RAWMOUSE/THREADCPU logs
#   winemac-native-fullscreen.patch   the NativeFullscreen option (off by default): the game's
#                                     fullscreen window in a Space of its own, NATIVEFS logs
#   winemac-app-icon.patch            the Dock and Cmd+Tab icon from the .icns SWG_APP_ICON names
#                                     (the exe's own without it), and the name SWG_APP_NAME with
#                                     the bundle SWG_APP_BUNDLE and SWG_APP_BUNDLE_ID name
# Outputs in prebuilt/winemac/:
#   winemac.so                     the unix side (x86_64)
#   x86_64-windows/winemac.drv     the PE sides (the input thread is started from dllmain.c);
#   i386-windows/winemac.drv       they go with this winemac.so only
#   COPYING.LIB, LICENSE           Wine's license texts (LGPL-2.1-or-later), from the same sources
#   VERSION                        what it was built from and patch SHA-256s
#
# Also builds the unpatched driver to verify the toolchain against the engine's own files and
# audit the exact patch footprint via scripts/winemac-compare.py.
#
# Configured like athei's build-wine.sh (x86_64 host, i386+x86_64 PE, macOS 26.0 minimum).
# Linking uses the engine's own ntdll.so and win32u.so from the engine archive pinned in
# src/swg.sh. Downloads are cached in .cache/ and SHA-256 checked.
#
#   scripts/build-winemac.sh       work dir: $WINEMAC_WORK (default /tmp/swg-on-mac-winemac)
#
# Needs Xcode (or the Command Line Tools), Rosetta and Homebrew bison. The PE cross compiler
# is the llvm-mingw release athei's build uses, pinned below, named to configure explicitly
# so a Homebrew mingw-w64 gcc on PATH cannot take precedence.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
OUT="$ROOT/prebuilt/winemac"
PATCHES="winemac-physical-keys winemac-swgl-relative-mouse winemac-swgl-input-thread winemac-swtor-mouse winemac-native-fullscreen winemac-app-icon"
TAG=winemac
W="${WINEMAC_WORK:-/tmp/swg-on-mac-winemac}"
case "$W" in *" "*) echo "WINEMAC_WORK must not contain spaces (Wine's makefiles break on them)" >&2; exit 1 ;; esac

. scripts/lib/common.sh

for v in ENGINE_NAME ENGINE_URL ENGINE_SHA256 ENGINE_WINEMAC_SHA256 ENGINE_WINEMAC_PE64_SHA256 ENGINE_WINEMAC_PE32_SHA256; do
  printf -v "$v" %s "$(pin_val src/swg.sh "$v")"
  [ -n "${!v}" ] || { echo "src/swg.sh is missing $v" >&2; exit 1; }
done

# athei/wine@cx-26-patched for cx-26.3.0-8, mirrored alongside the engine binary in jdrly/wine-engine
WINE_COMMIT=d23b39774528237cafe49f9a073286f854b779c0
WINE_SRC_SHA256=7002111d61bbf28e88cc2504080747d27d074907a7e278f6c78cf6cefe09746e
MINGW_URL=https://github.com/mstorsjo/llvm-mingw/releases/download/20261006/llvm-mingw-20261006-ucrt-macos-universal.tar.xz
MINGW_SHA256=a7a19b11048e89372637d26279cdb7c430ed3cf8c1e224310421312bf986ebf6

U="$W/engine/lib/wine/x86_64-unix"
wine_sources wine/lib/wine/x86_64-unix/ntdll.so wine/lib/wine/x86_64-unix/win32u.so \
  wine/lib/wine/x86_64-unix/winemac.so \
  wine/lib/wine/x86_64-windows/winemac.drv wine/lib/wine/i386-windows/winemac.drv
check_engine_file lib/wine/x86_64-unix/winemac.so ENGINE_WINEMAC_SHA256
check_engine_file lib/wine/x86_64-windows/winemac.drv ENGINE_WINEMAC_PE64_SHA256
check_engine_file lib/wine/i386-windows/winemac.drv ENGINE_WINEMAC_PE32_SHA256

# Cursor hiding must stay athei's blank-cursor image: [NSCursor hide] or CGDisplayHideCursor
# turn the cursor plane off and on, which drops full-screen Metal out of direct presentation.
# None of the patches may bring them in (code lines only: athei's comment names [NSCursor hide]).
if grep -nE '^[[:space:]]*([^/*[:space:]].*)?(\[NSCursor (hide|unhide)\]|CGDisplay(Hide|Show)Cursor)' \
     "$W/src-patched/dlls/winemac.drv/"*.m "$W/src-patched/dlls/winemac.drv/"*.c; then
  echo "The patched Mac driver hides the cursor by turning the cursor plane off" >&2; exit 1
fi

wine_toolchain

# Whole build as x86_64 (build = host): Wine's own tools run under Rosetta, matching the engine.
for v in stock patched; do
  echo "[winemac] building $v (log: $W/build-$v/make.log)"
  rm -rf "$W/build-$v" && mkdir "$W/build-$v"
  # ($WINE_CONFIGURE: word splitting on purpose)
  # shellcheck disable=SC2086
  ( cd "$W/build-$v" &&
    "$W/src-$v/configure" --build=x86_64-apple-darwin $WINE_CONFIGURE \
      --without-unwind --without-opencl CC="clang -arch x86_64" CFLAGS="" \
      x86_64_CC="$W/mingw/bin/x86_64-w64-mingw32-clang" i386_CC="$W/mingw/bin/i686-w64-mingw32-clang" \
      x86_64_CFLAGS="-g -O2 -ffile-prefix-map=$W=/winemac" i386_CFLAGS="-g -O2 -ffile-prefix-map=$W=/winemac" \
      >configure.log 2>&1 &&
    # Link-only copies of the engine's ntdll.so and win32u.so; make must not rebuild them (-o).
    mkdir -p dlls/ntdll dlls/win32u &&
    cp "$U/ntdll.so" dlls/ntdll/ntdll.so && cp "$U/win32u.so" dlls/win32u/win32u.so &&
    make -j"$(sysctl -n hw.ncpu)" -o dlls/ntdll/ntdll.so -o dlls/win32u/win32u.so dlls/winemac.drv/winemac.so \
      dlls/winemac.drv/x86_64-windows/winemac.drv dlls/winemac.drv/i386-windows/winemac.drv >make.log 2>&1 ) ||
    { tail -30 "$W/build-$v/configure.log" "$W/build-$v/make.log" 2>/dev/null; exit 1; }
  mkdir -p "$W/out/$v/x86_64-windows" "$W/out/$v/i386-windows"
  install -m 755 "$W/build-$v/dlls/winemac.drv/winemac.so" "$W/out/$v/winemac.so"
  for a in x86_64 i386; do
    install -m 644 "$W/build-$v/dlls/winemac.drv/$a-windows/winemac.drv" "$W/out/$v/$a-windows/winemac.drv"
  done
done

# PE sides: stock rebuild must match the engine's imports and sections; patched adds only the
# kernel32 calls that start the raw input thread.
pe_imports() { "$W/mingw/bin/llvm-readobj" --coff-imports "$1" | grep -E '^ *(Name|Symbol):' | sort; }
pe_sections() { # names, without debug info and build id
  "$W/mingw/bin/llvm-objdump" -h "$1" | awk '$1 ~ /^[0-9]+$/ && $2 !~ /^\.(debug_|buildid)/ { print "section", $2 }'
}
pe_text() { "$W/mingw/bin/llvm-objdump" -h "$1" | awk '$2 == ".text" { print $3 }'; }
for a in x86_64 i386; do
  e="$W/engine/lib/wine/$a-windows/winemac.drv" s="$W/out/stock/$a-windows/winemac.drv" p="$W/out/patched/$a-windows/winemac.drv"
  # (through files: a failed command in <(...) goes unnoticed)
  f="$W/out/$a"
  pe_imports "$e" >"$f.engine.imports"
  pe_imports "$s" >"$f.stock.imports"
  pe_imports "$p" >"$f.patched.imports"
  pe_sections "$e" >"$f.engine.sections"
  pe_sections "$s" >"$f.stock.sections"
  if ! diff "$f.engine.imports" "$f.stock.imports" >&2 || ! diff "$f.engine.sections" "$f.stock.sections" >&2; then
    echo "The stock $a-windows/winemac.drv rebuild differs from the engine's in imports or sections: check the toolchain" >&2; exit 1
  fi
  removed="$(comm -23 "$f.stock.imports" "$f.patched.imports")"
  added="$(comm -13 "$f.stock.imports" "$f.patched.imports" | sed 's/^ *Symbol: \([^ ]*\).*/\1/' | tr '\n' ' ')"
  [ -z "$removed" ] && [ "$added" = "CloseHandle CreateThread SetThreadDescription " ] ||
    { echo "The patched $a-windows/winemac.drv imports something else than the stock one and the input thread's calls ($added)" >&2; exit 1; }
  echo "[winemac] $a-windows/winemac.drv: stock rebuild has the engine's imports and sections" \
    "(.text engine 0x$(pe_text "$e"), stock 0x$(pe_text "$s"), patched 0x$(pe_text "$p"))"
done

# Toolchain check (stock rebuild vs engine) and patch footprint (patched vs stock), before stripping
python3 -I scripts/winemac-compare.py "$U/winemac.so" "$W/out/stock/winemac.so" "$W/out/patched/winemac.so"

rm -rf "$OUT" && mkdir -p "$OUT/x86_64-windows" "$OUT/i386-windows"
install -m 755 "$W/out/patched/winemac.so" "$OUT/winemac.so"
for a in x86_64 i386; do
  "$W/mingw/bin/llvm-strip" --strip-debug -o "$OUT/$a-windows/winemac.drv" "$W/out/patched/$a-windows/winemac.drv"
  chmod 644 "$OUT/$a-windows/winemac.drv"
done
# No debug map; ad-hoc sign (release signs the app's copy with Developer ID)
strip -S -x "$OUT/winemac.so"
codesign --force --sign - "$OUT/winemac.so"
cp "$W/src-pristine/COPYING.LIB" "$W/src-pristine/LICENSE" "$OUT/"
patches="$(patch_lines $PATCHES)"
cat >"$OUT/VERSION" <<EOF
winemac.so: Wine's Mac driver (x86_64 unix side) for the $ENGINE_NAME engine
sources: athei/wine $WINE_COMMIT (tar.gz sha256 $WINE_SRC_SHA256)
x86_64-windows/winemac.drv, i386-windows/winemac.drv: its PE sides, from the same build
patches, in this order:
$patches
EOF
echo "[winemac] prebuilt/winemac: $(cd "$OUT" && find . -type f | sed 's|^\./||' | sort | tr '\n' ' ')"
for f in winemac.so x86_64-windows/winemac.drv i386-windows/winemac.drv; do
  echo "[winemac] $f sha256 $(shasum -a 256 "$OUT/$f" | cut -d' ' -f1)"
done
