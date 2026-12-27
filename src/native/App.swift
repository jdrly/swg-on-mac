// SWG on Mac entry point: app lifecycle, menu bar commands (About, Check for Updates…,
// Settings…, Collect Logs…), and headless --self-test verification for CI.

import AppKit
import SwiftUI

// MARK: - About panel & component versions

@MainActor
enum AppActions {
  static func showAbout(credits: [String: String]) {
    let centered = NSMutableParagraphStyle()
    centered.alignment = .center
    let body: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
      .foregroundColor: NSColor.labelColor,
      .paragraphStyle: centered,
    ]
    let text = NSMutableAttributedString(
      string: "Universal native macOS launcher for Star Wars Galaxies community servers.\n"
        + "Developed by \(credits["author"] ?? "Jan Drlý")\n\n"
        + communityDisclaimer + "\n",
      attributes: body
    )
    for key in ["repo", "github"] {
      guard let urlString = credits[key], !urlString.isEmpty, let link = URL(string: urlString) else { continue }
      var attributes = body
      attributes[.link] = link
      text.append(NSAttributedString(string: "\n", attributes: body))
      text.append(
        NSAttributedString(
          string: urlString.replacingOccurrences(of: "https://", with: ""),
          attributes: attributes
        )
      )
    }

    #if SWG_DEV
    do {
      var dev = body
      dev[.font] = NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize)
      dev[.foregroundColor] = NSColor.systemOrange
      text.insert(
        NSAttributedString(
          string: "Development build. Debug Logging is on by default and automatic update checks are off.\n\n",
          attributes: dev
        ),
        at: 0
      )
    }
    let devSuffix = " (development build)"
    #else
    let devSuffix = ""
    #endif

    let versions = componentVersions()
    if !versions.isEmpty {
      var small = body
      small[.font] = NSFont.systemFont(ofSize: NSFont.labelFontSize - 1)
      small[.foregroundColor] = NSColor.secondaryLabelColor
      text.append(NSAttributedString(string: "\n\n" + versions, attributes: small))
    }

    NSApp.activate()
    NSApp.orderFrontStandardAboutPanel(options: [
      .applicationName: "SWG on Mac",
      .applicationVersion: (credits["version"] ?? "?") + devSuffix,
      .version: "",
      .credits: text,
    ])
  }

  static func componentVersions() -> String {
    guard let url = Bundle.main.resourceURL?.appendingPathComponent("VERSIONS"),
          let text = try? String(contentsOf: url, encoding: .utf8)
    else { return "" }
    let arm64 = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    return componentSummary(text, arm64: arm64)
  }

  // Lists only the engine and drivers this Mac runs: VERSIONS names both the x86_64 and the ARM64 set
  nonisolated static func componentSummary(_ text: String, arm64: Bool) -> String {
    var versions: [String: String] = [:]
    for line in text.split(separator: "\n") {
      let fields = line.split(separator: " ")
      guard fields.count >= 2, fields[1] != "none", fields[1] != "standin" else { continue }
      versions[String(fields[0])] = String(fields[1])
    }

    let suffix = arm64 ? "-arm64" : ""
    let engine = arm64 ? versions["mach9"].map { "Mach9 \($0)" } : versions["engine"].map { "Wine \($0)" }
    let parts = [
      versions["d9mt\(suffix)"].map { "d9mt \($0)" },
      versions["mullion\(suffix)"].map { "Mullion \($0)" },
      engine,
      versions["sparkle"].map { "Sparkle \($0)" },
    ]
    return parts.compactMap { $0 }.joined(separator: " · ")
  }
}

// MARK: - Collect Logs… (Resources/collect-logs.sh)

@MainActor @Observable
final class LogCollector {
  var busy = false

  func collect() {
    guard !busy else { return }
    busy = true
    let script = (Bundle.main.resourceURL ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
      .appendingPathComponent("collect-logs.sh")
    Task {
      let result = await ScriptOutput.run(script)
      let path = result.output
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .components(separatedBy: "\n")
        .last ?? ""
      let saved = result.status == 0 && FileManager.default.fileExists(atPath: path)
      finished(zip: saved ? path : nil, problem: result.failure("Log collection failed."))
    }
  }

  private func finished(zip: String?, problem: String?) {
    busy = false
    let alert = NSAlert()
    if let zip {
      let folder = FileManager.default.displayName(atPath: (zip as NSString).deletingLastPathComponent)
      alert.messageText = "Logs collected"
      alert.informativeText = "Saved \((zip as NSString).lastPathComponent) to \(folder).\n\n"
        + "Includes sanitized app, Wine, and graphics driver logs plus crash reports from the last 7 days. "
        + "Account names, emails, passwords, and serial numbers have been removed."
      alert.addButton(withTitle: "Close").keyEquivalent = "\r"
      alert.addButton(withTitle: "Show in Finder")
    } else {
      alert.alertStyle = .warning
      alert.messageText = "Could not collect logs"
      alert.informativeText = "\(problem ?? "Log collection failed.")\n\n"
        + "Logs are stored in ~/Library/Logs/SWG on Mac."
      alert.addButton(withTitle: "Close")
    }

    NSApp.activate()
    let response = alert.runModal()
    if let zip, response == .alertSecondButtonReturn {
      NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: zip)])
    }
  }
}

