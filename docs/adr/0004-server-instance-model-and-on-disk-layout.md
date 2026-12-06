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
confirmed heterogeneous Windows stacks — SWG Restoration distributes an NSIS-3 web installer, while
SWG Infinity distributes an NSIS-3 Tauri installer (WebView2 plus Sentinel anti-cheat components) —
alongside existing SWG Legends players migrating from `jdrly/swgl-on-mac`
(`~/Library/Application Support/SWGLonMac/Game`). Both the shell backend (`src/swg.sh`, #4) and the
native SwiftUI app (`src/native/`, #6, matching `docs/design/swgonmac.pen`) require a single,
versioned on-disk layout and metadata contract before implementation begins.

## Decision

### 1. One isolated Wine prefix per server instance by default

Every SWG server added to SWG on Mac is stored as an independent **server instance** with its own
isolated Wine prefix (`WINEPREFIX`), registry state, D3DX DLLs (`d3dx9_31.dll` for DirectX 9),
server launcher runtime dependencies (WebView2, JavaFX, .NET, Visual C++ runtimes), graphics driver
selection (`d9mt` or `mullion`), and shader caches.

No two server instances share a Wine prefix or shader cache directory in v0.1. Changing one server's
graphics driver, installing a launcher runtime, or resetting a broken prefix never affects any other
server instance. The patched Wine engine and cached runtime downloads are stored once at the app
level and shared across all server instances.

### 2. Engine-agnostic on-disk layout and sandbox override

Standard macOS roots under `$HOME`:

- **App support (`$SWG_APP_SUPPORT`):** `~/Library/Application Support/SWG on Mac/`
- **Caches (`$SWG_CACHES`):** `~/Library/Caches/SWG on Mac/`
- **Logs (`$SWG_LOGS`):** `~/Library/Logs/SWG on Mac/`

```text
~/Library/Application Support/SWG on Mac/
├── app.json                          # App-level state (schemaVersion, activeServerId, checkForUpdates)
├── engines/
│   └── <engine-id>/                  # Shared unpacked & patched Wine engine (e.g. cx-26.3.0-8-x86_64)
│       └── .engine-stamp             # Engine archive & patch verification marker
├── gamemode/                         # Assembled Game Mode .app bundle around the active engine loader
└── servers/
    └── <instance-id>/                # One directory per server instance (lowercase kebab-case slug)
        ├── instance.json             # Canonical per-server metadata & settings (versioned JSON)
        ├── game/                     # Managed game directory (created for source="installer" only)
        ├── prefix/                   # Isolated Wine prefix (WINEPREFIX); engine-bound, rebuildable
        │   ├── .engine-stamp         # Stamp of engineId, engineArch, driverApplied, and D3DX state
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

Regenerable downloads and per-server shader caches live under `~/Library/Caches/SWG on Mac/`
(excluded from Time Machine backups and matching macOS, SWGL on Mac and SWTOR on Mac conventions),
while persistent engines, server metadata, managed game folders and prefixes live under
`~/Library/Application Support/SWG on Mac/`.

**Sandbox override root (`SWG_ON_MAC_ROOT`):** When `SWG_ON_MAC_ROOT` is set (required to be an
absolute POSIX path, mirroring `SWTOR_ON_MAC_ROOT`), all paths redirect inside that directory:

- `H="$SWG_ON_MAC_ROOT/home"` (so app support, caches and logs resolve under `$H/Library/...`)
- `USER_TMP="$SWG_ON_MAC_ROOT/usertmp"`
- `USER_CACHE="$SWG_ON_MAC_ROOT/usercache"`

No command or test running with `SWG_ON_MAC_ROOT` ever reads or writes `~/Library/...` or a real
installation.

**Engine-agnostic separation and prefix rebuilds (ADR 0003):**

- `engines/<engine-id>/` keys each unpacked engine by ID and architecture (for example
  `cx-26.3.0-8-x86_64` initially, and a separate arm64 Wine + FEX ID from macOS 27+), allowing
  engine upgrades and architecture transitions without overwriting an active engine in place.
- Each server instance exposes its `gamePath` (either `servers/<id>/game/` or an external linked
  folder) inside Wine as drive `S:\` via `prefix/dosdevices/s:`, keeping game data outside
  `prefix/drive_c/`.
- `prefix/.engine-stamp` is a lightweight marker inside `prefix/` recording the `engineId` and
  `engineArch` of that physical directory, while `instance.json`'s `prefix` object is the canonical
  metadata record. If `prefix/` or `prefix/.engine-stamp` is missing, or if `prefix/.engine-stamp`
  disagrees with `instance.json`'s `prefix` or the active engine, the backend treats the prefix as
  uninitialized or stale and initializes or rebuilds it before launch.
- `Reset Wine Prefix` (*Settings → Troubleshooting → Reset Prefix…*) and macOS 27+ engine migration
  delete and recreate only `servers/<id>/prefix/`, clear `caches/shaders/<id>/`, regenerate
  `servers/<id>/runtime/` from `instance.json`, re-establish the `s:` symlink, and update the
  prefix stamp. Neither `servers/<id>/game/`, any external linked folder, nor `instance.json` is
  modified.
- If a server's Windows installer placed launcher binaries inside `prefix/drive_c/` (for example
  `%LOCALAPPDATA%` for a per-user Tauri/NSIS installer) rather than `S:\`, resetting or migrating
  the prefix removes those `drive_c/` launcher files while keeping `gamePath` and `instance.json`
  intact; the user can re-run *Run Installer…* on the same server instance to restore the launcher.

### 3. Versioned JSON metadata schemas (`instance.json` and `app.json`)

Both `src/swg.sh` (#4) and the SwiftUI app (#6) share one JSON contract.

**Serialization and safety rules:**

- All writes to `instance.json` and `app.json` are atomic (write to a sibling temp file in the same
  directory, then `mv`/rename).
- Readers reject unreadable files or an unsupported `schemaVersion > 1` with a clear error rather
  than silently overwriting metadata with defaults.
- Optional fields are omitted by writers when unset (rather than emitting JSON `null`) so files stay
  cleanly compatible with Swift `Codable`, `jq`/`python3`, and macOS's built-in `plutil`. Readers
  accept both omitted keys and JSON `null` for optional fields.
- `instance.json` is the single source of truth for per-server settings; `servers/<id>/runtime/` is
  strictly derived from it.
- Both `settings.graphics.d9mt` and `settings.graphics.mullion` objects are always retained in
  `instance.json` regardless of which `driver` is active, so switching a server between `d9mt` and
  `Mullion` preserves the other driver's settings (mirroring SWTOR on Mac's per-renderer retention).

#### Per-server schema: `servers/<instance-id>/instance.json`

| Field | Type | Required | Default | Description |
| --- | --- | --- | --- | --- |
| `schemaVersion` | integer | yes | `1` | Positive integer schema version (`1` for v0.1). |
| `id` | string | yes | derived | Stable filesystem-safe slug matching the directory name (`^[a-z0-9][a-z0-9-]{0,63}$`). Never changes on rename. |
| `displayName` | string | yes | — | Non-empty display name shown in the server list, main window, and Settings scope header. |
| `source` | string | yes | — | Onboarding origin: `"installer"` (managed `servers/<id>/game/`) or `"linked"` (external folder not owned by SWG on Mac). |
| `gamePath` | string | yes | — | Absolute POSIX path to the server's game directory (`$SWG_APP_SUPPORT/servers/<id>/game` for `"installer"`, or the external path for `"linked"`). |
| `launcher` | object | yes | `{ "arguments": [] }` | Launcher entry-point configuration (`executable`, `arguments`, optional `workingDirectory`). |
| `launcher.executable` | string | no | omitted | Launcher `.exe` path: POSIX path relative to `gamePath` (no leading `/` or `..`, resolved under `S:\`), or `C:/...` Windows path inside `prefix/drive_c/`. |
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
| `settings.troubleshooting.x87Sidecar` | boolean | yes | `true` | Enable Rosetta `x87sidecar` acceleration on x86_64 engines for 32-bit x87-heavy clients (ignored on arm64 Wine + FEX engines). |
| `prefix.mode` | string | yes | `"isolated"` | Prefix isolation mode (`"isolated"` is the default and only mode implemented in v0.1). |
| `prefix.engineId` | string | no | omitted | Engine directory ID under `engines/` that last initialized `prefix/` (for example `"cx-26.3.0-8-x86_64"`). |
| `prefix.engineArch` | string | no | omitted | Engine architecture that last initialized `prefix/`: `"x86_64"` or `"arm64"`. A mismatch against the active engine triggers prefix rebuild/migration. |
| `prefix.d3dxInstalled` | boolean | yes | `false` | Whether Microsoft `d3dx9_31.dll` has been installed into `prefix/`. |
| `prefix.driverApplied` | string | no | omitted | Graphics driver (`"d9mt"` or `"mullion"`) whose DLL overrides were last applied to `prefix/` and `runtime/`. |
| `prefix.updatedAt` | string | no | omitted | ISO-8601 UTC timestamp (`YYYY-MM-DDTHH:MM:SSZ`) of the last prefix initialization or rebuild. |
| `createdAt` | string | yes | current UTC | ISO-8601 UTC timestamp when the server instance was created. |
| `lastPlayedAt` | string | no | omitted | ISO-8601 UTC timestamp of the most recent launch. |

Example `instance.json`:

```json
{
  "schemaVersion": 1,
  "id": "swg-restoration",
  "displayName": "SWG Restoration",
  "source": "installer",
  "gamePath": "/Users/player/Library/Application Support/SWG on Mac/servers/swg-restoration/game",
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
      "debugLogging": false,
      "x87Sidecar": true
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
*Add SWG Server* sheet (`docs/design/swgonmac.pen`):

#### Path A: Run Installer (new managed server instance)

1. The player drops a Windows server installer `.exe` onto the window or clicks *Choose Installer…*
   (SWG on Mac never downloads, bundles, or redistributes any server's installer).
2. In the *Add SWG Server* sheet, the player confirms or edits the server name (`displayName`),
   chooses the graphics driver (`d9mt` or `mullion`, with `mullion` gated to macOS 26.4+), and
   proceeds with an isolated Wine prefix.
3. The backend generates a unique slug `id` from `displayName` (appending `-2`, `-3`, … on
   collision), creates `servers/<id>/{game,prefix,runtime}`, writes `instance.json`
   (`source: "installer"`), ensures the shared engine is ready, initializes `prefix/` with
   `dosdevices/s:` pointing to `servers/<id>/game`, installs `d3dx9_31.dll` when `driver == "d9mt"`,
   applies driver overrides, and stamps `prefix`.
4. The backend executes the installer `.exe` inside `servers/<id>/prefix/`.
5. When the installer finishes, the backend scans `servers/<id>/game/` and standard `prefix/drive_c/`
   install locations for candidate launcher `.exe` binaries, records `launcher.executable` (asking
   the player to choose when multiple or zero candidates are found), and marks the server ready.
6. Choosing *Run Installer…* on an existing server instance in the main window runs the chosen `.exe`
   inside that server's existing `prefix/` without creating a duplicate instance or wiping `game/`.

#### Path B: Link Existing Folder (existing SWG folder or SWGL on Mac import)

1. The player clicks *Link Existing SWG Folder…* and selects an existing directory on disk (such as
   a previously copied Windows SWG installation or an existing `jdrly/swgl-on-mac` game folder at
   `~/Library/Application Support/SWGLonMac/Game`).
2. In the *Add SWG Server* sheet, the player confirms or edits the server name (pre-filled from the
   folder name, or `"SWG Legends"` when `SWGLonMac/Game` is detected), selects or confirms the
   detected launcher `.exe` (and optional direct game client `.exe`), and selects the graphics
   driver (`d9mt` or `mullion`).
3. The backend verifies the folder exists and is readable, generates a unique `id`, creates
   `servers/<id>/{prefix,runtime}` (without creating or copying `servers/<id>/game/`), writes
   `instance.json` (`source: "linked"`, `gamePath` set to the external folder's absolute POSIX
   path), initializes a fresh isolated prefix at `servers/<id>/prefix/`, and symlinks
   `prefix/dosdevices/s:` to `gamePath`.
4. **Non-destructive SWGL on Mac import guarantee:** Linking `~/Library/Application Support/SWGLonMac/Game`
   (or any other external folder) never moves, copies, renames, or deletes the original folder, and
   never reads or modifies SWGL on Mac's `Prefix/`, `settings.conf`, caches, logs, or app bundle.
   Removing a `linked` server instance in SWG on Mac deletes only SWG on Mac's `servers/<id>/`,
   `caches/shaders/<id>/`, and `logs/servers/<id>/`; it never deletes the external `gamePath`.
   If a linked `gamePath` is missing or unreadable at launch (for example an unmounted external
   volume or a moved folder), the backend fails with a clear error rather than creating an empty
   directory at the external path.
   (When the player later launches the linked server, the server's own launcher or game client may
   patch or update files inside that folder as normal.)

**Removing a managed server instance (`source: "installer"`):** *Remove…* deletes `servers/<id>/`
(confirming with the player whether to delete `servers/<id>/game/` or keep the game folder),
`caches/shaders/<id>/`, and `logs/servers/<id>/`.

## Consequences

- **Full server isolation:** Heterogeneous SWG launchers (NSIS web installers, Tauri/WebView2,
  Electron, JavaFX, .NET) and conflicting `d9mt` vs `Mullion` overrides and shader caches cannot
  interfere with one another.
- **Clean prefix resets and macOS 27+ migration:** Keeping `gamePath` and `instance.json` outside
  `prefix/` allows *Reset Wine Prefix* and the future x86_64 Rosetta → arm64 Wine + FEX transition
  ([ADR 0003](0003-x86-rosetta-for-macos-26-and-arm64-fex-from-macos-27.md)) to rebuild `prefix/`
  without re-downloading game data or losing per-server settings.
- **Zero-copy migration from SWGL on Mac:** Existing SWG Legends players and players with existing
  Windows SWG folders can onboard in seconds without duplicating multi-gigabyte game directories or
  disrupting their existing SWGL on Mac install.
- **Single contract across backend and UI:** Both `src/swg.sh` (#4) and `src/native/` (#6) share one
  explicit, versioned schema (`instance.json` and `app.json`) and one sandbox root (`SWG_ON_MAC_ROOT`).
- **Disk overhead per server (trade-off):** Each isolated Wine prefix consumes roughly 200–500 MB
  (more if a server's launcher installs WebView2 or .NET inside `drive_c/`), multiplied by the
  number of configured servers.
- **First-time prefix initialization cost (trade-off):** Adding a new server requires initializing a
  fresh Wine prefix and installing D3DX (from shared download cache for DX9) before the installer or
  launcher runs, taking several seconds longer than reusing a shared prefix.
- **`drive_c/` launcher binaries on prefix reset (trade-off):** Installers that force launcher
  binaries into `%LOCALAPPDATA%` or `C:\Program Files` inside `prefix/drive_c/` lose those launcher
  binaries when *Reset Wine Prefix* or an engine architecture migration runs; the player must re-run
  *Run Installer…* for that server while their `gamePath` and `instance.json` remain intact.
- **Shared folder caution for linked SWGL installs (trade-off):** If a player links an active
  `SWGLonMac/Game` folder and continues using both apps, both run against the same game/config files
  and must not be launched simultaneously.
- **Shell JSON complexity (trade-off):** Maintaining structured JSON in macOS `/bin/bash` 3.2 is
  more involved than flat `key=value` files, requiring atomic writes and avoiding JSON `null` for
  `plutil` compatibility.

## Alternatives considered

- **Single shared Wine prefix for all SWG servers:** Avoids per-server prefix disk overhead, but
  allows one server's WebView2/JavaFX/.NET runtime, registry tweaks, or `d9mt` vs `Mullion`
  overrides to break every other server, makes per-server *Reset Wine Prefix* impossible, and blocks
  migrating servers individually from x86_64 Rosetta to arm64 Wine + FEX on macOS 27+.
- **Flat `key=value` `settings.conf` per server (as in `swtor-on-mac` and `swgl-on-mac`):** Simple
  to source in bash for a single-server app, but awkward and error-prone for structured multi-server
  metadata (argument arrays, optional `directClient` blocks, nested per-driver settings, prefix
  engine stamps, and explicit `schemaVersion` evolution) shared with Swift `Codable`.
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
- Exact executable auto-detection heuristics for NSIS web installers and Tauri/WebView2 launchers
  once observed on a real Mac (#3).
- Whether SWG Legends' native Zulu 8 JavaFX path from `jdrly/swgl-on-mac` stays superseded by the
  universal Wine/direct-client flow or is later offered as an optional native runtime (open from
  [ADR 0001](0001-universal-swiftui-app-over-single-server-wrapper.md)).
