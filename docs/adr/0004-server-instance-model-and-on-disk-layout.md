---
status: accepted
date: 2026-12-07
deciders: Jan Drlý
---

# Isolate one Wine prefix per server instance with an engine-agnostic layout, versioned JSON metadata, and Link Existing Folder

## Context

[ADR 0001](0001-universal-swiftui-app-over-single-server-wrapper.md) established that SWG on Mac
ships its own native SwiftUI application to manage multiple Star Wars Galaxies community servers
rather than wrapping a single server, leaving the exact server instance model and on-disk layout
open. [ADR 0002](0002-d9mt-and-mullion-graphics-drivers.md) established that SWG on Mac supports
both `d9mt` (DirectX 9, macOS 26.0+) and `Mullion` (DirectX 12, macOS 26.4+), requiring per-server
driver selection and isolated shader caches so DXGI/`winemetal` bridges do not collide.
[ADR 0003](0003-x86-rosetta-for-macos-26-and-arm64-fex-from-macos-27.md) established launching on
x86_64 Wine under Rosetta (`cx-26.3.0-8`, WoW64 with `x87sidecar`) for macOS 26+ and adding native
arm64 Wine + FEX from macOS 27+, which requires decoupling game files and user settings from
engine-bound Wine prefixes so prefixes can be rebuilt cleanly across architecture transitions.

