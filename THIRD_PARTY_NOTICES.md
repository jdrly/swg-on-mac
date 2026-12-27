# Third-party notices

SWG on Mac's own code (the native SwiftUI app in `src/native`, `src/swg.sh`, `src/collect-logs.sh`,
`src/wine-wrapper.sh`, `src/helpers/` (`hold-launcher`, `setsid-exec`), and the build and check
scripts) is under the [zlib license](LICENSE), copyright (c) 2026 Jan Drlý. The patches to Wine in
[`patches/`](patches) (`winemac-physical-keys.patch`, `winemac-swgl-relative-mouse.patch`,
`winemac-swgl-input-thread.patch`, `winemac-swtor-mouse.patch`, `winemac-native-fullscreen.patch`, `winemac-app-icon.patch`,
`ntdll-msync-alert-fd.patch`, and `ntdll-foreign-thread-faults.patch` (authored by Jan Drlý, with
`ntdll-foreign-thread-faults.patch` ported from OmniTroid/wine#8)) modify
Wine and stay under Wine's LGPL-2.1-or-later.

SWG on Mac is server-agnostic and never bundles, downloads, modifies or redistributes any SWG
server's launcher, installer, game client or game assets. Players supply installers or link an
existing game folder directly from their chosen community server.

## Bundled in the app (in the DMG)

| Component | Where in the app | License | License text in the app |
|---|---|---|---|
| **d9mt** `d032085`, <https://github.com/jdrly/d9mt> (Jan Drlý's fork of neo773's [d9mt-v2](https://github.com/neo773/d9mt-v2), with code from DXVK; 32-bit and 64-bit Direct3D 9 drivers for SWG clients) | `Contents/Resources/d9mt/d3d9.dll`, `d3d9-x64.dll` | zlib/libpng | `Resources/Licenses/d9mt/LICENSE` |
| **d9mt's winemetal bridge** (derived from [DXMT](https://github.com/3Shain/dxmt)'s `src/winemetal`; includes Wine's `unixlib.h`) | `Contents/Resources/d9mt/winemetal.so`, `winemetal32.dll`, `winemetal64.dll` | LGPL-2.1-or-later. Complete source: [`bridge/` at d9mt `d032085`](https://github.com/jdrly/d9mt/tree/d032085b5eeb1c9f60eff4b6b86c2c1b891629f5/bridge) | `Resources/Licenses/d9mt/bridge/LICENSE`, `COPYING.LIB` |
| Inside d9mt's binaries: DXVK (zlib/libpng), dxbc-spirv (MIT), LLVM 15.0.7 (Apache-2.0 WITH LLVM-exception, with its regex and ConvertUTF notices), mingw-w64 runtime and winpthreads (ZPL-2.1 / MIT-style / BSD) | as above | see d9mt's notices | `Resources/Licenses/d9mt/THIRD_PARTY_NOTICES.md`, `Resources/Licenses/d9mt/LICENSES/` |
| **Mullion** `6ef43e2` (Direct3D 10, 11 and 12 to Metal), [jdrly/mullion `6ef43e2`](https://github.com/jdrly/mullion/tree/6ef43e235112917c637085a277b782d1332f848b) (fork of [dttdrv/mullion](https://github.com/dttdrv/mullion), built on [DXMT](https://github.com/3Shain/dxmt), with LLVM and llvm-mingw's MinGW-w64 runtime; built by the fork's x86_64 workflow, `mullion-swtor-6ef43e235112917c637085a277b782d1332f848b.tar.xz` in [jdrly/mullion `swtor-builds`](https://github.com/jdrly/mullion/releases/tag/swtor-builds)) | `Contents/Resources/mullion/x86_64-windows/*.dll`, `mullion/x86_64-unix/winemetal.so`, `mullion/VERSION` | LGPL-2.1-or-later (DXMT's code from releases up to v0.80 also MIT; LLVM Apache-2.0 WITH LLVM-exception; MinGW-w64 runtime ZPL-2.1 and parts marked public domain, BSD or LGPL). Complete source: [jdrly/mullion `6ef43e2`](https://github.com/jdrly/mullion/tree/6ef43e235112917c637085a277b782d1332f848b) with its submodules | `Resources/Licenses/mullion/LICENSE`, `LICENSE-LLVM.txt`, `SOURCE`, `licenses/` (with `licenses/mingw-w64/`) |
| **Sparkle** 2.10.0, <https://sparkle-project.org> (app updates; with bsdiff, sais, and other notices) | `Contents/Frameworks/Sparkle.framework` | MIT | `Resources/Licenses/sparkle/LICENSE` |
| **Wine's Mac driver** (`dlls/winemac.drv`: x86_64 unix side plus x86_64 and i386 PE sides) from the Wine sources of the app's engine: CodeWeavers' CrossOver 26.3 sources (<https://www.codeweavers.com/crossover/source>) with athei's patches, [athei/wine `d23b397`](https://github.com/athei/wine/tree/d23b39774528237cafe49f9a073286f854b779c0) (archive in [jdrly/wine-engine `cx-26.3.0-8`](https://github.com/jdrly/wine-engine/releases/download/cx-26.3.0-8/wine-d23b39774528237cafe49f9a073286f854b779c0-source.tar.gz), sha256 `7002111d…746e`), modified by [`patches/winemac-physical-keys.patch`](patches/winemac-physical-keys.patch) (`PhysicalKeyboard`), [`patches/winemac-swgl-relative-mouse.patch`](patches/winemac-swgl-relative-mouse.patch) and [`patches/winemac-swgl-input-thread.patch`](patches/winemac-swgl-input-thread.patch) (SWGL on Mac's raw `GCMouse` mouse-look and stale warp patches), [`patches/winemac-swtor-mouse.patch`](patches/winemac-swtor-mouse.patch) (registry gating, pointer-speed-matched scaling, active-Space guard and init handshake), [`patches/winemac-native-fullscreen.patch`](patches/winemac-native-fullscreen.patch) (`NativeFullscreen`), and [`patches/winemac-app-icon.patch`](patches/winemac-app-icon.patch) (the game's icon and name in the Dock, Cmd+Tab and the menu bar), in that order, built by [`scripts/build-winemac.sh`](scripts/build-winemac.sh) | `Contents/Resources/wine/winemac.so`, `wine/x86_64-windows/winemac.drv`, `wine/i386-windows/winemac.drv` | LGPL-2.1-or-later. Complete source: those sources plus the patches (also in the app) | `Resources/Licenses/winemac/COPYING.LIB`, `LICENSE`, the six `winemac-*.patch` |
| **Wine's ntdll** (`dlls/ntdll`: x86_64 unix side, `ntdll.so`) from the same Wine sources ([athei/wine `d23b397`](https://github.com/athei/wine/tree/d23b39774528237cafe49f9a073286f854b779c0), archive in [jdrly/wine-engine `cx-26.3.0-8`](https://github.com/jdrly/wine-engine/releases/download/cx-26.3.0-8/wine-d23b39774528237cafe49f9a073286f854b779c0-source.tar.gz)), modified by [`patches/ntdll-msync-alert-fd.patch`](patches/ntdll-msync-alert-fd.patch) (with msync, exiting threads no longer close an unrelated file descriptor) and [`patches/ntdll-foreign-thread-faults.patch`](patches/ntdll-foreign-thread-faults.patch) (faults on non-Wine threads end the process instead of hanging; ported from [OmniTroid/wine#8](https://github.com/OmniTroid/wine/pull/8)), in that order, built by [`scripts/build-ntdll.sh`](scripts/build-ntdll.sh) | `Contents/Resources/wine/ntdll.so` | LGPL-2.1-or-later. Complete source: those sources plus the patches (also in the app) | `Resources/Licenses/ntdll/COPYING.LIB`, `LICENSE`, `ntdll-msync-alert-fd.patch`, `ntdll-foreign-thread-faults.patch` |
| **Unbounded** (variable, `wght` 200 to 900), copyright 2022 The Unbounded Project Authors, <https://github.com/googlefonts/unbounded>, from [google/fonts `ofl/unbounded`](https://github.com/google/fonts/tree/main/ofl/unbounded) (`Unbounded[wght].ttf`), unmodified | `Contents/Resources/Fonts/Unbounded-Variable.ttf` | SIL Open Font License 1.1 | `Resources/Licenses/fonts/Unbounded-OFL.txt` |
| **JetBrains Mono** (variable, `wght` 100 to 800), copyright 2020 The JetBrains Mono Project Authors, <https://github.com/JetBrains/JetBrainsMono>, from [google/fonts `ofl/jetbrainsmono`](https://github.com/google/fonts/tree/main/ofl/jetbrainsmono) (`JetBrainsMono[wght].ttf`), unmodified | `Contents/Resources/Fonts/JetBrainsMono-Variable.ttf` | SIL Open Font License 1.1 | `Resources/Licenses/fonts/JetBrainsMono-OFL.txt` |

### ARM64 components for macOS 27 and later

These are in `Contents/Resources/components-arm64/`, with their license texts there and in
`Resources/Licenses/arm64/`. `build.sh` downloads them at the pins in [`prebuilt.lock`](prebuilt.lock)
([ADR 0005](docs/adr/0005-macos-27-arm64-mach9-fex-and-prebuilt-lock.md)).

| Component | Where in `components-arm64/` | License | License text in `Resources/Licenses/arm64/` |
|---|---|---|---|
| **Wine's ntdll and Mac driver** (arm64 unix sides) from my fork of Mach9's Wine, [jdrly/wine `973ac71`](https://github.com/jdrly/wine/tree/973ac7160542973b8cdda951fbc2bb6fa4fd892b) | `wine/ntdll/ntdll.so`, `wine/macdrv/winemac.so` | LGPL-2.1-or-later. Complete source: that commit | `ntdll/` and `macdrv/`: `LICENSE`, `COPYING.LIB` |
| **FEX** (x86_64 and x86 translators for Wine), [jdrly/FEX `361851d`](https://github.com/jdrly/FEX/tree/361851d84d3dbb2c2cd31388f220672332353168), fork of [athei/FEX](https://github.com/athei/FEX) | `fex/aarch64-windows/*.dll`, `fex/aarch64-unix/*.so` | MIT, with statically linked code under the licenses in its notices | `fex/LICENSE`, `fex/NOTICES` |
| **d9mt** `d032085` (ARM64EC Direct3D 9 driver), [jdrly/d9mt `d032085`](https://github.com/jdrly/d9mt/tree/d032085b5eeb1c9f60eff4b6b86c2c1b891629f5) | `d9mt/aarch64-windows/d3d9.dll` | zlib/libpng, with DXVK, dxbc-spirv, LLVM and mingw-w64 code as in the x86 builds | `d9mt/LICENSE`, `d9mt/THIRD_PARTY_NOTICES.md`, `d9mt/LICENSES/` |
| **d9mt's d9mtmetal bridge** (derived from [DXMT](https://github.com/3Shain/dxmt)'s `src/winemetal`) | `d9mt/aarch64-windows/d9mtmetal.dll`, `d9mt/aarch64-unix/d9mtmetal.so` | LGPL-2.1-or-later. Complete source: [`bridge/` at d9mt `d032085`](https://github.com/jdrly/d9mt/tree/d032085b5eeb1c9f60eff4b6b86c2c1b891629f5/bridge) | `d9mt/bridge/LICENSE`, `d9mt/bridge/COPYING.LIB` |
| **Mullion** `21cb435` (ARM64 and i386 builds), [jdrly/mullion `21cb435`](https://github.com/jdrly/mullion/tree/21cb435eb398e516c493df9f74bbef663b85dac7) | `mullion/aarch64-windows/*.dll`, `mullion/i386-windows/*.dll`, `mullion/aarch64-unix/winemetal.so` | LGPL-2.1-or-later, with the MIT, LLVM and mingw-w64 parts in its notices. Complete source: that commit with its submodules | `mullion/LICENSE`, `mullion/NOTICES` |

The prebuilt binaries for d9mt (`scripts/build-d9mt.sh`), Wine's Mac driver
(`scripts/build-winemac.sh`), and Wine's ntdll (`scripts/build-ntdll.sh`) are built reproducibly on
macOS into `prebuilt/d9mt/`, `prebuilt/winemac/`, and `prebuilt/ntdll/` with their license texts;
Sparkle and Mullion are fetched at app build time by the bundle builder (`build.sh`, #6) at pinned
versions and SHA-256 checksums.

## Downloaded at runtime (not bundled in the app)

`src/swg.sh` downloads these on demand onto the player's Mac and verifies each against a pinned
SHA-256 checksum:

| Component | Source | License |
|---|---|---|
| **Wine engine** `cx-26.3.0-8`: Wine 11.0 from CodeWeavers' CrossOver 26.3 sources with athei's patches ([athei/wine `d23b397`](https://github.com/athei/wine/tree/d23b39774528237cafe49f9a073286f854b779c0)), hosted in `jdrly/wine-engine` alongside its source archive | [jdrly/wine-engine `cx-26.3.0-8`](https://github.com/jdrly/wine-engine/releases/tag/cx-26.3.0-8) | LGPL-2.1-or-later ([Wine](https://www.winehq.org); CrossOver sources: <https://www.codeweavers.com/crossover/source>) |
| **Mach9** v0.8.1 (macOS 27 and later, instead of `cx-26.3.0-8`): arm64 Wine with FEX | [athei/mach9 `v0.8.1`](https://github.com/athei/mach9/releases/tag/v0.8.1) | LGPL-2.1-or-later (Wine), MIT (FEX), and each bundled component's own license |
| Components bundled inside the `cx-26.3.0-8` engine archive (FreeType, GnuTLS, SDL, x87sidecar, DXMT, mtld3d, Apple's D3DMetal) | the same release | Each component's own license as included in the archive (`lib/external/D3DMetal-License.rtf`, `x87sidecar-LICENSE`, etc.). SWG on Mac uses d9mt for DirectX 9 and Mullion for DirectX 12 and does not default to D3DMetal or Vulkan layers ([ADR 0002](docs/adr/0002-d9mt-and-mullion-graphics-drivers.md)) |
| **Microsoft D3DX9** (`d3dx9_31.dll`, October 2006 x64, extracted from `directx_Jun2010_redist.exe` for DirectX 9 shader compilation) | Microsoft DirectX End-User Runtimes (June 2010) / winetricks mirror (`DXREDIST_URLS` in `src/swg.sh`, verified against `D3DX9_31_SHA256`) | Microsoft DirectX End-User Runtime License Agreement (downloaded on demand into each DirectX 9 server instance's prefix; never redistributed in this repository or app bundle) |
| **Azul Zulu 8 with JavaFX** (`zulu8.96.0.205`, macOS arm64 JRE), only when a server launcher that is a JAR inside an `.exe` comes without its own Java runtime ([ADR 0006](docs/adr/0006-swgl-migration-and-jar-launcher-runtime.md)) | [Azul's CDN](https://cdn.azul.com/zulu/bin/zulu8.96.0.205-ca-fx-jre8.0.504-macosx_aarch64.tar.gz) (`JRE8_URL` in `src/swg.sh`) | GPL-2.0 with the Classpath Exception (OpenJDK and OpenJFX), with the license texts in the archive (`LICENSE`, `OPENJFX_LICENSE`). Never redistributed in this repository or app bundle |

When preparing the shared engine copy in `~/Library/Application Support/SWG on Mac/engines/<engine-id>/`,
`src/swg.sh` removes SDK files (`include`, `lib/wine/tests`, `share/man`) and applies the bundled
overlays: d9mt's winemetal bridge (`winemetal.so`, `winemetal32.dll`, `winemetal64.dll`), Mullion
into `lib/wine/dxgi/dxmt/` (isolated from d9mt's bridge), and the patched `ntdll.so`, `winemac.so`,
and `winemac.drv` files. For each DirectX 9 server instance, `src/swg.sh` installs d9mt's
`d3d9.dll` / `d3d9-x64.dll` and Microsoft's `d3dx9_31.dll` into that server's isolated prefix.
It records the applied overlays in the engine's `.overlay-stamp` and applies them again when an app
update bundles different ones, or when the engine's `ntdll.so` isn't the bundled one.

## Trademarks

SWG on Mac is an unofficial community project and is not affiliated with, endorsed by, or supported
by any Star Wars Galaxies community server team, Daybreak Game Company, Lucasfilm Ltd., or The Walt
Disney Company. STAR WARS is a registered trademark of Lucasfilm Ltd. Mac and macOS are trademarks
of Apple Inc.