// MARK: - App menu commands

struct AppCommands: Commands {
  let store: ServerStore
  let updates: Updates
  let logs: LogCollector
  @Environment(\.openWindow) private var openWindow

  var body: some Commands {
    CommandGroup(replacing: .appInfo) {
      Button("About SWG on Mac") {
        AppActions.showAbout(credits: store.credits)
      }
      Button("Check for Updates…") {
        updates.checkForUpdates()
      }
      .disabled(!updates.available)
    }

    CommandGroup(replacing: .appSettings) {
      Button("Settings…") {
        store.refresh()
        openWindow(id: "settings")
      }
      .keyboardShortcut(",")

      Button(logs.busy ? "Collecting Logs…" : "Collect Logs…") {
        logs.collect()
      }
      .disabled(logs.busy)
    }

    CommandGroup(replacing: .newItem) {}
  }
}

// MARK: - AppDelegate

final class AppDelegate: NSObject, NSApplicationDelegate {
  var store: ServerStore?

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let store, store.isBusy else { return .terminateNow }
    let alert = NSAlert()
    alert.messageText = "SWG on Mac is still working"
    alert.informativeText = "Wait for the current operation to finish, or click Cancel first."
    alert.runModal()
    return .terminateCancel
  }
}

// MARK: - Headless CLI self-test (for macOS CI verification)

enum SelfTest {
  static func run() -> Int32 {
    let sampleInstance = """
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
          "d9mt": { "videoMemoryProfile": "auto" },
          "mullion": { "forceSdrOutput": true }
        },
        "game": {
          "gameMode": true,
          "nativeFullscreen": false,
          "metalHud": false,
          "metalHudPosition": "topcenter"
        },
        "keyboard": { "physicalKeyboard": false },
        "mouse": { "rawMouseLook": true, "mouseLookSpeed": 1.0 },
        "troubleshooting": { "debugLogging": false }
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
    """
    guard let data = sampleInstance.data(using: .utf8),
          let decoded = try? JSONDecoder().decode(ServerInstance.self, from: data)
    else {
      fputs("self-test failed: could not decode ADR 0004 ServerInstance\n", stderr)
      return 1
    }
    guard decoded.id == "swg-restoration",
          decoded.driver == .mullion,
          decoded.isLaunchable,
          decoded.playButtonLabel == "PLAY RESTORATION"
    else {
      fputs("self-test failed: unexpected decoded ServerInstance properties\n", stderr)
      return 1
    }

    let statusSample = """
    version=0.1.0
    channel=release
    macos_version=26.4
    rosetta=yes
    mullion_supported=yes
    engine_id=cx-26.3.0-8-x86_64
    engine_arch=x86_64
    engine_title=CrossOver 26.3 (Wine 11.0)
    engine_ready=no
    """
    let parsed = SystemStatus.parse(statusSample)
    guard parsed.rosettaInstalled, parsed.mullionSupported,
          parsed.shortEngineTitle == "CrossOver 26.3"
    else {
      fputs("self-test failed: SystemStatus.parse mismatch\n", stderr)
      return 1
    }

    guard swglStatusWorks() else {
      fputs("self-test failed: SWGL on Mac detection in SystemStatus\n", stderr)
      return 1
    }

    guard arm64StatusWorks() else {
      fputs("self-test failed: ARM64 SystemStatus\n", stderr)
      return 1
    }

    guard prefixStatesWork(decoded) else {
      fputs("self-test failed: prefix state across engine architectures\n", stderr)
      return 1
    }

    guard wineEnvironmentWorks() else {
      fputs("self-test failed: Wine tool environment\n", stderr)
      return 1
    }

    guard componentVersionsWork() else {
      fputs("self-test failed: component versions\n", stderr)
      return 1
    }

    guard FolderScanner.isExcludedExecutable("unins000.exe"),
          FolderScanner.isExcludedExecutable("sentinel-injector.exe"),
          !FolderScanner.isExcludedExecutable("SwgClient_r.exe"),
          FolderScanner.suggestedServerName(forFolder: "/Users/test/Library/Application Support/SWGLonMac/Game") == "SWG Legends",
          FolderScanner.suggestedServerName(forInstaller: "/tmp/SWG Restoration Install (1).exe") == "SWG Restoration",
          FolderScanner.suggestedExecutables(in: ["SwgClient_r.exe"]) == ("", "SwgClient_r.exe")
    else {
      fputs("self-test failed: FolderScanner checks failed\n", stderr)
      return 1
    }

    guard folderScansWork(decoded) else {
      fputs("self-test failed: folder scans of a symlinked folder or a Finder-visited drive_c\n", stderr)
      return 1
    }

    guard ReleaseNotes.plainText(html: "<h2>New</h2>\n<ul><li>A &amp; B</li><li>&#8220;C&#8221;</li></ul>")
      == "New\n• A & B\n• “C”"
    else {
      fputs("self-test failed: HTML release notes\n", stderr)
      return 1
    }

    print("self-test ok (channel=\(Updates.isDevBuild ? "dev" : "release"))")
    return 0
  }

