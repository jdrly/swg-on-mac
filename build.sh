#!/bin/bash
# Builds "dist/SWG on Mac.app": the native SwiftUI macOS application for Star Wars Galaxies
# community servers. The app bundles only its own components:
#   Contents/MacOS/SWGonMac                 SwiftUI window, Settings, menus and updates (arm64)
#   Contents/Frameworks/Sparkle.framework   Sparkle 2 app updater (pinned below)
#   Contents/Resources/swg.sh               engine, server instance & prefix backend
#   Contents/Resources/collect-logs.sh      "Collect Logs…" redacted archive builder
#   Contents/Resources/wine-wrapper.sh      Wine session & Game Mode launcher wrapper
#   Contents/Resources/helpers/             hold-launcher, setsid-exec (universal x86_64/arm64)
#   Contents/Resources/Fonts/               Unbounded and JetBrains Mono (SIL OFL 1.1)
#   Contents/Resources/Assets.car           Liquid Glass icon compiled from src/AppIcon.icon
#   Contents/Resources/AppIcon.icns         fallback icon compiled by actool
#   Contents/Resources/d9mt/                prebuilt d9mt (bundled when prebuilt/d9mt exists)
#   Contents/Resources/mullion/             pinned Mullion (MULLION_* in src/swg.sh)
#   Contents/Resources/wine/                patched winemac/ntdll (bundled when prebuilt/ exists)
#   Contents/Resources/prebuilt.lock        pins of Mach9 and its ARM64 libraries (ADR 0005)
#   Contents/Resources/components-arm64/    ARM64 Wine, FEX, d9mt and Mullion for macOS 27+
#   Contents/Resources/Licenses/            app, font, Sparkle, and bundled component licenses
#
# Usage:
#   ./build.sh                 build into dist/, ad-hoc signed
#   ./build.sh --install       also copy the app to /Applications
#
# Environment:
#   SWG_ON_MAC_VERSION=X.Y.Z[-dev.N]  override app version (default 0.1.0)
#   SWG_ON_MAC_COMPILE_ONLY=1         compile src/native/*.swift into .cache/compile-check and exit
#   SWG_ON_MAC_MULLION_DIR=/path      use a local Mullion tree for development builds only
#   SWG_ON_MAC_REQUIRE_DRIVERS=1      fail if prebuilt d9mt/winemac/ntdll artifacts are absent
#   SWG_ON_MAC_COMPONENTS_DIR=/path   use local ARM64 components for development builds only
#   SWG_ON_MAC_ARM64_STANDIN=1        offline text stand-ins for the ARM64 components, for fixtures
#   SWG_ON_MAC_CACHE_DIR=/path        cache of pinned downloads (default .cache/)
#
# Runs under macOS's /bin/bash 3.2.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$PWD"
. scripts/lib/common.sh

APP_VERSION="${SWG_ON_MAC_VERSION:-0.1.0}"

# Convert X.Y.Z or X.Y.Z-dev.N into a numeric CFBundleVersion sortable by Sparkle:
#   0.1.0-dev.1 -> 0.0.9999.1001 (< 0.1.0), 0.1.1-dev.1 -> 0.1.0.1001 (< 0.1.1).
bundle_version() {
  local v=$1 d='(0|[1-9][0-9]*)' re core n x y z
  re="^$d\\.$d\\.$d(\\.$d|-dev\\.[1-9][0-9]*)?\$"
  if ! [[ $v =~ $re ]]; then
    echo "Unsupported version $v (expected X.Y.Z, X.Y.Z.W or X.Y.Z-dev.N with N >= 1)" >&2
    return 1
  fi
  case "$v" in
    *-dev.*) core=${v%%-*}; n=${v##*-dev.} ;;
    *) echo "$v"; return 0 ;;
  esac
  IFS=. read -r x y z <<EOF
$core
EOF
  if [ "$z" -gt 0 ]; then
    echo "$x.$y.$((z - 1)).$((1000 + n))"
  elif [ "$y" -gt 0 ]; then
    echo "$x.$((y - 1)).9999.$((1000 + n))"
  elif [ "$x" -gt 0 ]; then
    echo "$((x - 1)).9999.9999.$((1000 + n))"
  else
    echo "Unsupported version $v (nothing sorts below 0.0.0)" >&2
    return 1
  fi
}

