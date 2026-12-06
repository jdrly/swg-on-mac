---
status: accepted
date: 2026-12-06
deciders: Jan Drlý
---

# Support both d9mt (Direct3D 9) and Mullion (Direct3D 12) direct-to-Metal graphics drivers

## Context

Classic Star Wars Galaxies clients (including SWG Legends and SWGEmu-derived servers) render with
Direct3D 9, which `jdrly/swgl-on-mac` runs directly on Metal through `jdrly/d9mt`. However, some
modern SWG community servers have upgraded or plan to run clients on DirectX 12.

`jdrly/swtor-on-mac` ([ADR 0009](../../../swtor-on-mac/docs/adr/0009-dx12-in-releases-and-bundled-mullion.md))
already established bundling and signing `jdrly/mullion` (Direct3D 10, 11 and 12 to Metal) inside
the app bundle alongside `jdrly/d9mt`, keeping both drivers direct-to-Metal without relying on
D3DMetal or Vulkan middlemen.

## Decision

SWG on Mac includes **both** graphics drivers:

- **d9mt** (`jdrly/d9mt`) for Direct3D 9 SWG clients (both 32-bit and 64-bit clients as needed by
  different SWG servers).
- **Mullion** (`jdrly/mullion`) for Direct3D 12 (and Direct3D 10/11 where needed by server
  launchers or clients) on Metal, bundled and signed inside the app following SWTOR on Mac's
  pinned-build model.

Both drivers translate directly to Metal; SWG on Mac does not default to D3DMetal or Vulkan layers
(MoltenVK / KosmicKrisp / vkd3d-proton).

## Consequences

- A single SWG on Mac app can run both DirectX 9 and DirectX 12 SWG servers with first-party
  direct-to-Metal translation maintained by the same author (`jdrly/d9mt` and `jdrly/mullion`).
- The app bundle carries both drivers and their licenses, and per-server / per-renderer settings
  must keep d9mt and Mullion options and shader caches isolated so DXGI/winemetal bridges do not
  collide.
- DirectX 12 on Mullion carries a higher macOS floor (macOS 26.4+ in SWTOR on Mac) than DirectX 9
  on d9mt (macOS 26.0+), so the UI and runtime must gate or fall back cleanly on older macOS 26
  point releases.

## Alternatives considered

- **d9mt only (DirectX 9 only):** Locks out SWG servers whose clients run on DirectX 12.
- **D3DMetal or vkd3d-proton + MoltenVK for DirectX 12:** Adds Apple-proprietary runtime
  dependencies or multi-layer Vulkan translation overhead, contradicting the direct-to-Metal
  architecture used across `swtor-on-mac`, `gw2-on-mac` and `nw-on-mac`.

## Open questions

- Exact renderer/API used by each test server's game client (SWG Restoration, SWG Infinity) once
  installed and observed on the Mac.
- Driver architectures follow [ADR 0003](0003-x86-rosetta-for-macos-26-and-arm64-fex-from-macos-27.md):
  x86/x86_64 initially for macOS 26+ (Rosetta), then ARM64EC (`d9mt`) and ARM64X (`Mullion`) for
  macOS 27+ once arm64 Wine + FEX lands.
