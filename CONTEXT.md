# SWG on Mac domain context

The glossary of SWG on Mac, the universal macOS app that runs Star Wars Galaxies community server
launchers and game clients on Apple Silicon Macs with d9mt and Mullion. Use these terms in issues,
pull requests, code, log lines, the app's text and release notes.

This glossary defines **language, not implementation**. ADRs in [`docs/adr/`](docs/adr/index.md)
own the decisions, and the README describes the behaviour in detail. If a term you need is missing,
add it here in the same pull request and say so in the PR description. Every definition names its
source; what is not decided is marked _Open_.

## Servers and clients

**SWG server**
A community-run Star Wars Galaxies server (for example SWG Legends, SWG Restoration, SWG Infinity).
SWG on Mac is server-agnostic and never ships or modifies a server's launcher, client or game
assets ([ADR 0001](docs/adr/0001-universal-swiftui-app-over-single-server-wrapper.md)).
_Avoid_: "SWG" alone when a specific server is meant.

**Server launcher**
An SWG server's own Windows (or cross-platform) installer, patcher and login app (for example
SWG Restoration Launcher, Infinity Launcher, or SWG Legends Launcher). Different servers use
different runtimes (NSIS web installers, Tauri/WebView2, Electron, JavaFX, .NET).

**Game client**
A server's Star Wars Galaxies Windows executable (commonly `SwgClient_r.exe` or a server-specific
32-bit or 64-bit build), drawing with DirectX 9 or DirectX 12 depending on the server
([ADR 0002](docs/adr/0002-d9mt-and-mullion-graphics-drivers.md)).
_Avoid_: "the game" when the server launcher could be meant.

**Server instance**
One SWG server managed by SWG on Mac: its versioned metadata (`instance.json`), managed or linked
game folder, isolated Wine prefix, chosen graphics driver (d9mt or Mullion), server launcher (and
optional direct game client) entry point, per-server settings and isolated shader caches
([ADR 0001](docs/adr/0001-universal-swiftui-app-over-single-server-wrapper.md),
[ADR 0004](docs/adr/0004-server-instance-model-and-on-disk-layout.md)).

**Game folder**
The directory holding an SWG server's game files, exposed inside its Wine prefix as drive `S:\`. A
*managed game folder* lives inside SWG on Mac's server instance directory (`Run Installer`,
*SWGL on Mac migration*); a
*linked game folder* is an external directory owned by the player or another app such as SWGL on Mac
(`Link Existing Folder`) that SWG on Mac never moves, copies or deletes
([ADR 0004](docs/adr/0004-server-instance-model-and-on-disk-layout.md)).

**Direct game client**
An optional launch entry point in a server instance that starts a server's game client executable
directly instead of going through its server launcher
([ADR 0004](docs/adr/0004-server-instance-model-and-on-disk-layout.md)).

**Run Installer**
The flow that creates a new server instance (with an isolated prefix and managed game folder) and
runs a player-supplied Windows installer `.exe` inside it, or re-runs an installer inside an
existing server instance's prefix
([ADR 0004](docs/adr/0004-server-instance-model-and-on-disk-layout.md)).

**Link Existing Folder**
The onboarding flow that creates a new server instance backed by an existing external game folder
(including an SWGL on Mac `Game` folder) without moving, copying or modifying the original install
([ADR 0004](docs/adr/0004-server-instance-model-and-on-disk-layout.md)).
_Avoid_: "import" when it implies copying or moving game files.

**SWGL on Mac migration**
The one-click flow (`swg.sh migrate-swgl`) that copies an existing SWGL on Mac game folder and its
settings into a new managed server instance and leaves the SWGL on Mac install unchanged
([ADR 0006](docs/adr/0006-swgl-migration-and-jar-launcher-runtime.md)).
_Avoid_: "link", which shares the original folder, and "move".

**JAR launcher**
A server launcher that is a Java program (JAR) inside an `.exe`, without a Windows Java runtime beside
it, such as SWG Legends' `SWGLegendsLauncher.exe`. It runs in native Java instead of Wine, and starts
the game client in Wine ([ADR 0006](docs/adr/0006-swgl-migration-and-jar-launcher-runtime.md)).

## SWG on Mac's side

