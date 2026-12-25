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
#   Contents/Resources/mullion/             pinned Mullion (bundled when MULLION_* pins exist)
#   Contents/Resources/wine/                patched winemac/ntdll (bundled when prebuilt/ exists)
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
#   SWG_ON_MAC_REQUIRE_DRIVERS=1      fail if prebuilt d9mt/winemac/ntdll/Mullion artifacts are absent
#
# Runs under macOS's /bin/bash 3.2.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$PWD"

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
  else
    echo "$((x - 1)).9999.9999.$((1000 + n))"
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

# Pinned Sparkle 2 release (bump version and SHA-256 together).
SPARKLE_VERSION="2.10.0"
SPARKLE_URL="https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
SPARKLE_SHA256="c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c"

fetch() {
  local url=$1 sha=$2 dir="$CACHE/$2" file got
  file="$dir/$(basename "$url")"
  if [ ! -f "$file" ]; then
    mkdir -p "$dir" || return 1
    echo "Downloading $url" >&2
    curl -fL --progress-bar -o "$file.part" "$url" || { rm -f "$file.part"; return 1; }
    got="$(shasum -a 256 "$file.part" | cut -d' ' -f1)" || { rm -f "$file.part"; return 1; }
    [ "$got" = "$sha" ] || { echo "SHA-256 mismatch for $url (expected $sha, got ${got:-none})" >&2; rm -f "$file.part"; return 1; }
    mv "$file.part" "$file" || return 1
  else
    got="$(shasum -a 256 "$file" | cut -d' ' -f1)" || return 1
    [ "$got" = "$sha" ] || { echo "SHA-256 mismatch for $file (expected $sha, got ${got:-none})" >&2; return 1; }
  fi
  echo "$file"
}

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

# Optional driver / Wine overlay artifacts (bundled whenever present in the repository;
# strict mode SWG_ON_MAC_REQUIRE_DRIVERS=1 enforces all of them for release builds).
D9="prebuilt/d9mt"
HAS_D9=0
if [ -d "$D9" ]; then
  for f in d3d9.dll winemetal.so VERSION LICENSE; do
    [ -f "$D9/$f" ] || { echo "Incomplete $D9: missing $D9/$f" >&2; exit 1; }
  done
  HAS_D9=1
elif [ -n "$REQUIRE_DRIVERS" ]; then
  echo "Missing $D9 (SWG_ON_MAC_REQUIRE_DRIVERS=1)" >&2
  exit 1
else
  echo "Note: $D9 not present yet; skipping bundled d9mt binaries."
fi

WM="prebuilt/winemac"
HAS_WM=0
WINEMAC_FILES="winemac.so x86_64-windows/winemac.drv i386-windows/winemac.drv"
WINEMAC_PATCHES=""
if [ -d "$WM" ]; then
  for f in $WINEMAC_FILES VERSION COPYING.LIB LICENSE; do
    [ -f "$WM/$f" ] || { echo "Incomplete $WM: missing $WM/$f" >&2; exit 1; }
  done
  if [ -f scripts/build-winemac.sh ]; then
    WINEMAC_PATCHES="$(sed -n 's/^PATCHES="\(.*\)"$/\1/p' scripts/build-winemac.sh || true)"
    for p in $WINEMAC_PATCHES; do
      [ ! -f "patches/$p.patch" ] || grep -q "patches/$p.patch sha256 $(shasum -a 256 "patches/$p.patch" | cut -d' ' -f1)" "$WM/VERSION" || {
        echo "$WM was not built from current patches/$p.patch; run scripts/build-winemac.sh" >&2
        exit 1
      }
    done
  fi
  HAS_WM=1
elif [ -n "$REQUIRE_DRIVERS" ]; then
  echo "Missing $WM (SWG_ON_MAC_REQUIRE_DRIVERS=1)" >&2
  exit 1
else
  echo "Note: $WM not present yet; skipping bundled winemac driver."
fi