Initial static inspection of the first two test servers ([`docs/TEST-SERVERS.md`](../TEST-SERVERS.md))
confirmed heterogeneous Windows stacks: SWG Restoration distributes an NSIS-3 web installer, while
SWG Infinity distributes an NSIS-3 Tauri installer (WebView2 plus Sentinel anti-cheat components),
alongside existing SWG Legends players migrating from `jdrly/swgl-on-mac`
(`~/Library/Application Support/SWGLonMac/Game`). Both the shell backend (`src/swg.sh`, #4) and the
native SwiftUI app (`src/native/`, #6, matching `docs/design/swgonmac.pen`) require a single,
versioned on-disk layout and metadata contract before implementation begins.

## Decision

### 1. One isolated Wine prefix per server instance by default

Every SWG server added to SWG on Mac is stored as an independent **server instance** with its own
isolated Wine prefix (`WINEPREFIX`), registry state, D3DX DLLs (`d3dx9_31.dll` for DirectX 9),
server launcher runtime dependencies (WebView2, JavaFX, .NET, Visual C++ runtimes), graphics driver
selection (`d9mt` or `mullion`), and per-server shader caches.

`"isolated"` is the default and only prefix mode implemented in v0.1. No two server instances share
a Wine prefix or shader cache directory. Changing one server's graphics driver, installing a
launcher runtime, or resetting a broken prefix never affects any other server instance. The patched
Wine engine and cached runtime downloads are stored once at the app level and shared across all
server instances. In `docs/design/swgonmac.pen` (`Sheet — Add Server`), the *Isolated Wine prefix*
row is fixed on (informational, not toggleable off) for v0.1; updating the design sheet accordingly
is tracked for #6.

### 2. Engine-agnostic on-disk layout and sandbox override

Standard macOS roots under `$HOME`:

- **App support (`$SWG_APP_SUPPORT`):** `~/Library/Application Support/SWG on Mac/`
- **Caches (`$SWG_CACHES`):** `~/Library/Caches/SWG on Mac/`
- **Logs (`$SWG_LOGS`):** `~/Library/Logs/SWG on Mac/`
- **Per-user temp (`$USER_TMP`):** `getconf DARWIN_USER_TEMP_DIR`

```text
~/Library/Application Support/SWG on Mac/
├── app.json                          # App-level state (schemaVersion, activeServerId, checkForUpdates)
├── .app.lock/                        # Atomic lock directory serializing writes to app.json
├── .engine.lock/                     # Atomic lock directory serializing changes to engines/ and gamemode/
├── engines/
│   └── <engine-id>/                  # Shared unpacked & patched Wine engine (e.g. cx-26.3.0-8-x86_64)
│       ├── .engine-stamp             # Engine archive & patch verification marker
│       └── .overlay-stamp            # SHA-256 of each bundled file applied over the engine
├── gamemode/
│   └── <engine-id>/                  # Assembled Game Mode .app bundle around that engine's loader
└── servers/
    └── <instance-id>/                # One directory per server instance (lowercase kebab-case slug)
        ├── .lock/                    # Atomic lock directory serializing writes for this server
        ├── instance.json             # Canonical per-server metadata & settings (versioned JSON)
        ├── game/                     # Managed game directory (created for source="installer" only)
        ├── prefix/                   # Isolated Wine prefix (WINEPREFIX); engine-bound, rebuildable
        │   ├── .engine-stamp         # Authoritative physical prefix state (key=value lines)
        │   └── dosdevices/
        │       └── s: -> <gamePath>  # Symlink to managed game/ or external linked folder
        └── runtime/                  # Generated per-launch files derived from instance.json (env, d9mt.conf)

~/Library/Caches/SWG on Mac/
├── downloads/                        # Shared cached downloads (engine tarballs, D3DX cabinet / d3dx9_31.dll)
└── shaders/
    └── <instance-id>/
        ├── d9mt/                     # Isolated d9mt caches (air-cache.sqlite3, pso/, state/)
        └── mullion/                  # Isolated Mullion / Metal shader caches

~/Library/Logs/SWG on Mac/
├── app.log                           # App & backend lifecycle log
└── servers/
    └── <instance-id>/                # Per-server Wine, launcher, game client, d9mt and Mullion logs
```

Regenerable downloads and per-server shader caches live under `$SWG_CACHES` (excluded from Time
Machine backups and matching macOS, SWGL on Mac and SWTOR on Mac conventions), while persistent
engines, server metadata, managed game folders and prefixes live under `$SWG_APP_SUPPORT`.

**Per-server shader cache isolation:** At launch, `servers/<id>/runtime/env` routes each driver's
caches to `$SWG_CACHES/shaders/<id>/` using verified driver environment variables:

- `d9mt`: `D9MT_AIR_CACHE="$SWG_CACHES/shaders/<id>/d9mt/air-cache.sqlite3"`,
  `D9MT_PSO_ARCHIVE_DIR="$SWG_CACHES/shaders/<id>/d9mt/pso"`, and
  `D9MT_STATE_CACHE="$SWG_CACHES/shaders/<id>/d9mt/state"`. `src/wine-wrapper.sh` adds
  `D9MT_STATE_CACHE_MAX=2048` and, if the file exists, `D9MT_STATE_CACHE_SEED` with the read-only
  `servers/<id>/d9mt/SwgClient_r.exe.d9mtstate` or else the app's
  `Resources/d9mt/SwgClient_r.exe.d9mtstate`; values from the caller's environment win.
- `Mullion`: `MULLION_SHADER_CACHE_PATH="$SWG_CACHES/shaders/<id>/mullion"`.

**Sandbox override root (`SWG_ON_MAC_ROOT`):** When `SWG_ON_MAC_ROOT` is set (required to be an
absolute POSIX path, mirroring `SWTOR_ON_MAC_ROOT`), all paths redirect inside that directory:

- `H="$SWG_ON_MAC_ROOT/home"` (so `$SWG_APP_SUPPORT`, `$SWG_CACHES`, and `$SWG_LOGS` resolve under
  `$H/Library/...`)
- `USER_TMP="$SWG_ON_MAC_ROOT/usertmp"`
- Every Wine invocation in sandbox mode exports `HOME="$H"` so `wineboot` shell-folder symlinks and
  Wine's `Z:` drive mappings stay inside `$SWG_ON_MAC_ROOT` and never reach the real `$HOME`.

No command or test running with `SWG_ON_MAC_ROOT` reads or writes `~/Library/...` or a real
installation.

**Engine-agnostic separation, prefix stamp, and safe prefix rebuilds (ADR 0003):**

- `engines/<engine-id>/` and `gamemode/<engine-id>/` key each unpacked engine and Game Mode bundle
  by ID and architecture (for example `cx-26.3.0-8-x86_64` initially, and a separate arm64 Wine +
  FEX ID from macOS 27+), allowing engine upgrades and architecture transitions without overwriting
  an active engine in place.
- Each server instance exposes its game folder (either `$SWG_APP_SUPPORT/servers/<id>/game/` or an
  external linked folder) inside Wine as drive `S:\` via `prefix/dosdevices/s:`, keeping game data
  outside `prefix/drive_c/`.
- **`prefix/.engine-stamp` is the sole authoritative record of the physical prefix's state.** It
  uses plain `key=value` lines readable directly by macOS `/bin/bash` 3.2:
  ```ini
  engine_id=cx-26.3.0-8-x86_64
  engine_arch=x86_64
  driver_applied=mullion
  d3dx_installed=false
  updated_at=2026-12-07T00:00:00Z
  ```
  The `prefix` object inside `instance.json` mirrors these values as a display cache written only by
  `src/swg.sh`; a mismatch between `instance.json` and `prefix/.engine-stamp` never triggers prefix
  deletion.
- **No silent prefix deletion:**
  - `src/swg.sh` initializes `prefix/` automatically only when `servers/<id>/prefix/` does not exist.
  - If `prefix/` exists and `engine_id`/`engine_arch` match the active engine, any driver or D3DX
    change (or a missing/stale `driver_applied` or `d3dx_installed` field) is repaired in place by
    re-applying DLL overrides, installing `d3dx9_31.dll` if needed, regenerating `runtime/`, and
    updating `prefix/.engine-stamp` without deleting `prefix/`.
  - If `prefix/` exists without a valid `.engine-stamp`, or if `engine_id`/`engine_arch` differs
    from the active engine (for example an engine upgrade or the macOS 27+ x86_64 → arm64 Wine + FEX
    transition), the backend never deletes `prefix/` automatically. It reports the mismatch and
    requires explicit user confirmation before rebuilding or migrating `prefix/`.
- **Protecting game files on Reset Wine Prefix and migration:**
  - *Reset Wine Prefix* (*Settings → Troubleshooting → Reset Prefix…*) and confirmed engine migration
    always check whether any discovered game data or configured `launcher.executable` /
    `directClient.executable` lives inside `prefix/drive_c/` instead of `servers/<id>/game/` or a
    linked folder.
  - When all game files live in `servers/<id>/game/` (or the external linked folder), reset/migration
    deletes and recreates only `servers/<id>/prefix/`, clears `$SWG_CACHES/shaders/<id>/`,
    regenerates `servers/<id>/runtime/` from `instance.json`, re-establishes `prefix/dosdevices/s:`,
    and writes a fresh `prefix/.engine-stamp`. Neither `servers/<id>/game/`, any external linked
    folder, nor `instance.json` is modified.
  - When a server installer placed game files or launcher binaries inside `prefix/drive_c/` (common
    for NSIS/Tauri installers that default to `C:\Program Files` or `%LOCALAPPDATA%`), reset or
    migration warns the user explicitly before confirmation, naming what lives inside `drive_c/`
    that will be removed (or moves a self-contained game directory out of `drive_c/` into
    `servers/<id>/game/` if the user opts to preserve it) so game files are never deleted silently.

### 3. Versioned JSON metadata schemas (`instance.json` and `app.json`)

Both `src/swg.sh` (#4) and the SwiftUI app (#6) share one JSON contract.

**Single-writer, locking, and JSON tooling rules:**

- **Single writer (`src/swg.sh`):** `src/swg.sh` is the sole writer of `instance.json`, `app.json`,
  `prefix/.engine-stamp`, and `servers/<id>/runtime/`. The SwiftUI app reads `instance.json` and
  `app.json` (or queries `src/swg.sh`) for display and sends every create, update, settings, launch,
  reset, and remove operation through `src/swg.sh`.
- **Per-target locking and atomic writes:** `src/swg.sh` acquires an atomic lock directory
  (`mkdir "$SWG_APP_SUPPORT/servers/<id>/.lock"` for server mutations;
  `mkdir "$SWG_APP_SUPPORT/.app.lock"` for `app.json`;
  `mkdir "$SWG_APP_SUPPORT/.engine.lock"` for the shared engine and Game Mode bundle), writes the
  owner's PID inside the lock directory (`pid`), reads the existing file under the lock, and writes updates atomically via a
  sibling temp file in the same directory followed by `mv`. If a lock directory is left behind after a
  crash or force-quit (the recorded PID is no longer alive per `kill -0`), the backend reclaims the
  stale lock before proceeding. When creating a new server instance, `src/swg.sh` reserves the slug
  `id` atomically via `mkdir "$SWG_APP_SUPPORT/servers/<id>"` (retrying with `-2`, `-3`, … on
  `EEXIST`) so concurrent Add Server requests cannot claim the same slug.
- **No silent overwrites:** Readers reject unreadable files or an unsupported `schemaVersion > 1`
  with a clear error rather than overwriting user metadata with defaults.
- **Shell JSON tooling and no JSON `null`:** On macOS, `src/swg.sh` uses Apple's built-in `plutil`
  (zero external dependencies on a stock Mac without Xcode Command Line Tools, matching
  `swtor-on-mac`'s `som.sh`; Linux CI sandbox tests use `jq` behind the same shell
  helper functions). Because `plutil` rejects JSON `null`, **JSON `null` is forbidden** in
  `instance.json` and `app.json`: unset optional fields are always omitted.
- **Canonical settings and per-driver retention:** `instance.json` is the single source of truth for
  per-server settings; `servers/<id>/runtime/` is derived from it. Both `settings.graphics.d9mt` and
  `settings.graphics.mullion` are always stored in `instance.json` regardless of which `driver` is
  active, so switching a server between `d9mt` and `Mullion` preserves the other driver's settings.

#### Per-server schema: `servers/<instance-id>/instance.json`

| Field | Type | Required | Default | Description |
| --- | --- | --- | --- | --- |
| `schemaVersion` | integer | yes | `1` | Positive integer schema version (`1` for v0.1). |
| `id` | string | yes | derived | Stable filesystem-safe slug matching the directory name (`^[a-z0-9][a-z0-9-]{0,63}$`). Derived from `displayName` by lowercasing ASCII `[a-z0-9]` runs joined by `-` (falling back to `"server"` if none exist), truncated to at most 60 characters before appending `-2`, `-3`, … on collision. Never changes on rename. |
| `displayName` | string | yes | — | Non-empty display name shown in the server list, main window, and Settings scope header. |
| `source` | string | yes | — | Onboarding origin: `"installer"` (managed `$SWG_APP_SUPPORT/servers/<id>/game/`) or `"linked"` (external folder not owned by SWG on Mac). |
| `gamePath` | string | yes if `source == "linked"`, forbidden if `source == "installer"` | derived for `"installer"` | Absolute POSIX path to the external game directory (required when `source == "linked"`). Forbidden when `source == "installer"`, where the managed game directory is always derived dynamically as `$SWG_APP_SUPPORT/servers/<id>/game` (staying valid if a sandbox root moves or the macOS username changes). |
| `launcher` | object | yes | `{ "arguments": [] }` | Launcher entry-point configuration (`executable`, `arguments`, optional `workingDirectory`). |
| `launcher.executable` | string | no | omitted | Launcher `.exe` path: POSIX path relative to the resolved game folder (no leading `/` or `..`, resolved under `S:\`), or `C:/...` Windows path inside `prefix/drive_c/`. |
| `launcher.arguments` | string[] | yes | `[]` | Command-line arguments passed to `launcher.executable`. |
| `launcher.workingDirectory` | string | no | omitted | Working directory using the same path rules as `launcher.executable`; defaults to the directory containing `launcher.executable`. |
| `directClient` | object | no | omitted | Optional direct game client configuration; omitted when launching only via `launcher`. |
| `directClient.executable` | string | yes (if `directClient` present) | — | Direct game client `.exe` (for example `SwgClient_r.exe` or `SwgClient_r64.exe`), using the same path rules as `launcher.executable`. |
| `directClient.arguments` | string[] | yes (if `directClient` present) | `[]` | Command-line arguments passed when launching `directClient.executable`. |
| `directClient.enabled` | boolean | yes (if `directClient` present) | `false` | When `true`, *Play* launches `directClient.executable` directly instead of `launcher.executable`. |
| `driver` | string | yes | `"d9mt"` | Active graphics driver: `"d9mt"` (DirectX 9, macOS 26.0+) or `"mullion"` (DirectX 12, requires macOS 26.4+). |
| `settings.graphics.retinaMode` | boolean | yes | `true` | Wine Mac driver `RetinaMode` (render at full Retina display resolution). |
| `settings.graphics.vsync` | boolean | yes | `true` | Sync frames to display refresh rate to prevent tearing. |
| `settings.graphics.frameRateLimit` | integer | yes | `0` | Non-negative frame rate cap in FPS (`0` = Off / display refresh rate; UI presets: `0`, `30`, `40`, `45`, `60`). |
| `settings.graphics.d9mt.videoMemoryProfile` | string | yes | `"auto"` | Reported VRAM profile for `d9mt`: `"auto"`, `"low"`, `"medium"`, `"high"`, `"ultra"`, or `"unlimited"` (`auto` maps by Mac RAM: 8 GB Low, 16 GB Medium, 24 GB High, >24 GB Ultra). |
| `settings.graphics.mullion.forceSdrOutput` | boolean | yes | `true` | Keep Mullion output in SDR so macOS EDR headroom does not push the game client into HDR10. |
| `settings.game.gameMode` | boolean | yes | `true` | Launch via the macOS Game Mode bundle (`LSSupportsGameMode`). |
| `settings.game.nativeFullscreen` | boolean | yes | `false` | Give fullscreen its own macOS Space (`NativeFullscreen`; off by default for recording/streaming). |
| `settings.game.metalHud` | boolean | yes | `false` | Enable Apple's Metal performance HUD (`MTL_HUD_ENABLED`). |
| `settings.game.metalHudPosition` | string | yes | `"topcenter"` | `MTL_HUD_ALIGNMENT`: `"topleft"`, `"topcenter"`, `"topright"`, `"centerleft"`, `"centered"`, `"centerright"`, `"bottomleft"`, `"bottomcenter"`, or `"bottomright"`. |
| `settings.keyboard.physicalKeyboard` | boolean | yes | `false` | Map game keys by physical US keyboard position (`PhysicalKeyboard`) for non-digit number-row layouts. |
| `settings.mouse.rawMouseLook` | boolean | yes | `true` | Deliver raw `GCMouse` deltas and freeze macOS pointer while turning the camera. |
| `settings.mouse.mouseLookSpeed` | number | yes | `1.0` | Multiplier (`0.1`–`10.0`) on raw mouse-look speed relative to macOS pointer speed (UI presets: `0.5`, `0.75`, `1`, `1.25`, `1.5`, `1.75`, `2`, `2.5`, `3`). |
| `settings.troubleshooting.debugLogging` | boolean | yes | `false` | Detailed Wine, `d9mt` and `Mullion` diagnostics for the next session (`false` in release builds; may default `true` in development builds). |
| `prefix.mode` | string | yes | `"isolated"` | Prefix isolation mode (`"isolated"` is the default and only mode implemented in v0.1). |
| `prefix.engineId` | string | no | omitted | Cached display mirror of `engine_id` from `prefix/.engine-stamp` (for example `"cx-26.3.0-8-x86_64"`). |
| `prefix.engineArch` | string | no | omitted | Cached display mirror of `engine_arch` from `prefix/.engine-stamp`: `"x86_64"` or `"aarch64"`. I first planned `"arm64"` here; [ADR 0005](0005-macos-27-arm64-mach9-fex-and-prebuilt-lock.md) settled on `"aarch64"`, the name Wine uses in its library folders. |
| `prefix.d3dxInstalled` | boolean | yes | `false` | Cached display mirror of `d3dx_installed` from `prefix/.engine-stamp`. |
| `prefix.driverApplied` | string | no | omitted | Cached display mirror of `driver_applied` from `prefix/.engine-stamp` (`"d9mt"` or `"mullion"`). |
| `prefix.updatedAt` | string | no | omitted | Cached display mirror of `updated_at` (ISO-8601 UTC `YYYY-MM-DDTHH:MM:SSZ`) from `prefix/.engine-stamp`. |
| `createdAt` | string | yes | current UTC | ISO-8601 UTC timestamp when the server instance was created. |
| `lastPlayedAt` | string | no | omitted | ISO-8601 UTC timestamp of the most recent launch. |

**Unconfigured launch target:** If `launcher.executable` is omitted and `directClient` is either
omitted or has `directClient.enabled == false`, the server instance is not launchable: the UI
disables *Play* (prompting the user to run *Run Installer…* or select an executable) and `src/swg.sh`
returns a descriptive error if launch is attempted.

Example `instance.json` (`source: "installer"`, managed `game/` resolved dynamically):

```json
{
  "schemaVersion": 1,
  "id": "swg-restoration",
  "displayName": "SWG Restoration",
  "source": "installer",
  "launcher": {
    "executable": "SWG Restoration Launcher.exe",
    "arguments": []
  },
  "driver": "mullion",
  "settings": {
    "graphics": {
      "retinaMode": true,
      "vsync": true,
      "frameRateLimit": 0,
      "d9mt": {
        "videoMemoryProfile": "auto"
      },
      "mullion": {
        "forceSdrOutput": true
      }
    },
    "game": {
      "gameMode": true,
      "nativeFullscreen": false,
      "metalHud": false,
      "metalHudPosition": "topcenter"
    },
    "keyboard": {
      "physicalKeyboard": false
    },
    "mouse": {
      "rawMouseLook": true,
      "mouseLookSpeed": 1.0
    },
    "troubleshooting": {
      "debugLogging": false
    }
  },
  "prefix": {
    "mode": "isolated",
    "engineId": "cx-26.3.0-8-x86_64",
    "engineArch": "x86_64",
    "d3dxInstalled": false,
    "driverApplied": "mullion",
    "updatedAt": "2026-12-07T00:00:00Z"
  },
  "createdAt": "2026-12-07T00:00:00Z"
}
```

#### App-level metadata: `app.json`

App-wide state that does not belong to any single server instance lives in
`$SWG_APP_SUPPORT/app.json`:

| Field | Type | Required | Default | Description |
| --- | --- | --- | --- | --- |
| `schemaVersion` | integer | yes | `1` | Positive integer schema version (`1` for v0.1). |
| `activeServerId` | string | no | omitted | Instance `id` currently selected in the main window (falls back to the first available server, or First Run empty state, if omitted or missing). |
| `checkForUpdates` | boolean | yes | `true` | Automatic Sparkle update check preference (mirrors *Settings → Updates*; `false` by default in development builds). |

Settings panes in `docs/design/swgonmac.pen` map directly to this split: **Graphics**, **Game**,
**Keyboard**, **Mouse**, and **Troubleshooting** operate on the selected server's `instance.json`
(with the *Server* scope selector at the top of each pane), while **Updates** is app-wide. On macOS
26.0–26.3, selecting `"mullion"` is disabled in both the Add Server sheet and Settings, and the
backend refuses to switch to or launch `"mullion"` with a macOS 26.4+ requirement message.

### 4. Onboarding paths for v0.1

Both onboarding flows are first-class in v0.1 and exposed from the First Run empty state and the
*Add SWG Server* sheet (`docs/design/swgonmac.pen`; aligning the First Run button label from
*Link Existing SWG Folder…* to *Link Existing Folder…* and adding the Link Existing Folder sheet
variant with launcher/direct-client pickers are tracked for #6):

#### Path A: Run Installer (new managed server instance)

1. The player drops a Windows server installer `.exe` onto the window or clicks *Choose Installer…*
   (SWG on Mac never downloads, bundles, or redistributes any server's installer).
2. In the *Add SWG Server* sheet, the player confirms or edits the server name (`displayName`),
   chooses the graphics driver (`d9mt` or `mullion`, with `mullion` gated to macOS 26.4+), and
   proceeds with the isolated Wine prefix (fixed on in v0.1).
3. `src/swg.sh` generates a unique slug `id` from `displayName`, creates
   `$SWG_APP_SUPPORT/servers/<id>/{game,prefix,runtime}`, writes `instance.json`
   (`source: "installer"`), ensures the shared engine is ready, initializes `prefix/` with
   `dosdevices/s:` pointing to `$SWG_APP_SUPPORT/servers/<id>/game`, installs `d3dx9_31.dll` when
   `driver == "d9mt"`, applies driver overrides, and writes `prefix/.engine-stamp` (mirroring it
   into `instance.json`).
4. `src/swg.sh` executes the installer `.exe` inside `servers/<id>/prefix/`. To steer installers
   into the managed game folder outside `prefix/drive_c/`, NSIS installers are passed `/D=S:\`
   (when supported by the installer) and the UI advises choosing `S:\` if the installer prompts for
   an install directory.
5. When the installer finishes, `src/swg.sh` scans `$SWG_APP_SUPPORT/servers/<id>/game/` first and
   then standard `prefix/drive_c/` install locations (`Program Files`, `Program Files (x86)`,
   `Users/*/AppData/Local`) for candidate launcher `.exe` binaries, records `launcher.executable`
   (asking the player to choose when multiple or zero candidates are found), and marks the server
   ready. If the installer placed its launcher or game data inside `prefix/drive_c/` despite `/D=S:\`,
   the recorded `C:/...` path keeps *Play* working and lets *Reset Wine Prefix* warn or preserve
   those files before touching `prefix/`.
6. Choosing *Run Installer…* on an existing server instance in the main window runs the chosen `.exe`
   inside that server's existing `prefix/` without creating a duplicate instance or wiping `game/`.

#### Path B: Link Existing Folder (existing SWG folder or SWGL on Mac folder)

1. The player clicks *Link Existing Folder…* and selects an existing directory on disk (such as
   a previously copied Windows SWG installation or an existing `jdrly/swgl-on-mac` game folder at
   `~/Library/Application Support/SWGLonMac/Game`).
2. In the *Add SWG Server* sheet, the player confirms or edits the server name (pre-filled from the
   folder name, or `"SWG Legends"` when `SWGLonMac/Game` is detected), selects or confirms the
   detected launcher `.exe` (and optional direct game client `.exe`), and selects the graphics
   driver (`d9mt` or `mullion`).
3. `src/swg.sh` verifies the folder exists and is readable, generates a unique `id`, creates
   `$SWG_APP_SUPPORT/servers/<id>/{prefix,runtime}` (without creating or copying `servers/<id>/game/`),
   writes `instance.json` (`source: "linked"`, `gamePath` set to the external folder's absolute
   POSIX path), initializes a fresh isolated prefix at `servers/<id>/prefix/`, and symlinks
   `prefix/dosdevices/s:` to `gamePath`.
4. **Non-destructive SWGL on Mac guarantee:** Linking `~/Library/Application Support/SWGLonMac/Game`
   (or any other external folder) never moves, copies, renames, or deletes the original folder, and
   never reads or modifies SWGL on Mac's `Prefix/`, `settings.conf`, caches, logs, or app bundle.
   Removing a `linked` server instance in SWG on Mac deletes only `$SWG_APP_SUPPORT/servers/<id>/`,
   `$SWG_CACHES/shaders/<id>/`, and `$SWG_LOGS/servers/<id>/`; it never deletes the external
   `gamePath`. If a linked `gamePath` is missing or unreadable at launch (for example an unmounted
   external volume or a moved folder), the backend fails with a clear error rather than creating an
   empty directory at the external path. (When the player later launches the linked server, the
   server's own launcher or game client may patch or update files inside that folder as normal.)

**Removing a managed server instance (`source: "installer"`):** *Remove…* deletes
`$SWG_APP_SUPPORT/servers/<id>/` (confirming with the player whether to delete
`$SWG_APP_SUPPORT/servers/<id>/game/` or keep the game folder), `$SWG_CACHES/shaders/<id>/`, and
`$SWG_LOGS/servers/<id>/`.

## Consequences

- **Full server isolation:** Heterogeneous SWG launchers (NSIS web installers, Tauri/WebView2,
  Electron, JavaFX, .NET) and conflicting `d9mt` vs `Mullion` overrides and shader caches cannot
  interfere with one another.
- **Clean prefix resets and macOS 27+ migration:** Keeping `game/` (or a linked folder) and
  `instance.json` outside `prefix/` allows confirmed *Reset Wine Prefix* and the future x86_64
  Rosetta → arm64 Wine + FEX transition
  ([ADR 0003](0003-x86-rosetta-for-macos-26-and-arm64-fex-from-macos-27.md)) to rebuild `prefix/`
  without re-downloading game data or losing per-server settings.
- **Zero-copy migration from SWGL on Mac:** Existing SWG Legends players and players with existing
  Windows SWG folders can onboard in seconds without duplicating multi-gigabyte game directories or
  disrupting their existing SWGL on Mac install.
- **Single writer and one contract across backend and UI:** `src/swg.sh` (#4) owns all locked,
  atomic writes to `instance.json`, `app.json`, and `prefix/.engine-stamp`, preventing lost updates
  from concurrent UI and backend changes while sharing one schema with `src/native/` (#6).
- **Disk overhead per server (trade-off):** Each isolated Wine prefix consumes roughly 200–500 MB
  (more if a server's launcher installs WebView2 or .NET inside `drive_c/`), multiplied by the
  number of configured servers.
- **First-time prefix initialization cost (trade-off):** Adding a new server requires initializing a
  fresh Wine prefix and installing D3DX (from shared download cache for DX9) before the installer or
  launcher runs, taking several seconds longer than reusing a shared prefix.
- **`drive_c/` installers on prefix reset (trade-off):** Windows installers that ignore `/D=S:\` and
  force installation into `%LOCALAPPDATA%` or `C:\Program Files` place launcher or game files inside
  `prefix/drive_c/`. Resetting or migrating the prefix requires warning the player (and preserving
  self-contained game folders or re-running *Run Installer…* afterward) rather than being completely
  zero-touch.
- **Shared folder caution for linked SWGL installs (trade-off):** If a player links an active
  `SWGLonMac/Game` folder and continues using both apps, both run against the same game/config files
  and must not be launched simultaneously.
- **Shell JSON constraints (trade-off):** Using macOS `plutil` inside `/bin/bash` 3.2 avoids
  third-party runtime dependencies on stock Macs, but requires forbidding JSON `null` and routing
  shell JSON helpers cleanly for Linux CI fixture runs.

## Alternatives considered

- **Single shared Wine prefix for all SWG servers:** Avoids per-server prefix disk overhead, but
  allows one server's WebView2/JavaFX/.NET runtime, registry tweaks, or `d9mt` vs `Mullion`
  overrides to break every other server, makes per-server *Reset Wine Prefix* impossible, and forces
  an all-or-nothing prefix rebuild if any single server's runtime breaks.
- **Flat `key=value` `settings.conf` per server (as in `swtor-on-mac` and `swgl-on-mac`):** Simple
  to source in bash for a single-server app, but awkward and error-prone for structured multi-server
  metadata (argument arrays, optional `directClient` blocks, nested per-driver settings, and
  explicit `schemaVersion` evolution) shared with Swift `Codable`.
- **Server presets only (deferring Link Existing Folder or generic `.exe` onboarding):** Forces
  maintaining server-specific manifests and breaks the universal server-agnostic model of
  [ADR 0001](0001-universal-swiftui-app-over-single-server-wrapper.md), while locking out players
  with custom servers or existing SWGL on Mac folders in v0.1.
- **Copying linked folders into `servers/<id>/game/` instead of symlinking via `S:\`:** Avoids
  external path references, but duplicates 5–20+ GB of game data per server on player SSDs and
  discourages side-by-side testing with `jdrly/swgl-on-mac`.

## Open questions

- Whether optional, non-redistributive server hints (for example suggested default driver or common
  executable names, never shipping installers or download URLs) should be added after v0.1 once live
  Mac testing of SWG Restoration and SWG Infinity (#3) completes.
- Exact executable auto-detection and `/D=S:\` behavior for NSIS web installers (SWG Restoration)
  and Tauri/WebView2 installers (SWG Infinity) once observed on a real Mac (#3).
- Whether an optional per-server engine override field should be added to `instance.json` once
  macOS 27+ arm64 Wine + FEX arrives ([ADR 0003](0003-x86-rosetta-for-macos-26-and-arm64-fex-from-macos-27.md)),
  allowing players to migrate individual servers one at a time while keeping `engines/<engine-id>/`
  and `gamemode/<engine-id>/` already separated.
- Whether SWG Legends' native Zulu 8 JavaFX path from `jdrly/swgl-on-mac` stays superseded by the
  universal Wine/direct-client flow or is later offered as an optional native runtime (open from
  [ADR 0001](0001-universal-swiftui-app-over-single-server-wrapper.md)).