BUNDLE_VERSION="$(bundle_version "$APP_VERSION")"
case "$APP_VERSION" in *-*) CHANNEL=dev ;; *) CHANNEL=release ;; esac

APP_AUTHOR="Jan Drlý"
GITHUB_URL="https://github.com/jdrly"
REPO_URL="https://github.com/jdrly/swg-on-mac"
MACOS_MIN="26.0"
CACHE="$ROOT/.cache"
APP="$ROOT/dist/SWG on Mac.app"
REQUIRE_DRIVERS="${SWG_ON_MAC_REQUIRE_DRIVERS:-}"
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

# ARM64 components for macOS 27+ (ADR 0005). Only builds that stay on a development Mac may
# replace the pinned ones, and the app always gets the repository's own lock.
ARM64_MODE=--bundle
[ "${SWG_ON_MAC_ARM64_STANDIN:-}" != 1 ] || ARM64_MODE=--standin
if [ "$ARM64_MODE" = --standin ] || [ -n "${SWG_ON_MAC_COMPONENTS_DIR:-}" ]; then
  if [ "$CHANNEL" = release ] || [ -n "$REQUIRE_DRIVERS" ] || [ "${1:-}" = "--install" ]; then
    echo "SWG_ON_MAC_ARM64_STANDIN and SWG_ON_MAC_COMPONENTS_DIR are for development builds only" >&2
    exit 1
  fi
fi
unset SWG_ON_MAC_PREBUILT_LOCK

# Pinned Sparkle 2 release (bump version and SHA-256 together).
SPARKLE_VERSION="2.10.0"
SPARKLE_URL="https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
SPARKLE_SHA256="c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c"

sdk="$(xcrun --sdk macosx --show-sdk-version)"
case "$sdk" in
  2[6-9]*|[3-9]*) ;;
  *) echo "Needs macOS 26 SDK or later (Xcode 26+); found $sdk" >&2; exit 1 ;;
esac

# Fetch pinned Sparkle 2 framework into .cache/.
SPARKLE="$CACHE/sparkle-$SPARKLE_VERSION"
if [ ! -d "$SPARKLE/Sparkle.framework" ]; then
  sparkle_txz="$(fetch "$SPARKLE_URL" "$SPARKLE_SHA256")"
  rm -rf "$SPARKLE.part" && mkdir -p "$SPARKLE.part"
  tar -xJf "$sparkle_txz" -C "$SPARKLE.part"
  rm -rf "$SPARKLE" && mv "$SPARKLE.part" "$SPARKLE"
fi

dev_flags=()
[ "$CHANNEL" = release ] || dev_flags=(-D SWG_DEV)
swift_flags=(
  -parse-as-library
  ${dev_flags[@]+"${dev_flags[@]}"}
  -target "arm64-apple-macos$MACOS_MIN"
  -F "$SPARKLE"
  -framework Sparkle
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks
)

