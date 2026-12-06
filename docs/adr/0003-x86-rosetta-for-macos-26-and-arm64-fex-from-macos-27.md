---
status: accepted
date: 2026-12-06
deciders: Jan Drlý
---

# Launch on x86_64 Wine under Rosetta for macOS 26+, then add arm64 Wine with FEX from macOS 27+

## Context

`jdrly/gw2-on-mac` established that Mach9 0.4.0 is the last arm64 Wine + FEX build compatible with
macOS 26. Supporting players from macOS 26 onward therefore requires an x86_64 Wine engine under
Rosetta, as used in `jdrly/swgl-on-mac` and `jdrly/swtor-on-mac`.

At the same time, macOS 28 narrows Rosetta, and upstream arm64 Wine patches are actively being
worked on. On the driver side:

- `jdrly/d9mt` `main` currently builds x86 and x86_64 only. Its `origin/arm64ec` branch (`9fbdc02`,
  last updated 2026-10-21, 24 commits ahead and 125 commits behind `main`) already proved native
  arm64 `winemetal.so` (2× faster shader compiles) and ARM64EC `d3d9.dll`/`winemetal.dll` on arm64
  Wine + FEX, but has not been rebased onto `main` or tested in a live game yet.
- `jdrly/mullion` already supports ARM64X (`-marm64x`) in `meson.build` and `build-arm64ec.txt`,
  while its `swtor-on-mac` CI currently publishes x86_64 builds.
- The x86_64 stack — CrossOver 26.3 (`cx-26.3.0-8`, WoW64 with `x87sidecar`), `d9mt` `main`
  (32-bit and 64-bit), bundled/signed x86_64 `Mullion` (as in `swtor-on-mac 0.1.11`), and the
  patched `winemac` and `ntdll` builds — is already shipping and verified on macOS 26 and 27.

## Decision

- **Initial runtime (macOS 26+): x86_64 Wine under Rosetta.** SWG on Mac launches on the CrossOver
  26.3 (`cx-26.3.0-8`, WoW64, `x87sidecar`) x86_64 engine from `jdrly/wine-engine`, pairing it with
  x86/x86_64 `d9mt` (macOS 26.0+) and x86_64 `Mullion` (macOS 26.4+). This supports macOS 26
  onward immediately with production-ready components.
- **macOS 27+ transition: arm64 Wine with FEX.** Once upstream arm64 Wine patches land, `jdrly/d9mt`
  merges its `arm64ec` port onto `main`, and `jdrly/mullion` publishes ARM64X builds, SWG on Mac
  will introduce a native arm64 Wine + FEX runtime for macOS 27+ (and macOS 28).
- **Engine-agnostic app and server-instance boundary.** The SwiftUI app, server instance metadata,
  settings schema and launcher orchestration stay decoupled from Wine architecture, prefix engine
  stamps, driver binary layout (`x86_64`/`i386` vs `aarch64`/`ARM64EC`/`ARM64X`) and Game Mode
  launching, so adding the arm64 Wine + FEX runtime later requires no app redesign and does not
  break macOS 26 installs.

## Consequences

- SWG on Mac can be built and tested against real SWG servers immediately on proven x86_64 Wine,
  `d9mt`, `Mullion`, `winemac` patches and `x87sidecar` (beneficial for 32-bit x87-heavy SWG
  clients), with full macOS 26 coverage.
- Initial releases depend on Rosetta until the macOS 27+ arm64 Wine + FEX runtime arrives.
- Keeping engine and driver handling behind a clean boundary adds a small amount of upfront
  structure to the shell backend.
- Because a Wine prefix is tied to one engine version and architecture, moving an existing server
  instance on macOS 27+ from x86_64 Wine to arm64 Wine + FEX later will require creating a fresh
  prefix while preserving the server's game folder and settings.

## Alternatives considered

- **arm64 Wine + FEX only from day one (on Mach9 0.4.0):** Locks the engine to Mach9 0.4.0 to keep
  macOS 26 support (preventing future engine updates without dropping macOS 26) and blocks initial
  development on rebasing `d9mt`'s `arm64ec` branch, adding ARM64X Mullion CI, and validating
  32-bit SWG clients on FEX WoW64 (`xtajit.dll`).
- **Drop macOS 26 support and wait for upstream arm64 Wine on macOS 27+:** Excludes macOS 26
  players and delays the project until upstream Wine patches land.

## Open questions

- Performance and compatibility of 32-bit SWG clients under FEX WoW64 (`xtajit.dll`) compared to
  Rosetta + `x87sidecar` once the macOS 27+ arm64 path begins.
- Exact prefix migration UX when a macOS 27+ user switches an existing server instance from x86_64
  Wine to arm64 Wine + FEX.