  private static func swglStatusWorks() -> Bool {
    let detected = SystemStatus.parse(
      "swgl_detected=yes\nswgl_game_path=/tmp/SWGLonMac/Game\nswgl_has_settings=yes"
    )
    let absent = SystemStatus.parse("version=0.1.0")
    let no = SystemStatus.parse("swgl_detected=no\nswgl_game_path=\nswgl_has_settings=no")
    return detected.swglDetected && detected.swglGamePath == "/tmp/SWGLonMac/Game" && detected.swglHasSettings
      && [absent, no].allSatisfy { !$0.swglDetected && $0.swglGamePath.isEmpty && !$0.swglHasSettings }
  }

  private static let arm64Status = """
  macos_version=27.0
  rosetta=no
  mullion_supported=yes
  engine_id=mach9-v0.8.1-arm64
  engine_arch=aarch64
  engine_title=Mach9 v0.8.1 (ARM64EC + FEX)
  """

  private static func arm64StatusWorks() -> Bool {
    let binDir = "engines/mach9-v0.8.1-arm64/wine.app/Contents/SharedSupport/wine/bin"
    let explicit = SystemStatus.parse(arm64Status + "\nengine_bin_dir=/tmp/\(binDir)")
    let fallback = SystemStatus.parse(arm64Status + "\napp_support=/tmp/support")
    let x86 = SystemStatus.parse("rosetta=no\nengine_arch=x86_64\nengine_id=cx\napp_support=/tmp/support")
    return explicit.isArm64Engine && !explicit.rosettaInstalled && explicit.engineReadyForHost
      && explicit.shortEngineTitle == "Mach9 v0.8.1"
      && explicit.engineBinDir == "/tmp/\(binDir)"
      && fallback.engineBinDir == "/tmp/support/\(binDir)"
      && !x86.isArm64Engine && !x86.engineReadyForHost
      && x86.engineBinDir == "/tmp/support/engines/cx/bin"
  }