NT="prebuilt/ntdll"
HAS_NT=0
NTDLL_PATCHES=""
if [ -d "$NT" ]; then
  for f in ntdll.so VERSION COPYING.LIB LICENSE; do
    [ -f "$NT/$f" ] || { echo "Incomplete $NT: missing $NT/$f" >&2; exit 1; }
  done
  NTDLL_PATCHES="$(sed -n 's/^PATCHES="\(.*\)"$/\1/p' scripts/build-ntdll.sh)"
  [ -n "$NTDLL_PATCHES" ] || { echo "scripts/build-ntdll.sh names no PATCHES" >&2; exit 1; }
  for p in $NTDLL_PATCHES; do
    [ -f "patches/$p.patch" ] || { echo "Missing patches/$p.patch" >&2; exit 1; }
    grep -q "patches/$p.patch sha256 $(shasum -a 256 "patches/$p.patch" | cut -d' ' -f1)" "$NT/VERSION" || {
      echo "$NT was not built from current patches/$p.patch; run scripts/build-ntdll.sh" >&2
      exit 1
    }
  done
  HAS_NT=1
elif [ -n "$REQUIRE_DRIVERS" ]; then
  echo "Missing $NT (SWG_ON_MAC_REQUIRE_DRIVERS=1)" >&2
  exit 1
else
  echo "Note: $NT not present yet; skipping bundled ntdll.so (the engine's own has the msync alert_fd bug)."
fi

# Mullion (DirectX 12 driver, macOS 26.4+): bundled if MULLION_* pins exist in src/swg.sh
# or SWG_ON_MAC_MULLION_DIR is provided for a development build.
MULLION_COMMIT="$(sed -n 's/^MULLION_COMMIT=//p' src/swg.sh | tr -d '"' || true)"
MULLION_URL="$(sed -n 's/^MULLION_URL=//p' src/swg.sh | tr -d '"' || true)"
MULLION_SHA256="$(sed -n 's/^MULLION_SHA256=//p' src/swg.sh | tr -d '"' || true)"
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
' src/swg.sh || true)"
HAS_MULLION=0
MULLION=""
MULLION_LOCAL=""
if [ -n "${SWG_ON_MAC_MULLION_DIR:-}" ]; then
  [ "$CHANNEL" != release ] || { echo "SWG_ON_MAC_MULLION_DIR is for development builds only" >&2; exit 1; }
  [ -d "$SWG_ON_MAC_MULLION_DIR" ] || { echo "Missing SWG_ON_MAC_MULLION_DIR: $SWG_ON_MAC_MULLION_DIR" >&2; exit 1; }
  MULLION="$SWG_ON_MAC_MULLION_DIR"
  MULLION_LOCAL=1
  HAS_MULLION=1
  echo "Using local Mullion from $MULLION (development build)"
elif [ -n "$MULLION_COMMIT" ] && [ -n "$MULLION_URL" ] && [ -n "$MULLION_SHA256" ] && [ -n "$MULLION_FILES" ]; then
  MULLION="$CACHE/mullion-$MULLION_COMMIT"
  if [ ! -f "$MULLION/VERSION" ]; then
    mullion_txz="$(fetch "$MULLION_URL" "$MULLION_SHA256")"
    rm -rf "$MULLION.part" && mkdir -p "$MULLION.part"
    tar -xJf "$mullion_txz" -C "$MULLION.part"
    rm -rf "$MULLION" && mv "$MULLION.part" "$MULLION"
  fi
  HAS_MULLION=1
elif [ -n "$REQUIRE_DRIVERS" ]; then
  echo "src/swg.sh is missing MULLION_* pin lines (SWG_ON_MAC_REQUIRE_DRIVERS=1)" >&2
  exit 1
else
  echo "Note: Mullion pins not present in src/swg.sh yet; skipping bundled Mullion."
fi

