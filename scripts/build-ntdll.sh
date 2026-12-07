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
W="${NTDLL_WORK:-/tmp/swg-on-mac-ntdll}"
case "$W" in *" "*) echo "NTDLL_WORK must not contain spaces (Wine's makefiles break on them)" >&2; exit 1 ;; esac
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[ -d "$SDK" ] || { echo "Needs the macOS 26.5 SDK at $SDK (the engine's; Command Line Tools)" >&2; exit 1; }

# Shared pins from src/swg.sh and scripts/build-winemac.sh
val_swg() { sed -n "s/^$1=//p" "$ROOT/src/swg.sh" | head -n 1 | tr -d '"'; }
val_wm() { sed -n "s/^$1=//p" "$ROOT/scripts/build-winemac.sh" | head -n 1 | tr -d '"'; }
WINE_COMMIT="$(val_wm WINE_COMMIT)"
WINE_SRC_SHA256="$(val_wm WINE_SRC_SHA256)"
MINGW_URL="$(val_wm MINGW_URL)"
MINGW_SHA256="$(val_wm MINGW_SHA256)"
ENGINE_NAME="$(val_swg ENGINE_NAME)"
ENGINE_URL="$(val_swg ENGINE_URL)"
ENGINE_SHA256="$(val_swg ENGINE_SHA256)"
ENGINE_NTDLL_SHA256="$(val_swg ENGINE_NTDLL_SHA256)"
for v in WINE_COMMIT WINE_SRC_SHA256 MINGW_URL MINGW_SHA256 ENGINE_NAME ENGINE_URL ENGINE_SHA256 ENGINE_NTDLL_SHA256; do
  [ -n "${!v}" ] || { echo "Missing required pin $v" >&2; exit 1; }
done
WINE_SRC_URL="https://github.com/jdrly/wine-engine/releases/download/$ENGINE_NAME/wine-$WINE_COMMIT-source.tar.gz"

fetch() { # url sha256 [local copy] -> prints path of the verified download
  local url=$1 sha=$2 dir="$ROOT/.cache/$2" file
  file="$dir/$(basename "$url")"
  if [ ! -f "$file" ]; then
    mkdir -p "$dir"
    if [ -n "${3:-}" ] && [ -f "$3" ] && [ "$(shasum -a 256 "$3" | cut -d' ' -f1)" = "$sha" ]; then
      echo "Using $3" >&2
      cp -c "$3" "$file.part"
    else
      echo "Downloading $url" >&2
      curl -fL --progress-bar -o "$file.part" "$url"
    fi
    mv "$file.part" "$file"
  fi
  echo "$sha  $file" | shasum -a 256 -c --quiet >&2
  echo "$file"
}

src_tgz=$(fetch "$WINE_SRC_URL" "$WINE_SRC_SHA256" "${WINE_SRC_CACHE:-}")
mingw_txz=$(fetch "$MINGW_URL" "$MINGW_SHA256")
engine_txz=$(fetch "$ENGINE_URL" "$ENGINE_SHA256")

mkdir -p "$W"
if ! grep -qx "Wine version 11.0" "$W/src-pristine/VERSION" 2>/dev/null; then
  echo "[ntdll] unpacking the Wine sources"
  rm -rf "$W/src-pristine" && mkdir "$W/src-pristine"
  tar -xzf "$src_tgz" -C "$W/src-pristine" --strip-components 1
fi
grep -qx "Wine version 11.0" "$W/src-pristine/VERSION"
if [ ! -x "$W/mingw/bin/x86_64-w64-mingw32-clang" ]; then
  echo "[ntdll] unpacking llvm-mingw"
  rm -rf "$W/mingw" && mkdir "$W/mingw"
  tar -xJf "$mingw_txz" -C "$W/mingw" --strip-components 1
fi
E="$W/engine/lib/wine/x86_64-unix/ntdll.so"
if [ ! -f "$E" ]; then
  echo "[ntdll] unpacking ntdll.so from the engine"
  rm -rf "$W/engine" && mkdir -p "$W/engine"
  tar -xJf "$engine_txz" -C "$W/engine" --strip-components 1 wine/lib/wine/x86_64-unix/ntdll.so
fi
[ "$(shasum -a 256 "$E" | cut -d' ' -f1)" = "$ENGINE_NTDLL_SHA256" ] ||
  { echo "The engine's ntdll.so is not the one src/swg.sh expects (ENGINE_NTDLL_SHA256)" >&2; exit 1; }

for v in stock patched; do
  rm -rf "$W/src-$v" && cp -c -R "$W/src-pristine" "$W/src-$v"
