# SWG on Mac

A universal native macOS app for playing Star Wars Galaxies community servers on Apple Silicon
Macs.

> **SWG on Mac is an unofficial community project.** It is not made, endorsed or supported by any
> Star Wars Galaxies community server team, Daybreak, Lucasfilm or Disney. It does not ship or
> modify any server's launcher, game client or game assets.

## Status

**Active v0.1 development (2026-12-27).** The shell backend (`src/swg.sh`, `src/collect-logs.sh`,
`src/wine-wrapper.sh`), native SwiftUI macOS app (`src/native/`), Galactic Orbit Liquid Glass icon
(`src/AppIcon.icon/`), and macOS app bundle builder (`build.sh`) are implemented with CI checks
configured. The native ARM64EC + FEX engine path for macOS 27+ is wired through the build, the shell
backend, the Wine wrapper and the SwiftUI app, next to the x86_64 path for macOS 26. Live Mac
verification on test servers is in progress.

## Design overview

SWG on Mac combines the SWG foundation from
[SWGL on Mac](https://github.com/jdrly/swgl-on-mac) with the native SwiftUI app and dual-driver
architecture of [SWTOR on Mac](https://github.com/jdrly/swtor-on-mac):

- **Own native macOS app (universal across servers):** Unlike SWGL on Mac, which wrapped SWG
  Legends' Java launcher directly and locked the app to one server, SWG on Mac has its own
  SwiftUI window, Settings, log collector and Sparkle updater. Players can install and run
  different SWG servers without being tied to one server's launcher or runtime
  ([ADR 0001](docs/adr/0001-universal-swiftui-app-over-single-server-wrapper.md)).
- **Isolated per-server instances and Link Existing Folder:** Each SWG server gets its own isolated
  Wine prefix, shader caches and versioned JSON metadata (`instance.json`) kept separate from game
  files so prefixes can be reset or rebuilt across engine upgrades; players can add servers via a
  Windows installer or link an existing game folder (including an SWGL on Mac install) without
  moving or modifying it
  ([ADR 0004](docs/adr/0004-server-instance-model-and-on-disk-layout.md)).
- **One-click migration from SWGL on Mac:** SWG on Mac finds an existing SWGL on Mac install and
  copies its game files and settings into a server instance of its own. The SWGL on Mac install stays
  unchanged, and players sign in once in the launcher. Launchers that are a Java program inside an
  `.exe`, like SWG Legends', run in a native Java 8 with JavaFX, downloaded the first time one starts
  ([ADR 0006](docs/adr/0006-swgl-migration-and-jar-launcher-runtime.md)).
- **Both d9mt and Mullion graphics drivers:** SWG servers span DirectX 9 and DirectX 12 clients.
  SWG on Mac translates Direct3D 9 to Metal with [d9mt](https://github.com/jdrly/d9mt) and
  Direct3D 10/11/12 to Metal with [Mullion](https://github.com/jdrly/mullion), keeping both
  drivers direct-to-Metal without D3DMetal or Vulkan translation layers
  ([ADR 0002](docs/adr/0002-d9mt-and-mullion-graphics-drivers.md)).
- **One engine per macOS generation:** macOS 26 runs CrossOver 26.3 (x86_64) under Rosetta. macOS 27
  and later run [Mach9](https://github.com/athei/mach9), a native arm64 Wine that translates 32-bit
  and 64-bit Windows clients with FEX. Both engines are downloaded on demand; the app bundles the
  matching drivers and Wine fixes, pinned for arm64 in [`prebuilt.lock`](prebuilt.lock)
  ([ADR 0003](docs/adr/0003-x86-rosetta-for-macos-26-and-arm64-fex-from-macos-27.md),
  [ADR 0005](docs/adr/0005-macos-27-arm64-mach9-fex-and-prebuilt-lock.md)).
- **SWG compatibility baseline from SWGL on Mac:** Wine engine and prefix management, Microsoft
  `d3dx9_31.dll` handling for DirectX 9 shader compilation, patched Wine Mac driver (`GCMouse`
  raw mouse-look, physical keyboard option, native fullscreen, the game's icon and name in the Dock
  and Cmd+Tab), macOS Game Mode bundle and redacted Collect Logs.

## Initial test servers

Two requested SWG servers are staged locally in gitignored `work/test-servers/` on `jd-ai-server`
for initial compatibility analysis (never committed to git):

1. **SWG Restoration** (`SWG Restoration Install (1).exe`, v4.1.2, NSIS-3 web installer)
2. **SWG Infinity** (`Infinity-Launcher-Setup.exe`, v0.2.101, NSIS-3 Tauri installer with
   Sentinel anti-cheat components)

See [docs/TEST-SERVERS.md](docs/TEST-SERVERS.md) for verified static metadata and open Mac-side
checks.

## Documentation

- [AGENTS.md](AGENTS.md): repository rules and reference repos.
- [CONTEXT.md](CONTEXT.md): domain glossary.
- [docs/adr/index.md](docs/adr/index.md): Architecture Decision Records.
- [docs/TEST-SERVERS.md](docs/TEST-SERVERS.md): static inspection notes and Mac verification
  checklist for the initial test servers.
- [CONTRIBUTING.md](CONTRIBUTING.md): workflow, branches, commits and code review standards.

## License

The code in this repository is under the [zlib license](LICENSE). Any Wine patches added under
`patches/` modify Wine and stay under Wine's LGPL-2.1-or-later.
