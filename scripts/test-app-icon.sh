#!/bin/bash
# The game's icon and name in the app's Mac driver, tested without Wine or macOS: needs only a C
# compiler ($CC). Cuts two functions out of patches/winemac-app-icon.patch and builds them:
# - swg_app_icon_path: a readable file, a missing one, an empty SWG_APP_ICON and none
# - swg_set_app_identity on a stand-in LaunchServices: what it sets for a readable, a missing, an
#   empty and no SWG_APP_BUNDLE, and nothing when a part of LaunchServices is missing
# It also checks that the patch sets the identity before the process becomes a foreground app: the
# Dock reads it only then. Each check runs again on a control that is wrong, which must fail.
set -euo pipefail
cd "$(dirname "$0")/.."
PATCH=patches/winemac-app-icon.patch
work="$(mktemp -d "${TMPDIR:-/tmp}/swg-app-icon.XXXXXX")"
trap 'rm -rf "$work"' EXIT

cut_out() { sed -n "/^+static .*$1(.*)\$/,/^+}\$/s/^+//p" "$PATCH"; }
build() { "${CC:-cc}" -std=gnu99 -Wall -Wextra -Werror -o "$work/$1" "$work/$1.c"; }

{
  printf '#include <stdio.h>\n#include <stdlib.h>\n#include <unistd.h>\n'
  cut_out swg_app_icon_path
  printf 'int main(void) { const char *p = swg_app_icon_path(); puts(p ? p : "none"); return 0; }\n'
} >"$work/icon.c"
sed 's/ && !access(path, R_OK)//' "$work/icon.c" >"$work/icon-control.c"

{
  cat <<'EOF_C'
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#define RTLD_LAZY 1
#define RTLD_LOCAL 4
#define CFSTR(s) s
#define kCFStringEncodingUTF8 0
typedef const void *CFTypeRef, *CFStringRef, *CFDictionaryRef;
static const char *missing;
static CFStringRef key = "name";
static int retained;
static CFTypeRef get_asn_stub(void) { return strcmp(missing, "asn") ? "asn" : NULL; }
static int32_t set_item_stub(int32_t session, CFTypeRef asn, CFStringRef k, CFTypeRef value, CFDictionaryRef *info)
{
    if (session != -2 || strcmp(asn, "asn") || info) printf("wrong call ");
    printf("%s=%s;", (const char *)k, (const char *)value);
    return 0;
}
static void *dlopen(const char *path, int mode) { (void)path; (void)mode; return strcmp(missing, "lib") ? &retained : NULL; }
static void *dlsym(void *lib, const char *name)
{
    (void)lib;
    if (!strcmp(missing, name)) return NULL;
    if (!strcmp(name, "_LSGetCurrentApplicationASN")) return (void *)get_asn_stub;
    if (!strcmp(name, "_LSSetApplicationInformationItem")) return (void *)set_item_stub;
    return strcmp(name, "_kLSDisplayNameKey") ? NULL : (void *)&key;
}
static CFStringRef CFStringCreateWithFileSystemRepresentation(void *alloc, const char *s) { (void)alloc; retained++; return s; }
static CFStringRef CFStringCreateWithCString(void *alloc, const char *s, int encoding) { (void)alloc; (void)encoding; retained++; return s; }
static void CFRelease(CFTypeRef value) { (void)value; retained--; }
EOF_C
  cut_out swg_set_app_identity
  cat <<'EOF_C'
int main(int argc, char **argv)
{
    missing = argc > 1 ? argv[1] : "";
    if (!strcmp(missing, "key")) key = NULL;
    swg_set_app_identity("SWG");
    puts(retained ? "leaked" : "");
    return 0;
}
EOF_C
} >"$work/identity.c"
sed '/^    if (!get_asn || /s/.*/    asn = get_asn();/' "$work/identity.c" >"$work/identity-control.c"
sed 's/ || access(bundle, R_OK | X_OK)//' "$work/identity.c" >"$work/bundle-control.c"

for t in icon identity; do build "$t"; build "$t-control"; done
build bundle-control
touch "$work/app.icns"
mkdir "$work/Game.app"

icon_ok() { # <program>
  [ "$(SWG_APP_ICON="$work/app.icns" "$1")" = "$work/app.icns" ] &&
    [ "$(SWG_APP_ICON="$work/missing.icns" "$1")" = none ] &&
    [ "$(SWG_APP_ICON="" "$1")" = none ] &&
    [ "$(env -u SWG_APP_ICON "$1")" = none ]
}
parts_ok() { # <program>
  local m
  for m in lib _LSGetCurrentApplicationASN _LSSetApplicationInformationItem _kLSDisplayNameKey key asn; do
    [ -z "$(SWG_APP_BUNDLE="$work/Game.app" SWG_APP_BUNDLE_ID=id "$1" "$m" 2>/dev/null || echo crashed)" ] || return 1
  done
}
bundle_ok() { # <program>
  [ "$(SWG_APP_BUNDLE="$work/Game.app" SWG_APP_BUNDLE_ID=id "$1")" = "name=SWG;LSBundlePath=$work/Game.app;CFBundleIdentifier=id;" ] &&
    [ "$(env -u SWG_APP_BUNDLE_ID SWG_APP_BUNDLE="$work/Game.app" "$1")" = "name=SWG;LSBundlePath=$work/Game.app;" ] &&
    [ "$(SWG_APP_BUNDLE="$work/missing.app" SWG_APP_BUNDLE_ID=id "$1")" = "name=SWG;" ] &&
    [ "$(SWG_APP_BUNDLE="" SWG_APP_BUNDLE_ID=id "$1")" = "name=SWG;" ] &&
    [ "$(env -u SWG_APP_BUNDLE SWG_APP_BUNDLE_ID=id "$1")" = "name=SWG;" ]
}
order_ok() { # <patch>
  awk '/^\+.*swg_set_app_identity\(\(CFStringRef\)appName\);/ { set = NR }
    /^ .*setActivationPolicy:NSApplicationActivationPolicyRegular\]/ { regular = NR }
    END { exit !(set && regular && set < regular) }' "$1"
}
awk '/^\+.*swg_set_app_identity\(\(CFStringRef\)appName\);/ { held = $0; next }
  { print } held != "" { print held; held = "" }' "$PATCH" >"$work/order-control.patch"

expect() { # <check> <subject> <control>
  "$1" "$2" || { echo "$1 failed" >&2; exit 1; }
  if "$1" "$3" 2>/dev/null; then echo "$1 passed on its control, which must fail" >&2; exit 1; fi
}
expect icon_ok "$work/icon" "$work/icon-control"
expect parts_ok "$work/identity" "$work/identity-control"
expect bundle_ok "$work/identity" "$work/bundle-control"
expect order_ok "$PATCH" "$work/order-control.patch"
echo "app icon and identity passed, their controls fail as they must"
