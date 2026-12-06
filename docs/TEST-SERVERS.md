# Initial test servers

Two requested SWG community server installers were copied from Jan's Mac (`~/Downloads`) into
gitignored `work/test-servers/` on `jd-ai-server` on 2026-12-06 for initial compatibility analysis.
**Never commit these installers or any extracted/downloaded server files to git.**

## 1. SWG Restoration

- **Local file:** `work/test-servers/SWG Restoration Install (1).exe`
- **Size:** 1,102,312 bytes
- **SHA-256:** `8d84b20fc0b13c0c6dae6ea3a47bc1dd4828ad6e28009302f2b4eec4181dea29`
- **PE metadata:** PE32 (x86 GUI), FileVersion / ProductVersion `4.1.2.0` (`4.1.2`),
  ProductName `SWG Restoration`, FileDescription `SWG Restoration Launcher`,
  CompanyName `SWG Restoration`, Copyright © 2026 SWG Restoration.
- **Installer packaging:** NSIS-3 Unicode self-extracting **web installer** (`INetC.dll`,
  `nsis7z.dll`, `EmbedHTML.dll`, `UAC.dll`, `nsProcess.dll`, `nsExec.dll`, `WinShell.dll`).
  Because it is a 1.1 MB bootstrapper, the actual launcher and game client are downloaded online
  when the installer runs.

### Open Mac-side checks

- Does the NSIS web installer run cleanly under Wine (including `INetC.dll` TLS download and
  `EmbedHTML.dll` / `UAC.dll`)?
- What launcher framework does it install once downloaded?
- What game client executable(s), architecture (32-bit vs 64-bit) and graphics API (DirectX 9 vs
  DirectX 12) does SWG Restoration use?

## 2. SWG Infinity

- **Local file:** `work/test-servers/Infinity-Launcher-Setup.exe`
- **Size:** 16,596,408 bytes
- **SHA-256:** `23f1d6ebcae1aaa79063cb8189096706ca694fbb2c8291cb6ffd1f1bd00e6f7c`
- **PE metadata:** PE32 (x86 GUI), FileVersion / ProductVersion `0.2.101.0` (`0.2.101`),
  ProductName `Infinity Launcher`, FileDescription `Infinity Launcher`.
- **Installer packaging:** NSIS-3 Unicode **Tauri** installer (`nsis_tauri_utils.dll`,
  `StartMenu.dll`, `NSISdl.dll`).
- **Embedded payload observed via `7z l`:**
  - `infinity-launcher.exe` (38,383,888 bytes, built 2026-12-01)
  - `anticheat/sentinel-injector.exe` (125,712 bytes, built 2026-12-01)
  - `anticheat/sentinel_anticheat.dll` (built 2026-12-01)

### Open Mac-side checks

- **Tauri / WebView2:** `nsis_tauri_utils.dll` indicates a Tauri launcher. Verify whether
  `infinity-launcher.exe` requires Microsoft WebView2 Runtime inside the Wine prefix and whether
  WebView2 renders cleanly under Wine 11.
- **Sentinel anti-cheat:** Verify how `anticheat/sentinel-injector.exe` and
  `anticheat/sentinel_anticheat.dll` behave under Wine (user-mode DLL injection vs kernel/system
  checks), without bypassing or tampering with anti-cheat.
- What game client executable(s), architecture (32-bit vs 64-bit) and graphics API (DirectX 9 vs
  DirectX 12) does SWG Infinity launch?