**SWG on Mac app**
The native SwiftUI macOS application (modeled after SWTOR on Mac's `src/native/`), owning the main
window, server management, Settings, Collect Logs and Sparkle updates
([ADR 0001](docs/adr/0001-universal-swiftui-app-over-single-server-wrapper.md)).

**Engine**
The Wine runtime that runs Windows server launchers and game clients, plus SWG on Mac's patched
Wine Mac driver (`winemac.so`, `winemac.drv`) and `ntdll` fixes where needed. On macOS 26 it is the
CrossOver 26.3 x86_64 WoW64 engine (`cx-26.3.0-8`, with `x87sidecar`) under Rosetta; on macOS 27+ it
is Mach9 ([ADR 0003](docs/adr/0003-x86-rosetta-for-macos-26-and-arm64-fex-from-macos-27.md),
[ADR 0005](docs/adr/0005-macos-27-arm64-mach9-fex-and-prebuilt-lock.md)).

**Mach9**
athei's native arm64 Wine for macOS 27+, [`athei/mach9`](https://github.com/athei/mach9), downloaded
on demand and overlaid with the ARM64 components
([ADR 0005](docs/adr/0005-macos-27-arm64-mach9-fex-and-prebuilt-lock.md)).

**FEX**
The translator that runs x86_64 (`libarm64ecfex`, Wine's `xtajit64.dll`) and 32-bit x86
(`libwow64fex`, `xtajit.dll`) Windows code inside Mach9, from my fork
[`jdrly/FEX`](https://github.com/jdrly/FEX)
([ADR 0005](docs/adr/0005-macos-27-arm64-mach9-fex-and-prebuilt-lock.md)).

**ARM64 components**
The arm64 builds of Wine's `ntdll` and Mac driver, FEX, d9mt and Mullion that replace Mach9's own.
`prebuilt.lock` pins them, `scripts/stage-components.sh` stages them, and the app ships them signed
in `components-arm64/` ([ADR 0005](docs/adr/0005-macos-27-arm64-mach9-fex-and-prebuilt-lock.md)).

**Prefix**
An isolated per-server-instance Wine prefix (`WINEPREFIX`) hosting one SWG server's Windows
environment, registry settings, D3DX DLLs and graphics driver overrides, stored separately from
game files and metadata so it can be reset or rebuilt across engine transitions
([ADR 0003](docs/adr/0003-x86-rosetta-for-macos-26-and-arm64-fex-from-macos-27.md),
[ADR 0004](docs/adr/0004-server-instance-model-and-on-disk-layout.md)).

**d9mt**
The Direct3D 9 to Metal graphics driver, Jan Drlý's fork of neo773's d9mt-v2,
[`jdrly/d9mt`](https://github.com/jdrly/d9mt), used for DirectX 9 SWG clients
([ADR 0002](docs/adr/0002-d9mt-and-mullion-graphics-drivers.md)).

**Mullion**
The Direct3D 10, 11 and 12 to Metal graphics driver, [`jdrly/mullion`](https://github.com/jdrly/mullion)
(fork of `dttdrv/mullion`), used for DirectX 12 SWG clients and bundled/signed inside the app
bundle following SWTOR on Mac's model
([ADR 0002](docs/adr/0002-d9mt-and-mullion-graphics-drivers.md)).
_Avoid_: "DXMT" for Mullion (DXMT is what Mullion builds on, not Mullion itself).

**D3DX**
Microsoft's Direct3D 9 helper library (such as `d3dx9_31.dll`), required by DirectX 9 SWG clients
to compile HLSL shaders that Wine's builtin rejects. Downloaded on demand from Microsoft /
winetricks mirror at runtime rather than redistributed in the app, as in SWGL on Mac.

**Java runtime**
Azul Zulu 8 with JavaFX for Apple Silicon, downloaded on demand into `engines/` for JAR launchers and
shared by all server instances ([ADR 0006](docs/adr/0006-swgl-migration-and-jar-launcher-runtime.md)).

**Game Mode bundle**
`Star Wars Galaxies.app`, a minimal bundle with `LSSupportsGameMode` assembled at run time around the
engine loader so macOS activates Game Mode for the game client (inherited from SWGL on Mac and SWTOR
on Mac). It carries SWG on Mac's icon for the Game Mode banner, and the patched Wine Mac driver shows
the game under its name and icon in the Dock and Cmd+Tab, with Game Mode off too. On Mach9 it holds
only the game's identity, without a copy of the loader
([ADR 0005](docs/adr/0005-macos-27-arm64-mach9-fex-and-prebuilt-lock.md)).

**Raw mouse-look**
While the game hides the pointer to turn the camera, the patched Wine Mac driver delivers mouse
deltas from `GCMouse` on a dedicated input thread and keeps the macOS pointer frozen, avoiding
cursor-warp stutter (inherited from SWGL on Mac and SWTOR on Mac).

**Debug Logging**
The troubleshooting setting that enables detailed Wine, d9mt and Mullion diagnostics for the next
session at some performance cost; off by default in release builds.

**Collect Logs**
*SWG on Mac > Collect Logs…*: a sanitized zip archive of app, Wine and driver logs plus system
info, with account names, passwords, emails, usernames and serial numbers stripped or redacted.

**Sandbox**
An isolated test run (`SWG_ON_MAC_ROOT`) where all paths (app support, prefixes, logs, caches and
per-user temp/cache directories) live under a temporary root directory so tests never touch a real
install ([ADR 0004](docs/adr/0004-server-instance-model-and-on-disk-layout.md)).

## Releases

**Release**
A signed, notarized version `X.Y.Z` on GitHub Releases, offered as an update through the Sparkle
feed.

**Development build**
A test build `X.Y.Z-dev.N`, published only as a GitHub pre-release, never in the Sparkle feed.
_Avoid_: "beta", "nightly".

**Feed**
`appcast.xml` on the latest GitHub release, signed with Sparkle's EdDSA key.
_Avoid_: "update server".

## Open

- Server launcher runtime requirements (for example WebView2 for Tauri launchers like Infinity
  Launcher) and anti-cheat compatibility (for example Infinity's
  `sentinel-injector.exe` / `sentinel_anticheat.dll`).
- Performance and compatibility of 32-bit SWG clients on FEX WoW64 (`xtajit.dll`), compared to
  Rosetta with `x87sidecar`
  ([ADR 0005](docs/adr/0005-macos-27-arm64-mach9-fex-and-prebuilt-lock.md)).
