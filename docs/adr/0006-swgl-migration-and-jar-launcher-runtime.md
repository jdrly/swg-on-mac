---
status: accepted
date: 2026-12-27
deciders: Jan Drlý
---

# Migrate SWGL on Mac players inside SWG on Mac, and run JAR launchers in Java downloaded on demand

## Context

SWGL on Mac wraps the SWG Legends launcher and is locked to that one server. I want its players to
move to SWG on Mac without downloading the game again. The first plan did it from the SWGL on Mac
side: a Sparkle update that replaces the app with one that has another bundle identifier, or a last
SWGL on Mac version that installs the new app from a DMG and hands over to it. Both are fragile, and
both have to work the first time on every player's Mac.

SWG Legends' launcher is also a special case. `SWGLegendsLauncher.exe` is a JAR inside an `.exe`, and
the download doesn't include the Windows Java runtime it needs. SWGL on Mac runs the JAR in a native
Java 8 with JavaFX that it bundles.

## Decision

### Migration

- **SWG on Mac does all of it.** `swg.sh status` reports a readable
  `~/Library/Application Support/SWGLonMac/Game` with an `.exe` in it, until it is migrated, linked or
  dismissed. `app.json` gets the optional boolean `swglMigrationDismissed` (default `false`), and its
  `schemaVersion` stays 1. SWGL on Mac needs no new version.
- **The result is an ordinary managed server instance.** `swg.sh migrate-swgl` copies the game folder
  into `servers/<id>/game/`, with `source: "installer"` and a fresh isolated prefix on the active
  engine. If a step up to the prefix setup fails, the new folder is removed.
- **SWGL on Mac stays as it is.** Migration only reads its folders. Going back means opening the old app.
- **Clone first, copy second.** On one APFS volume the copy is a copy-on-write clone. Otherwise it is a
  full copy, made only if 1 GiB stays free after it. Links that lead out of the game folder are left
  out with a warning, because the new server could change the original files through them.
- **Settings are read as text.** SWGL on Mac sources its `settings.conf` as shell code. Here only known
  `KEY=value` lines count, and nothing in the file runs. `wined3d` becomes d9mt with a warning. d9mt's
  memory profile is `unlimited`, as in SWGL on Mac.
- **The D3DX download is reused** if its SHA-256 matches the pinned one.
- **The player signs in once.** The saved login is tied to the old prefix (Windows DPAPI). I don't move
  it between prefixes and engines.

[ADR 0004](0004-server-instance-model-and-on-disk-layout.md) still applies to *Link Existing Folder*,
which never reads SWGL on Mac's settings or copies its files.

### JAR launchers

- **Detected by content, not by server.** A server launcher whose `.exe` holds a JAR manifest with a
  valid `Main-Class`, without `lib/jre/` beside it, runs in native Java. With `lib/jre/`, and for every
  other program, Wine runs it as before.
- **Java is downloaded on demand.** Azul Zulu 8 with JavaFX for arm64, the build SWGL on Mac proved, is
  pinned by SHA-256 in `src/swg.sh` and unpacked into `engines/`. All servers share it.
- **Two small scripts per server connect it to Wine.** `servers/<id>/runtime/bin/` comes first in the
  launcher's `PATH`. `wine` there starts the game client through `wine-wrapper.sh` in the server's
  prefix, with its output in a log so it can't block on the launcher's pipe. A script with the
  launcher's own name opens it again after it updated itself.

## Consequences

- Players move with one click, and a failed or unwanted migration costs them nothing.
- Without a clone the game takes its space twice until the player removes SWGL on Mac, and a clone
  grows too as either copy is patched. The two installs don't share later patches or settings.
- Players have to sign in again and rebuild their shader caches.
- The first start of a JAR launcher downloads 92 MB. Other players never do.
- Azul's download has to stay available at the pinned address. A new pin needs an app update.
- When a JAR launcher restarts itself, the new one is not a child of SWG on Mac, so the app doesn't
  show that server as running until the next launch from the app.
- The launcher runs without the menus SWGL on Mac added to it through `javac` and JNI code.

## Alternatives considered

- **A Sparkle update that turns SWGL on Mac into SWG on Mac:** It swaps the bundle identifier in
  place, which breaks the app's identity for macOS permissions, the Dock and later updates, and a
  mistake there leaves the player without either app.
- **SWGL on Mac 0.1.4 that installs SWG on Mac from its DMG and talks to it:** Two apps, a private
  protocol between them and a release that only exists to retire itself, for something SWG on Mac can
  see on disk.
- **Bundle the JRE in `SWG on Mac.app`:** It adds 92 MB to every download and update, for a runtime
  most servers don't use, and I would have to redistribute and sign it.
- **Only offer *Link Existing Folder*:** It takes no space, but both apps would then patch and configure
  the same files.

## Open questions

- The migration, the clone and the Java launcher are tested on Linux with stand-ins. A Mac with a real
  SWGL on Mac install still has to confirm them.