  private static func prefixStatesWork(_ server: ServerInstance) -> Bool {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("swg-self-test-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let prefix = root.appendingPathComponent("servers/\(server.id)/prefix")
    let stamp = prefix.appendingPathComponent(".engine-stamp")
    let status = SystemStatus.parse(arm64Status + "\napp_support=\(root.path)")
    do {
      try fm.createDirectory(at: prefix, withIntermediateDirectories: true)
      try Data("engine_id=cx-26.3.0-8-x86_64\nengine_arch=x86_64\n".utf8).write(to: stamp)
      guard FolderScanner.prefixState(server: server, status: status) == "engine-mismatch" else { return false }
      try Data("engine_id=mach9-v0.8.1-arm64\nengine_arch=aarch64\n".utf8).write(to: stamp)
      return FolderScanner.prefixState(server: server, status: status) == "ready"
    } catch {
      return false
    }
  }

  private static func wineEnvironmentWorks() -> Bool {
    let stale = ["WINELOADER", "SWG_APP_NAME", "WINE_MAC_APP_NAME", "WINE_MACDRV_MOUSE_SCALE",
      "WINE_MAC_STEAM_OVERLAY", "FEX_APP_DATA_LOCATION"]
    stale.forEach { setenv($0, "stale", 1) }
    defer { stale.forEach { unsetenv($0) } }
    let fexCache = SystemStatus.fexCache(home: "/tmp/home", serverId: "test")
    let arm64 = ServerStore.cleanWineEnvironment(home: "/tmp/home", prefix: "/tmp/prefix", fexCache: fexCache)
    let x86 = ServerStore.cleanWineEnvironment(home: "/tmp/home", prefix: "/tmp/prefix", fexCache: nil)
    return stale.allSatisfy { arm64[$0] != "stale" && x86[$0] == nil }
      && stale.filter { arm64[$0] != nil } == ["FEX_APP_DATA_LOCATION"]
      && arm64["FEX_APP_DATA_LOCATION"] == "/tmp/home/Library/Caches/SWG on Mac/shaders/test/fex"
      && arm64["WINEPREFIX"] == "/tmp/prefix"
      && arm64["FEX_HARDWARE_TSO"] == "1"
      && arm64["WINE_COMPATDB"] == "exe=*;dxgi=wined3d"
      && x86["WINE_COMPATDB"] == "v=5\nname=swg-on-mac;exe=*;dxgi=wined3d"
  }

  private static func componentVersionsWork() -> Bool {
    let shared = "app 0.1.0\nmullion 6ef43e2\nengine cx-26.3.0-8-x86_64\nsparkle 2.9.0\n"
    let arm64 = "mach9 v0.8.1\nmullion-arm64 21cb435\nfex 361851d\n"
    let both = shared + arm64 + "d9mt 1a2b3c4\nd9mt-arm64 d032085\n"
    let standin = shared + arm64 + "d9mt 1a2b3c4\nd9mt-arm64 standin\n"
    let arm64Only = shared + arm64 + "d9mt none\nd9mt-arm64 d032085\n"
    let arm64Tail = "Mullion 21cb435 · Mach9 v0.8.1 · Sparkle 2.9.0"
    let x86Tail = "Mullion 6ef43e2 · Wine cx-26.3.0-8-x86_64 · Sparkle 2.9.0"
    return AppActions.componentSummary(both, arm64: true) == "d9mt d032085 · \(arm64Tail)"
      && AppActions.componentSummary(both, arm64: false) == "d9mt 1a2b3c4 · \(x86Tail)"
      && AppActions.componentSummary(standin, arm64: true) == arm64Tail
      && AppActions.componentSummary(arm64Only, arm64: false) == x86Tail
  }

  private static func folderScansWork(_ server: ServerInstance) -> Bool {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("swg-self-test-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let game = root.appendingPathComponent("game")
    let link = root.appendingPathComponent("link")
    let driveC = root.appendingPathComponent("servers/\(server.id)/prefix/drive_c")
    do {
      try fm.createDirectory(at: game.appendingPathComponent("bin"), withIntermediateDirectories: true)
      try fm.createDirectory(at: driveC.appendingPathComponent("Games"), withIntermediateDirectories: true)
      try Data().write(to: game.appendingPathComponent("bin/SwgClient_r.exe"))
      try Data().write(to: driveC.appendingPathComponent(".DS_Store"))
      try fm.createSymbolicLink(at: link, withDestinationURL: game)
    } catch {
      return false
    }
    return FolderScanner.scanExecutables(in: link) == ["bin/SwgClient_r.exe"]
      && FolderScanner.inspectDriveC(server: server, appSupport: root.path) == ["C:/Games"]
  }
}

// MARK: - App

@main
struct SWGonMacApp: App {
  @NSApplicationDelegateAdaptor private var delegate: AppDelegate
  private let store = ServerStore()
  private let updates = Updates()
  private let logs = LogCollector()

  init() {
    if CommandLine.arguments.contains("--self-test") {
      exit(SelfTest.run())
    }
  }

  var body: some Scene {
    Window("SWG on Mac", id: "main") {
      MainView(store: store)
        .onAppear {
          delegate.store = store
          store.updates = updates
          if !updates.available {
            updates.isBusy = { [store] in store.isBusy }
            updates.sheetOpen = { [store] in
              store.sheetOpen || store.pendingExecutableSelectionServerId != nil
            }
            updates.closeSheets = { [store] in
              store.pendingExecutableSelectionServerId = nil
              store.closeSheets += 1
            }
            store.onIdle = { [updates] in updates.operationIdle() }
            updates.start()
          }
          store.refresh()
          NSApp.activate()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
          if !store.isBusy && !store.savingSetting { store.refresh() }
        }
    }
    .windowStyle(.hiddenTitleBar)
    .windowResizability(.contentMinSize)
    .defaultSize(width: 960, height: 620)
    .defaultLaunchBehavior(.presented)
    .restorationBehavior(.disabled)
    .commands { AppCommands(store: store, updates: updates, logs: logs) }

    Window("SWG on Mac Settings", id: "settings") {
      SettingsView(store: store, updates: updates, logs: logs)
    }
    .windowResizability(.contentMinSize)
    .defaultSize(width: 760, height: 540)
    .defaultLaunchBehavior(.suppressed)
    .restorationBehavior(.disabled)
  }
}
