---
status: accepted
date: 2026-12-27
deciders: Jan Drlý
---

# Run Mach9 with ARM64EC and FEX on macOS 27+, with its replacement libraries pinned in prebuilt.lock

## Context

In [ADR 0003](0003-x86-rosetta-for-macos-26-and-arm64-fex-from-macos-27.md) I launched on x86_64
Wine under Rosetta and deferred arm64 Wine with FEX on macOS 27+ until arm64 builds of d9mt,
Mullion, FEX and Wine existed. They now do: `jdrly/d9mt`, `jdrly/mullion`, `jdrly/FEX` and
`jdrly/wine` publish arm64 builds, each verified in its own repository against Mach9 `v0.8.1`.

Mach9 and most of these libraries need macOS 27.0, so they can't replace the macOS 26 engine. SWG
servers also run both 32-bit and 64-bit clients, so the new engine has to translate both.

## Decision

- **One engine per macOS generation.** I keep CrossOver 26.3 (`cx-26.3.0-8-x86_64`) on macOS 26.x and
  default to Mach9 (`mach9-v0.8.1-arm64`) on macOS 27+. The macOS 26 path, with its x86_64 d9mt,
  Mullion, `winemac` and `ntdll`, stays as it is.
- **The architecture is `aarch64`.** `engine_arch=aarch64` in `prefix/.engine-stamp` and
  `prefix.engineArch: "aarch64"` in `instance.json` follow Wine's `aarch64-unix` and `aarch64-windows`
  folders. They replace the placeholder `"arm64"` in
  [ADR 0004](0004-server-instance-model-and-on-disk-layout.md).
- **One lock file.** `prebuilt.lock` pins the URL and SHA-256 of Mach9 and of each replacement
  library. It is the only place that names them, and it ships in the app.
- **Download the engine, bundle the libraries.** Mach9 is downloaded on demand on the player's Mac,
  like CrossOver. `scripts/stage-components.sh` downloads and verifies the replacement libraries at
  build time and puts them in `Contents/Resources/components-arm64/`, where they are signed with the
  app. A release accepts only the pinned builds, never a stand-in or a local one.
- **Separate Metal bridges.** d9mt uses its own `d9mtmetal.{dll,so}` and Mullion uses
  `winemetal.{dll,so}`. Their interfaces differ, so staging fails if one takes the other's place.
- **FEX for 64-bit and 32-bit clients.** I overlay `libarm64ecfex` (Wine's `xtajit64.dll`) and
  `libwow64fex` (`xtajit.dll`).
- **A light Game Mode bundle.** On arm64 a small identity bundle and the `WINE_MAC_APP_*` variables of
  my `winemac.so` give the game its name and icon, instead of a copy of Wine's preloader.
- **D3DX stays a download.** 64-bit DirectX 9 clients still get Microsoft's `d3dx9_31.dll` on demand
  in `system32/`.
- **Two deployment targets.** Every Mach-O outside `components-arm64/` must allow macOS 26.0. Inside
  it, every one must be arm64 only and allow macOS 27.0. CI checks both without running the arm64
  libraries, because its runner has macOS 26.

## Consequences

- Players on macOS 27+ no longer depend on Rosetta, and players on macOS 26 lose nothing.
- I maintain two engines and two sets of drivers, and every app carries both sets of libraries.
- Moving an existing server instance from the x86_64 engine to Mach9 needs a new prefix, after the
  confirmation [ADR 0004](0004-server-instance-model-and-on-disk-layout.md) requires. The game folder
  and settings stay.
- A new Mach9 version means building and pinning all the replacement libraries against it together.
- The macOS 26 CI runner proves the structure of the arm64 libraries, not that they work. That needs
  a Mac with macOS 27 and a real client.

## Alternatives considered

- **Bundle all of Mach9 in the app:** It adds about 115 MB of compressed engine to every download and
  update, for players on macOS 26 too, and I would have to redistribute and re-sign the whole engine.
- **Drop macOS 26:** It would leave one engine to maintain, but shut out players the x86_64 path
  already serves.
- **Share one `winemetal.so` between d9mt and Mullion:** The bridges have different interfaces, so one
  driver would call into a bridge that doesn't match it.
- **Pin the libraries in `src/swg.sh`, like x86_64 Mullion:** The build and the runtime both need these
  pins, and a data file can be checked strictly without running shell code.

## Open questions

- Performance and compatibility of 32-bit SWG clients under FEX, compared to Rosetta with
  `x87sidecar`.