if [ -n "${SWG_ON_MAC_COMPILE_ONLY:-}" ]; then
  rm -rf "$CACHE/compile-check" && mkdir -p "$CACHE/compile-check"
  swiftc "${swift_flags[@]}" -o "$CACHE/compile-check/SWGonMac" src/native/*.swift
  echo "Compiled SWGonMac ($CHANNEL channel, $APP_VERSION)"
  exit 0
fi

# Driver / Wine overlay artifacts, built on a Mac and bundled whenever present in the repository;
# strict mode SWG_ON_MAC_REQUIRE_DRIVERS=1 enforces all of them for release builds.
require_files() { # <dir> <files...>
  local dir=$1 f
  shift
  for f in "$@"; do
    [ -f "$dir/$f" ] || { echo "Incomplete $dir: missing $dir/$f" >&2; exit 1; }
  done
}
prebuilt_absent() { # <dir> <what this build does without it>
  [ -z "$REQUIRE_DRIVERS" ] || { echo "Missing $1 (SWG_ON_MAC_REQUIRE_DRIVERS=1)" >&2; exit 1; }
  echo "Note: $1 not present yet; $2"
}
check_patches() { # <winemac|ntdll>: the prebuilt was built from the current patches
  local script="scripts/build-$1.sh" patches p line
  patches="$(pin_val "$script" PATCHES)"
  [ -n "$patches" ] || { echo "$script names no PATCHES" >&2; exit 1; }
  for p in $patches; do
    [ -f "patches/$p.patch" ] || { echo "Missing patches/$p.patch" >&2; exit 1; }
    line="$(patch_lines "$p")"
    grep -Fqx -- "$line" "prebuilt/$1/VERSION" ||
      { echo "prebuilt/$1 was not built from current patches/$p.patch; run $script" >&2; exit 1; }
  done
}

D9="prebuilt/d9mt"
D9_FILES="d3d9.dll d3d9-x64.dll winemetal32.dll winemetal64.dll winemetal.so"
HAS_D9=0
if [ -d "$D9" ]; then
  # shellcheck disable=SC2086 # D9_FILES is whitespace-separated paths
  require_files "$D9" $D9_FILES VERSION LICENSE THIRD_PARTY_NOTICES.md bridge/LICENSE bridge/COPYING.LIB
  [ -n "$(ls "$D9/LICENSES" 2>/dev/null)" ] || { echo "Incomplete $D9: missing $D9/LICENSES/" >&2; exit 1; }
  HAS_D9=1
else
  prebuilt_absent "$D9" "skipping bundled d9mt binaries."
fi

WM="prebuilt/winemac"
HAS_WM=0
if [ -d "$WM" ]; then
  require_files "$WM" winemac.so x86_64-windows/winemac.drv i386-windows/winemac.drv VERSION COPYING.LIB LICENSE
  check_patches winemac
  HAS_WM=1
else
  prebuilt_absent "$WM" "skipping bundled winemac driver."
fi

NT="prebuilt/ntdll"
HAS_NT=0
if [ -d "$NT" ]; then
  require_files "$NT" ntdll.so VERSION COPYING.LIB LICENSE
  check_patches ntdll
  HAS_NT=1
else
  prebuilt_absent "$NT" "skipping bundled ntdll.so (the engine's own has the msync alert_fd bug)."
fi

# Mullion (DirectX 12 driver, macOS 26.4+): the build pinned in src/swg.sh, or
# SWG_ON_MAC_MULLION_DIR for a development build.
MULLION_COMMIT="$(pin_val src/swg.sh MULLION_COMMIT)"
MULLION_URL="$(pin_val src/swg.sh MULLION_URL)"
MULLION_SHA256="$(pin_val src/swg.sh MULLION_SHA256)"
MULLION_FILES="$(awk '
  /^MULLION_FILES="/ {
    in_var = 1
    sub(/^MULLION_FILES="/, "")
  }
  in_var {
    if ($0 ~ /"$/) {
      sub(/"$/, "")
      if (length($0) > 0) print
      exit
    }
    if (length($0) > 0) print
  }
' src/swg.sh)"
for v in MULLION_COMMIT MULLION_URL MULLION_SHA256 MULLION_FILES; do
  [ -n "${!v}" ] || { echo "src/swg.sh is missing $v" >&2; exit 1; }
done
MULLION_LOCAL=""
if [ -n "${SWG_ON_MAC_MULLION_DIR:-}" ]; then
  [ "$CHANNEL" != release ] || { echo "SWG_ON_MAC_MULLION_DIR is for development builds only" >&2; exit 1; }
  [ -d "$SWG_ON_MAC_MULLION_DIR" ] || { echo "Missing SWG_ON_MAC_MULLION_DIR: $SWG_ON_MAC_MULLION_DIR" >&2; exit 1; }
  MULLION="$SWG_ON_MAC_MULLION_DIR"
  MULLION_LOCAL=1
  echo "Using local Mullion from $MULLION (development build)"
else
  MULLION="$CACHE/mullion-$MULLION_COMMIT"
  if [ ! -f "$MULLION/VERSION" ]; then
    mullion_txz="$(fetch "$MULLION_URL" "$MULLION_SHA256")"
    rm -rf "$MULLION.part" && mkdir -p "$MULLION.part"
    tar -xJf "$mullion_txz" -C "$MULLION.part"
    rm -rf "$MULLION" && mv "$MULLION.part" "$MULLION"
  fi
fi
# shellcheck disable=SC2086 # MULLION_FILES is whitespace-separated paths
require_files "$MULLION" $MULLION_FILES VERSION
if [ -z "$MULLION_LOCAL" ]; then
  mullion_ver_commit="$(sed -n 's/^commit: //p' "$MULLION/VERSION")"
  [ "$mullion_ver_commit" = "$MULLION_COMMIT" ] || {
    echo "Mullion VERSION commit (${mullion_ver_commit:-none}) does not match MULLION_COMMIT ($MULLION_COMMIT)" >&2
    exit 1
  }
fi

echo "Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
R="$APP/Contents/Resources"

sed -e "s/@VERSION@/$APP_VERSION/g" -e "s/@BUILD@/$BUNDLE_VERSION/g" \
  src/Info.plist >"$APP/Contents/Info.plist"
[ "$CHANNEL" = release ] || plutil -replace SUEnableAutomaticChecks -bool NO "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"
printf 'APPL????' >"$APP/Contents/PkgInfo"

# Compile SwiftUI app binary (arm64)
swiftc -O "${swift_flags[@]}" -o "$APP/Contents/MacOS/SWGonMac" src/native/*.swift

# Bundle Sparkle 2 framework without sandboxing XPCServices
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/XPCServices" \
  "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"

# Bundle shell backend, log collector, and Wine wrapper
install -m 755 src/swg.sh "$R/swg.sh"
install -m 755 src/collect-logs.sh "$R/collect-logs.sh"
install -m 644 src/wine-wrapper.sh "$R/wine-wrapper.sh"

# Bundle typography (SIL OFL 1.1; registered via ATSApplicationFontsPath)
mkdir -p "$R/Fonts"
install -m 644 src/fonts/Unbounded-Variable.ttf src/fonts/JetBrainsMono-Variable.ttf "$R/Fonts/"

# Compile universal C launch helpers (x86_64 + arm64)
mkdir -p "$R/helpers"
clang -O2 -arch x86_64 -arch arm64 -mmacosx-version-min="$MACOS_MIN" \
  -o "$R/helpers/hold-launcher" src/helpers/hold-launcher/hold_launcher.c
clang -O2 -arch x86_64 -arch arm64 -mmacosx-version-min="$MACOS_MIN" \
  -o "$R/helpers/setsid-exec" src/helpers/setsid-exec/setsid_exec.c

# Bundle d9mt when present
if [ "$HAS_D9" -eq 1 ]; then
  mkdir -p "$R/d9mt"
  for f in $D9_FILES VERSION; do
    case "$f" in *.so) mode=755 ;; *) mode=644 ;; esac
    install -m "$mode" "$D9/$f" "$R/d9mt/$f"
  done
fi

# Bundle Mullion
mkdir -p "$R/mullion/x86_64-windows" "$R/mullion/x86_64-unix"
for f in $MULLION_FILES VERSION; do
  case "$f" in *.so) mode=755 ;; *) mode=644 ;; esac
  install -m "$mode" "$MULLION/$f" "$R/mullion/$f"
done

# Bundle the ARM64 components and their pins
install -m 644 prebuilt.lock "$R/prebuilt.lock"
A="$R/components-arm64"
scripts/stage-components.sh "$ARM64_MODE" "$A"
[ "$CHANNEL" != release ] || scripts/stage-components.sh --verify-release "$A"

# Bundle patched winemac / ntdll when present
if [ "$HAS_WM" -eq 1 ] || [ "$HAS_NT" -eq 1 ]; then
  mkdir -p "$R/wine/x86_64-windows" "$R/wine/i386-windows"
fi
if [ "$HAS_WM" -eq 1 ]; then
  install -m 755 "$WM/winemac.so" "$R/wine/winemac.so"
  for a in x86_64 i386; do
    install -m 644 "$WM/$a-windows/winemac.drv" "$R/wine/$a-windows/winemac.drv"
  done
fi
if [ "$HAS_NT" -eq 1 ]; then
  install -m 755 "$NT/ntdll.so" "$R/wine/ntdll.so"
fi

# Licenses
mach9_ver="$(pin_val prebuilt.lock mach9_version)"
L="$R/Licenses"
mkdir -p "$L/sparkle" "$L/fonts"
cp LICENSE "$L/SWG-on-Mac-LICENSE.txt"
cp THIRD_PARTY_NOTICES.md "$L/THIRD_PARTY_NOTICES.md"
cp "$SPARKLE/LICENSE" "$L/sparkle/LICENSE"
cp src/fonts/Unbounded-OFL.txt src/fonts/JetBrainsMono-OFL.txt "$L/fonts/"

if [ "$HAS_D9" -eq 1 ]; then
  mkdir -p "$L/d9mt/bridge"
  cp -R "$D9/LICENSE" "$D9/THIRD_PARTY_NOTICES.md" "$D9/LICENSES" "$L/d9mt/"
  cp "$D9/bridge/LICENSE" "$D9/bridge/COPYING.LIB" "$L/d9mt/bridge/"
fi

mkdir -p "$L/mullion"
for f in LICENSE LICENSE-LLVM.txt SOURCE VERSION; do
  [ ! -f "$MULLION/$f" ] || cp "$MULLION/$f" "$L/mullion/"
done
[ ! -d "$MULLION/licenses" ] || cp -R "$MULLION/licenses" "$L/mullion/"

wine_licenses() { # <winemac|ntdll>: Wine's licenses and the patches
  local patches p
  patches="$(pin_val "scripts/build-$1.sh" PATCHES)"
  mkdir -p "$L/$1"
  cp "prebuilt/$1/COPYING.LIB" "prebuilt/$1/LICENSE" "prebuilt/$1/VERSION" "$L/$1/"
  for p in $patches; do cp "patches/$p.patch" "$L/$1/"; done
}
if [ "$HAS_WM" -eq 1 ]; then wine_licenses winemac; fi
if [ "$HAS_NT" -eq 1 ]; then wine_licenses ntdll; fi

for c in wine/ntdll wine/macdrv fex d9mt mullion; do
  mkdir -p "$L/arm64/${c##*/}"
  for f in VERSION LICENSE COPYING.LIB NOTICES THIRD_PARTY_NOTICES.md LICENSES bridge; do
    [ ! -e "$A/$c/$f" ] || cp -R "$A/$c/$f" "$L/arm64/${c##*/}/"
  done
