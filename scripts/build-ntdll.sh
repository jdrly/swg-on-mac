#!/bin/bash
# Builds the Wine ntdll.so SWG on Mac ships into prebuilt/ntdll/ from the sources of the app's
# Wine engine (CrossOver 26.3 / Wine 11.0, cx-26.3.0-8: athei/wine at the commit its release
# notes name, mirrored with its source archive in jdrly/wine-engine), with these patches, in
# this order (both LGPL-2.1-or-later):
#   ntdll-msync-alert-fd.patch        under msync, alert_fd holds a shared-memory index rather
#                                     than a file descriptor; pthread_exit_wrapper must not
#                                     close() it (prevents closing unrelated fds on thread exit)
#   ntdll-foreign-thread-faults.patch a fault on a thread Wine didn't create (no TEB, such as a
#                                     system dispatch worker or Metal completion queue) restores
#                                     the default signal action and re-raises instead of hanging
# Outputs in prebuilt/ntdll/:
#   ntdll.so                    the unix side of ntdll (x86_64), ad-hoc signed
#   COPYING.LIB, LICENSE        Wine's license texts (LGPL-2.1-or-later), from the same sources
#   VERSION                     what it was built from and patch SHA-256s
#
# Configured as athei's build-wine.sh at cx-26.3.0-8 against the macOS 26.5 SDK (the Command Line
# Tools' MacOSX26.5.sdk; a newer SDK has pipe2, which the engine's ntdll.so does not use). Also
# builds the unpatched ntdll.so and audits both via scripts/ntdll-compare.py.
#
#   scripts/build-ntdll.sh       work dir: $NTDLL_WORK (default /tmp/swg-on-mac-ntdll)
#
# Needs Xcode, the Command Line Tools with the macOS 26.5 SDK, Rosetta and Homebrew bison.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
OUT="$ROOT/prebuilt/ntdll"
PATCHES="ntdll-msync-alert-fd ntdll-foreign-thread-faults"
TAG=ntdll
W="${NTDLL_WORK:-/tmp/swg-on-mac-ntdll}"
case "$W" in *" "*) echo "NTDLL_WORK must not contain spaces (Wine's makefiles break on them)" >&2; exit 1 ;; esac
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[ -d "$SDK" ] || { echo "Needs the macOS 26.5 SDK at $SDK (the engine's; Command Line Tools)" >&2; exit 1; }

. scripts/lib/common.sh

# Shared pins from src/swg.sh and scripts/build-winemac.sh
for v in WINE_COMMIT WINE_SRC_SHA256 MINGW_URL MINGW_SHA256; do
  printf -v "$v" %s "$(pin_val scripts/build-winemac.sh "$v")"
done
for v in ENGINE_NAME ENGINE_URL ENGINE_SHA256 ENGINE_NTDLL_SHA256; do
  printf -v "$v" %s "$(pin_val src/swg.sh "$v")"
done
for v in WINE_COMMIT WINE_SRC_SHA256 MINGW_URL MINGW_SHA256 ENGINE_NAME ENGINE_URL ENGINE_SHA256 ENGINE_NTDLL_SHA256; do
  [ -n "${!v}" ] || { echo "Missing required pin $v" >&2; exit 1; }
done

E="$W/engine/lib/wine/x86_64-unix/ntdll.so"
wine_sources wine/lib/wine/x86_64-unix/ntdll.so
check_engine_file lib/wine/x86_64-unix/ntdll.so ENGINE_NTDLL_SHA256

export SDKROOT="$SDK"
wine_toolchain
for v in stock patched; do
  echo "[ntdll] building $v (log: $W/build-$v/make.log)"
  rm -rf "$W/build-$v" && mkdir "$W/build-$v"
  # ($WINE_CONFIGURE: word splitting on purpose)
  # shellcheck disable=SC2086
  ( cd "$W/build-$v" &&
    arch -x86_64 "$W/src-$v/configure" $WINE_CONFIGURE --with-opencl --with-unwind \
      CC="clang -arch x86_64" CROSSCC="clang -arch x86_64" CFLAGS="" \
      x86_64_CC="$W/mingw/bin/x86_64-w64-mingw32-clang" i386_CC="$W/mingw/bin/i686-w64-mingw32-clang" \
      >configure.log 2>&1 &&
    grep -qx '#define HAVE_LIBUNWIND 1' include/config.h && grep -qx '/\* #undef HAVE_PIPE2 \*/' include/config.h &&
    make -j"$(sysctl -n hw.ncpu)" dlls/ntdll/ntdll.so >make.log 2>&1 ) ||
    { tail -30 "$W/build-$v/configure.log" "$W/build-$v/make.log" 2>/dev/null; exit 1; }
  install -m 755 "$W/build-$v/dlls/ntdll/ntdll.so" "$W/ntdll-$v.so"
done

# Toolchain check (stock rebuild vs engine) and patch footprint (patched vs stock)
python3 -I scripts/ntdll-compare.py "$E" "$W/ntdll-stock.so" "$W/ntdll-patched.so"

rm -rf "$OUT" && mkdir -p "$OUT"
# Keep symbols, as the engine's ntdll.so does (crash reports name the functions); ad-hoc sign
# (release signs the app's copy with Developer ID)
install -m 755 "$W/ntdll-patched.so" "$OUT/ntdll.so"
codesign --force --sign - "$OUT/ntdll.so"
cp "$W/src-pristine/COPYING.LIB" "$W/src-pristine/LICENSE" "$OUT/"
patches="$(patch_lines $PATCHES)"
cat >"$OUT/VERSION" <<EOF
ntdll.so: Wine's ntdll (x86_64 unix side) for the $ENGINE_NAME engine
sources: athei/wine $WINE_COMMIT (tar.gz sha256 $WINE_SRC_SHA256)
configured as the engine (athei/wine-build build-wine.sh), macOS 26.5 SDK, unsigned sha256 $(shasum -a 256 "$W/ntdll-patched.so" | cut -d' ' -f1)
patches, in this order:
$patches
EOF
echo "[ntdll] prebuilt/ntdll: $(cd "$OUT" && find . -type f | sed 's|^\./||' | sort | tr '\n' ' ')"
echo "[ntdll] ntdll.so sha256 $(shasum -a 256 "$OUT/ntdll.so" | cut -d' ' -f1) (unsigned $(shasum -a 256 "$W/ntdll-patched.so" | cut -d' ' -f1)), LC_UUID $(dwarfdump -u "$OUT/ntdll.so" | awk '{ print $2 }')"