if [ "$HAS_MULLION" -eq 1 ]; then
  if [ -z "$MULLION_FILES" ]; then
    MULLION_FILES="x86_64-windows/d3d10core.dll x86_64-windows/d3d11.dll x86_64-windows/d3d12.dll x86_64-windows/d3d12core.dll x86_64-windows/dxgi.dll x86_64-windows/winemetal.dll x86_64-unix/winemetal.so"
  fi
  for f in $MULLION_FILES VERSION; do
    [ -f "$MULLION/$f" ] || { echo "Missing $MULLION/$f (Mullion)" >&2; exit 1; }
  done
  if [ -z "$MULLION_LOCAL" ]; then
    mullion_ver_commit="$(sed -n 's/^commit: //p' "$MULLION/VERSION" 2>/dev/null || true)"
    [ "$mullion_ver_commit" = "$MULLION_COMMIT" ] || {
      echo "Mullion VERSION commit (${mullion_ver_commit:-none}) does not match MULLION_COMMIT ($MULLION_COMMIT)" >&2
      exit 1
    }
  fi
fi

echo "Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
R="$APP/Contents/Resources"

sed -e "s/@VERSION@/$APP_VERSION/g" -e "s/@BUILD@/$BUNDLE_VERSION/g" -e "s/@CHANNEL@/$CHANNEL/g" \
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
  for f in d3d9.dll d3d9-x64.dll winemetal.dll winemetal64.dll winemetal32.dll VERSION; do
    [ ! -f "$D9/$f" ] || install -m 644 "$D9/$f" "$R/d9mt/$f"
  done
  install -m 755 "$D9/winemetal.so" "$R/d9mt/winemetal.so"
fi

# Bundle Mullion when present
if [ "$HAS_MULLION" -eq 1 ]; then
  mkdir -p "$R/mullion/x86_64-windows" "$R/mullion/x86_64-unix"
  for f in $MULLION_FILES; do
    case "$f" in *.so) mode=755 ;; *) mode=644 ;; esac
    install -m "$mode" "$MULLION/$f" "$R/mullion/$f"
  done
  install -m 644 "$MULLION/VERSION" "$R/mullion/VERSION"
  if [ -n "$MULLION_LOCAL" ]; then
    # shellcheck disable=SC2086 # MULLION_FILES is whitespace-separated paths
    ( cd "$R/mullion" && shasum -a 256 VERSION $MULLION_FILES | shasum -a 256 | cut -d' ' -f1 ) >"$R/mullion/LOCAL"
  fi
fi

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
L="$R/Licenses"
mkdir -p "$L/sparkle" "$L/fonts"
cp LICENSE "$L/SWG-on-Mac-LICENSE.txt"
[ ! -f THIRD_PARTY_NOTICES.md ] || cp THIRD_PARTY_NOTICES.md "$L/THIRD_PARTY_NOTICES.md"
cp "$SPARKLE/LICENSE" "$L/sparkle/LICENSE"
cp src/fonts/Unbounded-OFL.txt src/fonts/JetBrainsMono-OFL.txt "$L/fonts/"

if [ "$HAS_D9" -eq 1 ]; then
  mkdir -p "$L/d9mt"
  for f in LICENSE THIRD_PARTY_NOTICES.md; do
    [ ! -f "$D9/$f" ] || cp "$D9/$f" "$L/d9mt/"
  done
  [ ! -d "$D9/LICENSES" ] || cp -R "$D9/LICENSES" "$L/d9mt/"
  if [ -d "$D9/bridge" ]; then
    mkdir -p "$L/d9mt/bridge"
    for f in LICENSE COPYING.LIB; do
      [ ! -f "$D9/bridge/$f" ] || cp "$D9/bridge/$f" "$L/d9mt/bridge/"
    done
  fi
fi

if [ "$HAS_MULLION" -eq 1 ]; then
  mkdir -p "$L/mullion"
  for f in LICENSE LICENSE-LLVM.txt SOURCE VERSION; do
    [ ! -f "$MULLION/$f" ] || cp "$MULLION/$f" "$L/mullion/"
  done
  [ ! -d "$MULLION/licenses" ] || cp -R "$MULLION/licenses" "$L/mullion/"
fi

if [ "$HAS_WM" -eq 1 ]; then
  mkdir -p "$L/winemac"
  cp "$WM/COPYING.LIB" "$WM/LICENSE" "$WM/VERSION" "$L/winemac/"
  for p in $WINEMAC_PATCHES; do
    [ ! -f "patches/$p.patch" ] || cp "patches/$p.patch" "$L/winemac/"
  done