done
for p in $PATCHES; do
  patch -d "$W/src-patched" -p1 --quiet --posix <"patches/$p.patch"
done

export MACOSX_DEPLOYMENT_TARGET=26.0 SDKROOT="$SDK"
export ZERO_AR_DATE=1 SOURCE_DATE_EPOCH=0
rm -rf "$W/cross-bin" && mkdir "$W/cross-bin"
for t in "$W/mingw/bin/"x86_64-w64-mingw32-* "$W/mingw/bin/"i686-w64-mingw32-*; do
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$t" >"$W/cross-bin/${t##*/}"
  chmod 755 "$W/cross-bin/${t##*/}"
done
PATH="$W/cross-bin:$(brew --prefix bison)/bin:$PATH:$W/mingw/bin"   # flex: /usr/bin's
export PATH
NCPU="$(sysctl -n hw.ncpu)"
opts="--enable-archs=i386,x86_64 --with-coreaudio --with-mingw --with-opencl --with-unwind
  --without-gnutls --without-sdl --without-freetype
  --without-alsa --without-capi --without-cups --without-dbus --without-ffmpeg --without-fontconfig
  --without-gettext --without-gphoto --without-gssapi --without-gstreamer --without-hwloc
  --without-inotify --without-krb5 --without-netapi --without-oss --without-pcap --without-pcsclite
  --without-pulse --without-sane --without-udev --without-usb --without-v4l2 --without-vulkan
  --without-wayland --without-x"
for v in stock patched; do
  echo "[ntdll] building $v (log: $W/build-$v/make.log)"
  rm -rf "$W/build-$v" && mkdir "$W/build-$v"
  # ($opts: word splitting on purpose)
  # shellcheck disable=SC2086
  ( cd "$W/build-$v" &&
    arch -x86_64 "$W/src-$v/configure" $opts --host=x86_64-apple-darwin \
      CC="clang -arch x86_64" CROSSCC="clang -arch x86_64" CFLAGS="" \
      x86_64_CC="$W/mingw/bin/x86_64-w64-mingw32-clang" i386_CC="$W/mingw/bin/i686-w64-mingw32-clang" \
      >configure.log 2>&1 &&
    grep -qx '#define HAVE_LIBUNWIND 1' include/config.h && grep -qx '/\* #undef HAVE_PIPE2 \*/' include/config.h &&
    make -j"$NCPU" dlls/ntdll/ntdll.so >make.log 2>&1 ) ||
    { tail -30 "$W/build-$v/configure.log" "$W/build-$v/make.log" 2>/dev/null; exit 1; }
  install -m 755 "$W/build-$v/dlls/ntdll/ntdll.so" "$W/ntdll-$v.so"
done

# Toolchain check (stock rebuild vs engine) and patch footprint (patched vs stock)
python3 -I scripts/ntdll-compare.py "$E" "$W/ntdll-stock.so" "$W/ntdll-patched.so"

rm -rf "$OUT" && mkdir -p "$OUT"
# Keep symbols, as the engine's ntdll.so does (crash reports name the functions); ad-hoc sign
# (release signs the app's copy with Developer ID)
install -m 755 "$W/ntdll-patched.so" "$OUT/ntdll.so"
codesign --force --sign - "$OUT/ntdll.so" 2>/dev/null
cp "$W/src-pristine/COPYING.LIB" "$W/src-pristine/LICENSE" "$OUT/"
cat >"$OUT/VERSION" <<EOF
ntdll.so: Wine's ntdll (x86_64 unix side) for the $ENGINE_NAME engine
sources: athei/wine $WINE_COMMIT (tar.gz sha256 $WINE_SRC_SHA256)
configured as the engine (athei/wine-build build-wine.sh), macOS 26.5 SDK, unsigned sha256 $(shasum -a 256 "$W/ntdll-patched.so" | cut -d' ' -f1)
patches, in this order:
$(for p in $PATCHES; do echo "  patches/$p.patch sha256 $(shasum -a 256 "patches/$p.patch" | cut -d' ' -f1)"; done)
EOF
echo "[ntdll] prebuilt/ntdll: $(cd "$OUT" && find . -type f | sed 's|^\./||' | sort | tr '\n' ' ')"
echo "[ntdll] ntdll.so sha256 $(shasum -a 256 "$OUT/ntdll.so" | cut -d' ' -f1) (unsigned $(shasum -a 256 "$W/ntdll-patched.so" | cut -d' ' -f1)), LC_UUID $(dwarfdump -u "$OUT/ntdll.so" | awk '{ print $2 }')"
