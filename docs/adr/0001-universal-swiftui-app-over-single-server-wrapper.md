---
status: accepted
date: 2026-12-06
deciders: Jan Drlý
---

# Ship an own native SwiftUI app (modeled after SWTOR on Mac) that works universally across SWG servers

## Context

`jdrly/swgl-on-mac` proved that Star Wars Galaxies runs well on Apple Silicon Macs via Wine,
`d9mt`, Microsoft `d3dx9_31.dll`, Game Mode and patched `winemac` mouse-look. However, SWGL on Mac
had no main window of its own: it bundled Azul Zulu 8 + JavaFX and launched SWG Legends' official
Java launcher directly, injecting macOS menus through Objective-C/JNI. That design hard-coded the
app to a single SWG community server (`SWGLegendsLauncher.exe`).

Players have requested running other SWG community servers on macOS — starting with **SWG
Restoration** and **SWG Infinity** — which ship Windows launchers built on completely different
stacks (NSIS web installers, Tauri/WebView2, etc.) and different client builds.

Meanwhile, `jdrly/swtor-on-mac` established a clean native SwiftUI app architecture (`src/native/`
communicating with shell backend logic over `@phase`/`@step` lines, with Settings, Sparkle updates,
sandbox testing and Collect Logs).

## Decision

SWG on Mac is built on SWGL on Mac's SWG compatibility foundation, but ships **its own native
SwiftUI macOS application** modeled after SWTOR on Mac:

- The app owns the main window, server instance management, engine setup, Settings, Collect Logs
  and Sparkle updates.
- Players are not locked into one SWG server: the app can host and launch arbitrary SWG server
  installers, launchers and clients without bundling or hard-coding a single server's launcher
  runtime.
- SWG on Mac never modifies, redistributes or commits any SWG server's launcher, installer, game
  client or game assets.

## Consequences

- One app and one release pipeline serve the broader SWG community on macOS instead of forking a
  bespoke wrapper per server.
- Because server launchers are diverse (NSIS, Tauri/WebView2, Electron, JavaFX, .NET), the app
  cannot assume a single native macOS launcher runtime like Zulu 8; Windows launchers will run
  under Wine unless a server specifically benefits from native handling.
- The app must handle multi-server state cleanly (prefixes, settings, driver selection, logs,
  per-server quirks) rather than assuming one `Game/` and one `Prefix/` directory.

## Alternatives considered

- **Fork `swgl-on-mac` per server (one app per SWG server):** Duplicates app scaffolding, Wine
  engine management, driver pins, signing, notarization and Sparkle feeds for every server.
- **Keep `swgl-on-mac`'s JavaFX wrapper and add server plugins inside it:** Only works for Java
  launchers; cannot run Windows-only NSIS/Tauri/Electron launchers such as SWG Restoration or SWG
  Infinity.

## Open questions

- Exact server instance layout (dedicated Wine prefix per server vs shared prefix) and whether
  optional presets coexist with a generic "install from any `.exe` / folder" flow.
- Whether SWG Legends' native Zulu 8 JavaFX path is kept optional or replaced by running its
  launcher through the universal flow.