fi

if [ "$HAS_NT" -eq 1 ]; then
  mkdir -p "$L/ntdll"
  cp "$NT/COPYING.LIB" "$NT/LICENSE" "$NT/VERSION" "$L/ntdll/"
  for p in $NTDLL_PATCHES; do
    [ ! -f "patches/$p.patch" ] || cp "patches/$p.patch" "$L/ntdll/"
  done
fi

cat >"$L/README.txt" <<EOF
SWG on Mac $APP_VERSION - licenses

SWG on Mac's own code (the SwiftUI app, swg.sh, collect-logs.sh, wine-wrapper.sh, hold-launcher,
setsid-exec): zlib license, see SWG-on-Mac-LICENSE.txt.

Sparkle $SPARKLE_VERSION (app updates), https://sparkle-project.org: MIT-style license, see
sparkle/LICENSE.

Fonts/: Unbounded (https://github.com/googlefonts/unbounded) and JetBrains Mono
(https://github.com/JetBrains/JetBrainsMono), unmodified: SIL Open Font License 1.1, see
fonts/Unbounded-OFL.txt and fonts/JetBrainsMono-OFL.txt.

Bundled graphics drivers (d9mt, Mullion) and Wine driver patches (winemac, ntdll), when included
in this bundle, carry their respective licenses in subdirectories here and in THIRD_PARTY_NOTICES.md.

Not included in this app: the Wine engine (downloaded on demand from jdrly/wine-engine), Microsoft
d3dx9_31.dll (downloaded on demand for DirectX 9 servers), and any SWG server's launcher, game
client, or game assets.
EOF

# Write app.properties and VERSIONS
feed_url="$(plutil -extract SUFeedURL raw src/Info.plist)"
printf 'version=%s\nbuild=%s\nchannel=%s\nauthor=%s\ngithub=%s\nrepo=%s\nfeed=%s\n' \
  "$APP_VERSION" "$BUNDLE_VERSION" "$CHANNEL" "$APP_AUTHOR" "$GITHUB_URL" "$REPO_URL" "$feed_url" \
  >"$R/app.properties"

if tree="$(git -C "$ROOT" rev-parse -q --verify 'HEAD^{tree}' 2>/dev/null)"; then
  if [ -z "$(git -C "$ROOT" status --porcelain 2>/dev/null)" ]; then
    SOURCE="$tree clean"
  else
    SOURCE="$tree changed"
  fi
else
  SOURCE="unknown"
fi

d9_ver="none"
[ "$HAS_D9" -eq 0 ] || d9_ver="$(cat "$D9/VERSION")"
mullion_ver="none"
if [ "$HAS_MULLION" -eq 1 ]; then
  if [ -n "$MULLION_LOCAL" ]; then
    mullion_ver="local-$(cut -c1-12 "$R/mullion/LOCAL")"
  else
    mullion_ver="${MULLION_COMMIT:0:7}"
  fi
fi
engine_id="$(sed -n 's/^ENGINE_ID="\([^"]*\)"$/\1/p' src/swg.sh | head -n 1 || true)"
engine_id="${engine_id:-unknown}"

printf 'app %s\nd9mt %s\nmullion %s\nengine %s\nsparkle %s\nsdk %s\nsource %s\n' \
  "$APP_VERSION" "$d9_ver" "$mullion_ver" "$engine_id" "$SPARKLE_VERSION" "$sdk" "$SOURCE" \
  >"$R/VERSIONS"

# Compile Liquid Glass icon (Assets.car + AppIcon.icns) from src/AppIcon.icon
icon="$CACHE/AppIcon"
rm -rf "$icon"
mkdir -p "$icon"
min_os="$(plutil -extract LSMinimumSystemVersion raw src/Info.plist)"
xcrun actool "$ROOT/src/AppIcon.icon" --compile "$icon" --platform macosx \
  --minimum-deployment-target "$min_os" \
  --app-icon AppIcon --output-partial-info-plist "$icon/partial.plist" >"$icon/actool.txt"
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