done

cat >"$L/README.txt" <<EOF
SWG on Mac $APP_VERSION - licenses

SWG on Mac's own code (the SwiftUI app, swg.sh, collect-logs.sh, wine-wrapper.sh, hold-launcher,
setsid-exec): zlib license, see SWG-on-Mac-LICENSE.txt.

Sparkle $SPARKLE_VERSION (app updates), https://sparkle-project.org: MIT-style license, see
sparkle/LICENSE.

Fonts/: Unbounded (https://github.com/googlefonts/unbounded) and JetBrains Mono
(https://github.com/JetBrains/JetBrainsMono), unmodified: SIL Open Font License 1.1, see
fonts/Unbounded-OFL.txt and fonts/JetBrainsMono-OFL.txt.

Bundled graphics drivers (Mullion and, when included in this bundle, d9mt) and Wine driver patches
(winemac, ntdll) carry their respective licenses in subdirectories here and in THIRD_PARTY_NOTICES.md.

components-arm64/ (used on macOS 27 and later): ARM64 builds of Wine's ntdll and Mac driver, FEX,
d9mt and Mullion. Their licenses are in arm64/ and in THIRD_PARTY_NOTICES.md.

Not included in this app: the Wine engines (downloaded on demand: CrossOver from jdrly/wine-engine
on macOS 26, Mach9 $mach9_ver from athei/mach9 on macOS 27 and later), Microsoft d3dx9_31.dll
(downloaded on demand for DirectX 9 servers), and any SWG server's launcher, game client, or game
assets.
EOF

# Write app.properties and VERSIONS
printf 'version=%s\nchannel=%s\nauthor=%s\ngithub=%s\nrepo=%s\n' \
  "$APP_VERSION" "$CHANNEL" "$APP_AUTHOR" "$GITHUB_URL" "$REPO_URL" >"$R/app.properties"

SOURCE="unknown"
if tree="$(git -C "$ROOT" rev-parse -q --verify 'HEAD^{tree}' 2>/dev/null)" && changes="$(git -C "$ROOT" status --porcelain)"; then
  if [ -z "$changes" ]; then SOURCE="$tree clean"; else SOURCE="$tree changed"; fi
fi

d9_ver="none"
[ "$HAS_D9" -eq 0 ] || d9_ver="$(cat "$D9/VERSION")"
if [ -n "$MULLION_LOCAL" ]; then
  # shellcheck disable=SC2086 # MULLION_FILES is whitespace-separated paths
  mullion_ver="local-$(cd "$R/mullion" && shasum -a 256 VERSION $MULLION_FILES | shasum -a 256 | cut -c1-12)"
else
  mullion_ver="${MULLION_COMMIT:0:7}"
fi
engine_id="$(sed -n 's/^ENGINE_ID="\([^"]*\)"$/\1/p' src/swg.sh | head -n 1 || true)"
engine_id="${engine_id:-unknown}"

arm64_ver() { # <component>: its short commit, or what replaces the pinned build
  local commit
  if [ -e "$A/STANDIN" ]; then echo standin; return 0; fi
  if [ -e "$A/LOCAL" ]; then echo local; return 0; fi
  commit="$(sed -n 's/^commit: //p' "$A/$1/VERSION" | head -n 1)"
  [[ $commit =~ ^[0-9a-f]{40}$ ]] || { echo "components-arm64/$1/VERSION names no commit" >&2; return 1; }
  echo "${commit:0:7}"
}
d9_arm64_ver="$(arm64_ver d9mt)"
mullion_arm64_ver="$(arm64_ver mullion)"
fex_ver="$(arm64_ver fex)"
wine_arm64_ver="$(arm64_ver wine/ntdll)"

printf 'app %s\nd9mt %s\nmullion %s\nengine %s\nsparkle %s\nsdk %s\nsource %s\n' \
  "$APP_VERSION" "$d9_ver" "$mullion_ver" "$engine_id" "$SPARKLE_VERSION" "$sdk" "$SOURCE" \
  >"$R/VERSIONS"
printf 'mach9 %s\nd9mt-arm64 %s\nmullion-arm64 %s\nfex %s\nwine-arm64 %s\n' \
  "$mach9_ver" "$d9_arm64_ver" "$mullion_arm64_ver" "$fex_ver" "$wine_arm64_ver" >>"$R/VERSIONS"

# Compile Liquid Glass icon (Assets.car + AppIcon.icns) from src/AppIcon.icon
icon="$CACHE/AppIcon"
rm -rf "$icon"
mkdir -p "$icon"
xcrun actool "$ROOT/src/AppIcon.icon" --compile "$icon" --platform macosx \
  --minimum-deployment-target "$MACOS_MIN" \
  --app-icon AppIcon --output-partial-info-plist "$icon/partial.plist" >"$icon/actool.txt" 2>&1 ||
  { cat "$icon/actool.txt" >&2; exit 1; }
[ -f "$icon/Assets.car" ] && [ -f "$icon/AppIcon.icns" ] || { cat "$icon/actool.txt" >&2; exit 1; }
cp "$icon/Assets.car" "$icon/AppIcon.icns" "$R/"

# Ad-hoc codesign inside out (release signing & notarization happen separately)
xattr -cr "$APP"
for h in "$R/helpers/"*; do
  codesign --force --sign - "$h"
done
for so in "$R/d9mt/winemetal.so" "$R/mullion/x86_64-unix/winemetal.so" "$R/wine/winemac.so" "$R/wine/ntdll.so"; do
  [ ! -f "$so" ] || codesign --force --sign - "$so"
done
if [ ! -e "$A/STANDIN" ]; then
  while IFS= read -r -d '' so; do
    codesign --force --sign - "$so"
  done < <(find "$A" -name '*.so' -type f -print0)
fi
fw="$APP/Contents/Frameworks/Sparkle.framework"
for f in "$fw/Versions/B/Autoupdate" "$fw/Versions/B/Updater.app" "$fw"; do
  codesign --force --sign - "$f"
done
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1))"

if [ "${1:-}" = "--install" ]; then
  rm -rf "/Applications/SWG on Mac.app"
  ditto "$APP" "/Applications/SWG on Mac.app"
  echo "Installed to /Applications/SWG on Mac.app"
fi
