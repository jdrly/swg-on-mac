// Domain models (matching ADR 0004 JSON schemas for app.json and instance.json),
// folder/executable scanning helpers, and ServerStore which drives Resources/swg.sh.
//
// Single-writer contract (ADR 0004): Resources/swg.sh owns all writes to app.json,
// instance.json, prefix/.engine-stamp, and servers/<id>/runtime/. The SwiftUI app
// reads metadata for display and sends every create, update, settings, launch, reset,
// and remove operation through swg.sh.

import AppKit
import Foundation
import SwiftUI

// MARK: - Schema enums & models (ADR 0004)

enum GraphicsDriver: String, Codable, CaseIterable, Identifiable, Sendable {
  case d9mt
  case mullion

  var id: Self { self }

  var displayName: String {
    switch self {
    case .d9mt: "DirectX 9 (d9mt)"
    case .mullion: "DirectX 12 (Mullion)"
    }
  }

  var badgeLabel: String {
    switch self {
    case .d9mt: "d9mt (DX9)"
    case .mullion: "Mullion (DX12)"
    }
  }

  var shortDescription: String {
    switch self {
    case .d9mt: "Classic and 64-bit DX9 clients"
    case .mullion: "Requires macOS 26.4 or later"
    }
  }

  var settingsDescription: String {
    switch self {
    case .d9mt: "d9mt translates Direct3D 9 straight to Metal for classic and 64-bit clients."
    case .mullion: "DirectX 12 on Mullion requires macOS 26.4 or later."
    }
  }
}

enum ServerSource: String, Codable, Sendable {
  case installer
  case linked
}

enum VideoMemoryProfile: String, Codable, CaseIterable, Identifiable, Sendable {
  case auto, low, medium, high, ultra, unlimited

  var id: Self { self }

  var title: String {
    switch self {
    case .auto: "Automatic"
    case .low: "Low"
    case .medium: "Medium"
    case .high: "High"
    case .ultra: "Ultra"
    case .unlimited: "Unlimited"
    }
  }
}

enum MetalHudPosition: String, Codable, CaseIterable, Identifiable, Sendable {
  case topleft, topcenter, topright
  case centerleft, centered, centerright
  case bottomleft, bottomcenter, bottomright

  var id: Self { self }

  var title: String {
    switch self {
    case .topleft: "Top Left"
    case .topcenter: "Top Center"
    case .topright: "Top Right"
    case .centerleft: "Center Left"
    case .centered: "Centered"
    case .centerright: "Center Right"
    case .bottomleft: "Bottom Left"
    case .bottomcenter: "Bottom Center"
    case .bottomright: "Bottom Right"
    }
  }
}

struct AppState: Codable, Equatable, Sendable {
  let schemaVersion: Int
  var activeServerId: String?
  var checkForUpdates: Bool
}

struct ServerInstance: Codable, Identifiable, Equatable, Sendable {
  struct LauncherConfig: Codable, Equatable, Sendable {
    var executable: String?
    var arguments: [String]
    var workingDirectory: String?
  }

  struct DirectClientConfig: Codable, Equatable, Sendable {
    var executable: String
    var arguments: [String]
    var enabled: Bool
  }

  struct D9MTSettings: Codable, Equatable, Sendable {
    var videoMemoryProfile: VideoMemoryProfile
  }

  struct MullionSettings: Codable, Equatable, Sendable {
    var forceSdrOutput: Bool
  }

  struct GraphicsSettings: Codable, Equatable, Sendable {
    var retinaMode: Bool
    var vsync: Bool
    var frameRateLimit: Int
    var d9mt: D9MTSettings
    var mullion: MullionSettings
  }

  struct GameSectionSettings: Codable, Equatable, Sendable {
    var gameMode: Bool
    var nativeFullscreen: Bool
    var metalHud: Bool
    var metalHudPosition: MetalHudPosition
  }

  struct KeyboardSettings: Codable, Equatable, Sendable {
    var physicalKeyboard: Bool
  }

  struct MouseSettings: Codable, Equatable, Sendable {
    var rawMouseLook: Bool
    var mouseLookSpeed: Double
  }

  struct TroubleshootingSettings: Codable, Equatable, Sendable {
    var debugLogging: Bool
  }

  struct SettingsGroup: Codable, Equatable, Sendable {
    var graphics: GraphicsSettings
    var game: GameSectionSettings
    var keyboard: KeyboardSettings
    var mouse: MouseSettings
    var troubleshooting: TroubleshootingSettings
  }

  struct PrefixInfo: Codable, Equatable, Sendable {
    var mode: String
    var engineId: String?
    var engineArch: String?
    var d3dxInstalled: Bool
    var driverApplied: String?
    var updatedAt: String?
  }

  let schemaVersion: Int
  let id: String
  var displayName: String
  let source: ServerSource
  var gamePath: String?
  var launcher: LauncherConfig
  var directClient: DirectClientConfig?
  var driver: GraphicsDriver
  var settings: SettingsGroup
  var prefix: PrefixInfo
  let createdAt: String
  var lastPlayedAt: String?

  var isLaunchable: Bool {
    if let direct = directClient, direct.enabled, !direct.executable.isEmpty { return true }
    return launcher.executable?.isEmpty == false
  }

  var activeExecutable: String? {
    if let direct = directClient, direct.enabled, !direct.executable.isEmpty {
      return direct.executable
    }
    return launcher.executable
  }

  var usingDirectClient: Bool {
    directClient?.enabled == true && directClient?.executable.isEmpty == false
  }

  var playButtonLabel: String {
    let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = trimmed.lowercased()
    if lower.hasPrefix("swg "), trimmed.count > 4 {
      return "PLAY " + trimmed.dropFirst(4).uppercased()
    }
    return "PLAY " + trimmed.uppercased()
  }

  func resolvedGamePath(appSupport: String) -> String {
    if source == .installer {
      return (appSupport as NSString).appendingPathComponent("servers/\(id)/game")
    }
    return gamePath ?? ""
  }
}

// MARK: - System status (parsed from swg.sh status)

struct SystemStatus: Equatable, Sendable {
  var raw: [String: String] = [:]

  var version: String { raw["version"] ?? "?" }
  var channel: String { raw["channel"] ?? "release" }
  var macosVersion: String { raw["macos_version"] ?? "?" }
  var arch: String { raw["arch"] ?? "arm64" }
  var appleSilicon: Bool { arch == "arm64" }
  var rosettaInstalled: Bool { raw["rosetta"] == "yes" }
  var mullionSupported: Bool { raw["mullion_supported"] == "yes" }
  var engineId: String { raw["engine_id"] ?? "cx-26.3.0-8-x86_64" }
  var engineArch: String { raw["engine_arch"] ?? "x86_64" }
  var engineTitle: String { raw["engine_title"] ?? "CrossOver 26.3" }
  var engineReady: Bool { raw["engine_ready"] == "yes" }
  var gamemodeReady: Bool { raw["gamemode_ready"] == "yes" }
  var activeServerId: String { raw["active_server_id"] ?? "" }
  var checkForUpdates: Bool { raw["check_for_updates"] != "false" }
  var appSupport: String { raw["app_support"] ?? SystemStatus.defaultAppSupport() }

  var shortEngineTitle: String {
    if let paren = engineTitle.firstIndex(of: "(") {
      return String(engineTitle[..<paren]).trimmingCharacters(in: .whitespaces)
    }
    return engineTitle
  }

  var driversDisplay: String { mullionSupported ? "d9mt & Mullion" : "d9mt (DX9)" }

  var macosDisplay: String {
    let tag = mullionSupported ? "DX12 ready" : "DX9 only"
    return "\(macosVersion) (\(tag))"
  }

  var allGood: Bool { appleSilicon && rosettaInstalled }

  static func parse(_ output: String) -> SystemStatus {
    var dict: [String: String] = [:]
    for line in output.split(separator: "\n") {
      guard let eq = line.firstIndex(of: "=") else { continue }
      dict[String(line[..<eq])] = String(line[line.index(after: eq)...])
    }
    return SystemStatus(raw: dict)
  }

  static func effectiveHome() -> String {
    if let root = ProcessInfo.processInfo.environment["SWG_ON_MAC_ROOT"], !root.isEmpty {
      return (root as NSString).appendingPathComponent("home")
    }
    return NSHomeDirectory()
  }

  static func defaultAppSupport() -> String {
    (effectiveHome() as NSString).appendingPathComponent("Library/Application Support/SWG on Mac")
  }
}

// MARK: - Folder & executable inspection helpers

enum FolderScanner {
  // Mirrors swg.sh is_excluded_exe so UI scanning matches backend scanning.
  static func isExcludedExecutable(_ fileName: String) -> Bool {
    let lower = fileName.lowercased()
    if !lower.hasSuffix(".exe") { return true }
    if lower.hasPrefix("unins") || lower.hasPrefix("setup") || lower.hasPrefix("install")
      || lower.hasPrefix("vc_redist") || lower.hasPrefix("crashreporter")
    {
      return true
    }
    if lower.contains("webview2") { return true }
    return lower == "sentinel-injector.exe" || lower == "dxsetup.exe"
  }

  static func isSWGLonMacFolder(_ path: String) -> Bool {
    let normalized = (path as NSString).standardizingPath
    return normalized.hasSuffix("/SWGLonMac/Game")
  }

  static func suggestedServerName(forFolder path: String) -> String {
    if isSWGLonMacFolder(path) { return "SWG Legends" }
    let base = (path as NSString).lastPathComponent
    return base.isEmpty ? "SWG Server" : base
  }

  static func suggestedServerName(forInstaller path: String) -> String {
    var stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    // Strip trailing "(1)", "(2)", etc.
    if let regex = try? NSRegularExpression(pattern: #"\s*\(\d+\)\s*$"#) {
      let range = NSRange(stem.startIndex..<stem.endIndex, in: stem)
      stem = regex.stringByReplacingMatches(in: stem, range: range, withTemplate: "")
    }
    // Replace underscores/hyphens with spaces and trim installer suffixes
    stem = stem.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
    for suffix in [" launcher setup", " setup", " installer", " install"] {
      if stem.lowercased().hasSuffix(suffix) {
        stem = String(stem.dropLast(suffix.count))
      }
    }
    let cleaned = stem.trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? "SWG Server" : cleaned
  }

  static func isNSISInstaller(_ url: URL) -> Bool {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
    defer { try? handle.close() }
    let marker = Data("NullsoftInst".utf8)
    // NSIS header sits near the start of the PE overlay (within first 512 KB for NSIS-3).
    guard let chunk = try? handle.read(upToCount: 512 * 1024) else { return false }
    return chunk.range(of: marker) != nil
  }

  static func scanExecutables(in directory: URL, maxDepth: Int = 2) -> [String] {
    let fm = FileManager.default
    let root = directory.standardizedFileURL.path
    var results: [String] = []

    func walk(_ current: URL, depth: Int) {
      guard let entries = try? fm.contentsOfDirectory(
        at: current,
        includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
        options: [.skipsHiddenFiles]
      ) else { return }
      for entry in entries {
        let vals = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        if vals?.isRegularFile == true {
          let name = entry.lastPathComponent
          if !isExcludedExecutable(name) {
            let full = entry.standardizedFileURL.path
            if full.hasPrefix(root + "/") {
              results.append(String(full.dropFirst(root.count + 1)))
            }
          }
        } else if vals?.isDirectory == true, depth < maxDepth {
          walk(entry, depth: depth + 1)
        }
      }
    }

    walk(directory, depth: 0)
    return results.sorted()
  }

  static func autoDetect(in candidates: [String]) -> (launcher: String?, directClient: String?) {
    var launcher: String?
    var direct: String?
    for rel in candidates {
      let base = (rel as NSString).lastPathComponent.lowercased()
      if direct == nil, base.hasPrefix("swgclient") {
        direct = rel
        continue
      }
      if launcher == nil, base.contains("launcher") {
        launcher = rel
      }
    }
    return (launcher, direct)
  }

  static func abbreviateHome(_ path: String) -> String {
    let home = NSHomeDirectory()
    if path == home { return "~" }
    if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
    return path
  }

  // Read-only inspection mirroring swg.sh inspect_drive_c so Reset Prefix can warn the player
  // before confirming deletion or offering --preserve-drive-c.
  static func inspectDriveC(server: ServerInstance, appSupport: String) -> [String] {
    var found: [String] = []
    if let exe = server.launcher.executable, exe.hasPrefix("C:/") {
      found.append("Launcher: \(exe)")
    }
    if let cwd = server.launcher.workingDirectory, cwd.hasPrefix("C:/") {
      found.append("Launcher working directory: \(cwd)")
    }
    if let dc = server.directClient, dc.executable.hasPrefix("C:/") {
      found.append("Direct game client: \(dc.executable)")
    }

    let fm = FileManager.default
    let driveC = (appSupport as NSString).appendingPathComponent("servers/\(server.id)/prefix/drive_c")
    guard fm.fileExists(atPath: driveC) else { return found }

    let ignoredRoot: Set<String> = [
      "windows", "Windows", "Program Files", "Program Files (x86)", "ProgramData", "users", "openal", "d9mt",
    ]
    if let rootItems = try? fm.contentsOfDirectory(atPath: driveC) {
      for item in rootItems.sorted() where !ignoredRoot.contains(item) {
        found.append("C:/\(item)")
      }
    }

    let ignoredPF: Set<String> = [
      "Common Files", "Internet Explorer", "Windows Media Player", "Windows NT", "Windows Photo Viewer",
    ]
    for pf in ["Program Files", "Program Files (x86)"] {
      let dir = (driveC as NSString).appendingPathComponent(pf)
      if let subs = try? fm.contentsOfDirectory(atPath: dir) {
        for sub in subs.sorted() where !ignoredPF.contains(sub) {
          found.append("C:/\(pf)/\(sub)")
        }
      }
    }

    let ignoredPD: Set<String> = ["Microsoft", "Package Cache"]
    let pdDir = (driveC as NSString).appendingPathComponent("ProgramData")
    if let subs = try? fm.contentsOfDirectory(atPath: pdDir) {
      for sub in subs.sorted() where !ignoredPD.contains(sub) {
        found.append("C:/ProgramData/\(sub)")
      }
    }

    let ignoredAppData: Set<String> = ["Temp", "Microsoft", "Packages", "D3DSCache"]
    let usersDir = (driveC as NSString).appendingPathComponent("users")
    if let users = try? fm.contentsOfDirectory(atPath: usersDir) {
      for user in users.sorted() {
        for scope in ["AppData/Local", "AppData/Roaming"] {
          let dir = ((usersDir as NSString).appendingPathComponent(user) as NSString).appendingPathComponent(scope)
          if let subs = try? fm.contentsOfDirectory(atPath: dir) {
            for sub in subs.sorted() where !ignoredAppData.contains(sub) {
              found.append("C:/users/\(user)/\(scope)/\(sub)")
            }
          }
        }
      }
    }

    return found
  }

  // Authoritative physical prefix state read from prefix/.engine-stamp (ADR 0004).
  static func prefixState(server: ServerInstance, status: SystemStatus) -> String {
    let prefixDir = (status.appSupport as NSString).appendingPathComponent("servers/\(server.id)/prefix")
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: prefixDir, isDirectory: &isDir), isDir.boolValue else {
      return "missing"
    }
    let stampPath = (prefixDir as NSString).appendingPathComponent(".engine-stamp")
    guard let text = try? String(contentsOfFile: stampPath, encoding: .utf8) else {
      return "stamp-missing"
    }
    var kv: [String: String] = [:]
    for line in text.split(separator: "\n") {
      guard let eq = line.firstIndex(of: "=") else { continue }
      kv[String(line[..<eq])] = String(line[line.index(after: eq)...])
    }
    guard let eid = kv["engine_id"], !eid.isEmpty,
          let earch = kv["engine_arch"], !earch.isEmpty
    else {
      return "stamp-missing"
    }
    if eid != status.engineId || earch != status.engineArch {
      return "engine-mismatch"
    }
    if kv["driver_applied"] != server.driver.rawValue {
      return "needs-repair"
    }
    if server.driver == .d9mt && kv["d3dx_installed"] != "true" {
      return "needs-repair"
    }
    return "ready"
  }
}

// MARK: - LineReader (thread-safe pipe splitter)

final class LineReader: @unchecked Sendable {
  private var buffer = Data()
  private let lock = NSLock()
  private let emit: @Sendable (String) -> Void

  init(emit: @escaping @Sendable (String) -> Void) { self.emit = emit }

  func feed(_ data: Data) {
    lock.lock()
    buffer.append(data)
    var lines: [String] = []
    while let nl = buffer.firstIndex(of: 0x0A) {
      lines.append(String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self))
      buffer.removeSubrange(buffer.startIndex...nl)
    }
    lock.unlock()
    lines.forEach(emit)
  }

  func finish() {
    lock.lock()
    let rest = buffer.isEmpty ? nil : String(decoding: buffer, as: UTF8.self)
    buffer.removeAll()
    lock.unlock()
    if let rest, !rest.isEmpty { emit(rest) }
  }
}

// MARK: - ServerStore

@MainActor @Observable
final class ServerStore {
  enum OperationKind: String, Equatable {
    case runInstaller
    case linkFolder
    case launch
    case resetPrefix
    case removeServer

    var title: String {
      switch self {
      case .runInstaller: "Installing server"
      case .linkFolder: "Linking folder"
      case .launch: "Launching"
      case .resetPrefix: "Resetting Wine prefix"
      case .removeServer: "Removing server"
      }
    }
  }

  enum OperationPhase: Equatable {
    case idle
    case working(OperationKind)
    case succeeded(OperationKind, String)
    case failed(OperationKind, String)
  }

  struct UnreadableServer: Identifiable, Equatable, Sendable {
    let id: String
    let reason: String
  }

  struct TransferProgress: Equatable {
    var label: String
    var done: Int64
    var total: Int64
  }

  struct PhaseStep: Identifiable, Equatable {
    let id: Int
    let title: String
  }

  static let installerSteps = [
    PhaseStep(id: 1, title: "Wine engine"),
    PhaseStep(id: 2, title: "Isolated prefix"),
    PhaseStep(id: 3, title: "Graphics driver"),
    PhaseStep(id: 4, title: "Server installer"),
  ]

  static let launchSteps = [
    PhaseStep(id: 1, title: "Wine engine"),
    PhaseStep(id: 2, title: "Isolated prefix"),
    PhaseStep(id: 3, title: "Graphics driver"),
    PhaseStep(id: 4, title: "Launch"),
  ]

  static let linkSteps = [
    PhaseStep(id: 1, title: "Link folder"),
    PhaseStep(id: 2, title: "Isolated prefix"),
    PhaseStep(id: 3, title: "Graphics driver"),
  ]

  static let resetSteps = [
    PhaseStep(id: 1, title: "Reset prefix"),
    PhaseStep(id: 2, title: "Rebuild prefix"),
    PhaseStep(id: 3, title: "Graphics driver"),
  ]

  static let fpsLimits: [(Int, String)] = [
    (0, "Off"), (30, "30 fps"), (40, "40 fps"), (45, "45 fps"), (60, "60 fps"),
  ]

  static let mouseSpeeds: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

  var status = SystemStatus()
  var loaded = false
  var servers: [ServerInstance] = []
  var unreadableServers: [UnreadableServer] = []
  var prefixStates: [String: String] = [:]
  var activeServerId: String?
  var settingsServerId: String?

  var phase: OperationPhase = .idle
  var runningServerIds: Set<String> = []
  var stepIndex: Int?
  var step = ""
  var progress: TransferProgress?
  var log: [String] = []
  var warnings: [String] = []
  var lastCandidates: [String] = []
  var lastCreatedId: String?
  var pendingExecutableSelectionServerId: String?

  var savingSetting = false
  var settingError: String?
  var utilityMessage: String?
  var nonDigitLayout: (name: String, keys: String)?

  var sheetOpen = false
  var closeSheets = 0
  let credits: [String: String]

  var onIdle: (() -> Void)?
  var updates: Updates?

  private var process: Process?
  private var activeOperationId: UUID?
  private var runningLaunches: [String: Process] = [:]
  private var launchErrors: [String: String] = [:]
  private var launchMessages: [String: String] = [:]
  private var stoppedServerIds: Set<String> = []
  private var lastError: String?
  private var doneMessage: String?
  private let script: URL

  init() {
    let res = Bundle.main.resourceURL ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    script = res.appendingPathComponent("swg.sh")
    credits = ServerStore.readProperties(res.appendingPathComponent("app.properties"))
  }

  var isBusy: Bool {
    if case .working = phase { return true }
    return false
  }

  func isPlaying(serverId: String) -> Bool {
    runningServerIds.contains(serverId)
  }

  var appVersion: String { credits["version"] ?? status.version }

  var activeServer: ServerInstance? {
    if let activeServerId, let match = servers.first(where: { $0.id == activeServerId }) {
      return match
    }
    return servers.first
  }

  var settingsServer: ServerInstance? {
    if let settingsServerId, let match = servers.first(where: { $0.id == settingsServerId }) {
      return match
    }
    return activeServer
  }

  func currentSteps(for kind: OperationKind) -> [PhaseStep] {
    switch kind {
    case .runInstaller: Self.installerSteps
    case .linkFolder: Self.linkSteps
    case .launch: Self.launchSteps
    case .resetPrefix: Self.resetSteps
    case .removeServer: []
    }
  }

  func prefixState(for server: ServerInstance) -> String {
    prefixStates[server.id] ?? "missing"
  }

  func prefixMismatch(for server: ServerInstance) -> Bool {
    let s = prefixState(for: server)
    return s == "stamp-missing" || s == "engine-mismatch"
  }

  // MARK: Refresh

  func refresh(then: (() -> Void)? = nil) {
    let scriptURL = script
    Task {
      await loadState(scriptURL: scriptURL)
      then?()
    }
  }

  private func loadState(scriptURL: URL) async {
    nonDigitLayout = NumberRow.nonDigitLayout()
    let statusOut = await Self.capture(script: scriptURL, arguments: ["status"])
    let parsedStatus = SystemStatus.parse(statusOut)
    let listOut = await Self.capture(script: scriptURL, arguments: ["server-list"])
    let ids = listOut.split(separator: "\n").map(String.init).filter { !$0.isEmpty }

    let decoder = JSONDecoder()
    var loadedServers: [ServerInstance] = []
    var unreadable: [UnreadableServer] = []
    var states: [String: String] = [:]

    for id in ids {
      let jsonPath = (parsedStatus.appSupport as NSString).appendingPathComponent("servers/\(id)/instance.json")
      guard let data = try? Data(contentsOf: URL(fileURLWithPath: jsonPath)) else {
        unreadable.append(UnreadableServer(id: id, reason: "Could not read instance.json."))
        continue
      }
      if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
         let sv = obj["schemaVersion"] as? Int,
         sv != 1
      {
        unreadable.append(
          UnreadableServer(
            id: id,
            reason: sv > 1
              ? "Unsupported schemaVersion \(sv) (this version supports schemaVersion 1)."
              : "Invalid schemaVersion \(sv) in instance.json."
          )
        )
        continue
      }
      do {
        let decoded = try decoder.decode(ServerInstance.self, from: data)
        loadedServers.append(decoded)
        states[decoded.id] = FolderScanner.prefixState(server: decoded, status: parsedStatus)
      } catch {
        unreadable.append(
          UnreadableServer(id: id, reason: "Unreadable instance.json: \(error.localizedDescription)")
        )
      }
    }

    status = parsedStatus
    servers = loadedServers
    unreadableServers = unreadable
    prefixStates = states
    if !parsedStatus.activeServerId.isEmpty, loadedServers.contains(where: { $0.id == parsedStatus.activeServerId }) {
      activeServerId = parsedStatus.activeServerId
    } else {
      activeServerId = loadedServers.first?.id
    }
    if settingsServerId == nil || !loadedServers.contains(where: { $0.id == settingsServerId }) {
      settingsServerId = activeServerId
    }
    if let updates, !Updates.isDevBuild {
      updates.automaticChecks = parsedStatus.checkForUpdates
    }
    loaded = true
  }

  // MARK: App & server mutations (all routed through swg.sh)

  func selectServer(_ id: String) {
    guard activeServerId != id else { return }
    activeServerId = id
    settingsServerId = id
    let scriptURL = script
    Task {
      _ = await Self.capture(script: scriptURL, arguments: ["app-set", "activeServerId", id])
    }
  }

  func setCheckForUpdates(_ enabled: Bool) {
    guard !Updates.isDevBuild else { return }
    savingSetting = true
    settingError = nil
    updates?.automaticChecks = enabled
    let scriptURL = script
    Task {
      let out = await Self.capture(script: scriptURL, arguments: ["app-set", "checkForUpdates", enabled ? "true" : "false"])
      if !out.contains("@done ") {
        settingError = Self.extractError(from: out) ?? "Could not save update preference."
      }
      await loadState(scriptURL: scriptURL)
      savingSetting = false
    }
  }

  func setServerSetting(serverId: String, key: String, value: String) {
    savingSetting = true
    settingError = nil
    let scriptURL = script
    Task {
      let out = await Self.capture(script: scriptURL, arguments: ["server-set", serverId, key, value])
      if !out.contains("@done ") {
        settingError = Self.extractError(from: out) ?? "Could not save setting."
      }
      await loadState(scriptURL: scriptURL)
      savingSetting = false
    }
  }

  func updateExecutables(
    serverId: String,
    launcher: String?,
    directClient: String?,
    directClientEnabled: Bool,
    then: ((String?) -> Void)? = nil
  ) {
    savingSetting = true
    settingError = nil
    var args = ["server-update", serverId]
    if let launcher, !launcher.isEmpty {
      args += ["--launcher", launcher]
    } else {
      args += ["--clear-launcher"]
    }
    if let directClient, !directClient.isEmpty {
      args += ["--direct-client", directClient, "--direct-client-enabled", directClientEnabled ? "true" : "false"]
    } else {
      args += ["--clear-direct-client"]
    }
    let scriptURL = script
    Task {
      let out = await Self.capture(script: scriptURL, arguments: args)
      let err: String? = out.contains("@done ") ? nil : (Self.extractError(from: out) ?? "Could not update executables.")
      if let err { settingError = err }
      await loadState(scriptURL: scriptURL)
      savingSetting = false
      then?(err)
    }
  }

  func scanServerExecutables(serverId: String) async -> [String] {
    let out = await Self.capture(script: script, arguments: ["scan-executables", serverId])
    return out.split(separator: "\n").map(String.init).filter { !$0.isEmpty && !$0.hasPrefix("@") }
  }

  // MARK: Streaming operations (@phase / @step / @progress / @warn / @error / @done)

  func runInstallerNew(installerPath: String, name: String, driver: GraphicsDriver) {
    let args = [
      "run-installer",
      "--installer", installerPath,
      "--name", name,
      "--driver", driver.rawValue,
    ]
    startOperation(.runInstaller, arguments: args) { [weak self] in
      guard let self, let id = self.lastCreatedId else { return }
      self.selectServer(id)
      if let created = self.servers.first(where: { $0.id == id }), !created.isLaunchable {
        self.pendingExecutableSelectionServerId = id
      }
    }
  }

  func runInstallerExisting(serverId: String, installerPath: String) {
    let args = ["run-installer", "--id", serverId, "--installer", installerPath]
    startOperation(.runInstaller, arguments: args) { [weak self] in
      guard let self else { return }
      if let updated = self.servers.first(where: { $0.id == serverId }), !updated.isLaunchable {
        self.pendingExecutableSelectionServerId = serverId
      }
    }
  }

  func linkExistingFolder(
    folderPath: String,
    name: String,
    driver: GraphicsDriver,
    launcher: String?,
    directClient: String?,
    directClientEnabled: Bool
  ) {
    var args = [
      "link-folder",
      "--path", folderPath,
      "--name", name,
      "--driver", driver.rawValue,
    ]
    if let launcher, !launcher.isEmpty {
      args += ["--launcher", launcher]
    }
    if let directClient, !directClient.isEmpty {
      args += ["--direct-client", directClient]
    }
    let scriptURL = script
    startOperation(.linkFolder, arguments: args) { [weak self] in
      guard let self, let id = self.lastCreatedId else { return }
      self.selectServer(id)
      // Honor explicit "None" choices (swg.sh link-folder auto-detects omitted flags) and directClient.enabled.
      let created = self.servers.first(where: { $0.id == id })
      let wantLauncher = launcher?.isEmpty == false ? launcher : nil
      let wantDirect = directClient?.isEmpty == false ? directClient : nil
      let wantDirectEnabled = wantDirect != nil && directClientEnabled
      let needsUpdate = (created?.launcher.executable != wantLauncher)
        || (created?.directClient?.executable != wantDirect)
        || ((created?.directClient?.enabled ?? false) != wantDirectEnabled)
      if needsUpdate {
        var updateArgs = ["server-update", id]
        if let wantLauncher {
          updateArgs += ["--launcher", wantLauncher]
        } else {
          updateArgs += ["--clear-launcher"]
        }
        if let wantDirect {
          updateArgs += ["--direct-client", wantDirect, "--direct-client-enabled", wantDirectEnabled ? "true" : "false"]
        } else {
          updateArgs += ["--clear-direct-client"]
        }
        Task {
          let out = await Self.capture(script: scriptURL, arguments: updateArgs)
          if !out.contains("@done ") {
            let err = Self.extractError(from: out) ?? "Linked folder, but could not save executable selection."
            self.phase = .failed(.linkFolder, err)
          }
          await self.loadState(scriptURL: scriptURL)
        }
      }
    }
  }

  func launch(serverId: String, direct: Bool = false) {
    guard !isBusy, !isPlaying(serverId: serverId) else { return }
    var args = ["launch", serverId]
    if direct { args.append("--direct") }
    startOperation(.launch, arguments: args, serverId: serverId)
  }

  func resetPrefix(serverId: String, preserveDriveC: Bool) {
    var args = ["reset-prefix", serverId, "--confirm"]
    if preserveDriveC { args.append("--preserve-drive-c") }
    startOperation(.resetPrefix, arguments: args)
  }

  func removeServer(serverId: String, deleteGame: Bool?) {
    var args = ["server-remove", serverId]
    if let deleteGame {
      args.append(deleteGame ? "--delete-game" : "--keep-game")
    }
    startOperation(.removeServer, arguments: args)
  }

  // MARK: Prefix troubleshooting helpers (winecfg & stop leftover Wine processes)

  func openWinecfg(serverId: String) {
    utilityMessage = nil
    settingError = nil
    let engineWine = (status.appSupport as NSString).appendingPathComponent("engines/\(status.engineId)/bin/wine")
    let prefixDir = (status.appSupport as NSString).appendingPathComponent("servers/\(serverId)/prefix")
    guard FileManager.default.isExecutableFile(atPath: engineWine) else {
      settingError = "Wine engine is not installed yet. Launch or install a server first."
      return
    }
    guard FileManager.default.fileExists(atPath: prefixDir) else {
      settingError = "Wine prefix has not been created for this server yet."
      return
    }
    let home = SystemStatus.effectiveHome()
    let env = Self.cleanWineEnvironment(home: home, prefix: prefixDir)
    DispatchQueue.global(qos: .userInitiated).async {
      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: engineWine)
      proc.arguments = ["winecfg"]
      proc.environment = env
      proc.standardInput = FileHandle.nullDevice
      proc.standardOutput = FileHandle.nullDevice
      proc.standardError = FileHandle.nullDevice
      do {
        try proc.run()
        DispatchQueue.main.async {
          MainActor.assumeIsolated { self.utilityMessage = "Opened winecfg for this server's prefix." }
        }
      } catch {
        DispatchQueue.main.async {
          MainActor.assumeIsolated { self.settingError = "Could not open winecfg: \(error.localizedDescription)" }
        }
      }
    }
  }

  func endLeftoverProcesses(serverId: String) {
    utilityMessage = nil
    settingError = nil
    let wineserver = (status.appSupport as NSString).appendingPathComponent("engines/\(status.engineId)/bin/wineserver")
    let prefixDir = (status.appSupport as NSString).appendingPathComponent("servers/\(serverId)/prefix")
    guard FileManager.default.isExecutableFile(atPath: wineserver),
          FileManager.default.fileExists(atPath: prefixDir)
    else {
      utilityMessage = "No running Wine processes found for this prefix."
      return
    }
    if runningServerIds.contains(serverId) {
      stoppedServerIds.insert(serverId)
    }
    let home = SystemStatus.effectiveHome()
    let env = Self.cleanWineEnvironment(home: home, prefix: prefixDir)
    DispatchQueue.global(qos: .userInitiated).async {
      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: wineserver)
      proc.arguments = ["-k"]
      proc.environment = env
      proc.standardInput = FileHandle.nullDevice
      proc.standardOutput = FileHandle.nullDevice
      proc.standardError = FileHandle.nullDevice
      do {
        try proc.run()
        proc.waitUntilExit()
        DispatchQueue.main.async {
          MainActor.assumeIsolated { self.utilityMessage = "Stopped background Wine processes for this server." }
        }
      } catch {
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            self.stoppedServerIds.remove(serverId)
            self.settingError = "Could not stop Wine processes: \(error.localizedDescription)"
          }
        }
      }
    }
  }

  private static func cleanWineEnvironment(home: String, prefix: String) -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    for key in ["WINELOADER", "WINESERVER", "WINEDLLOVERRIDES", "WINEDLLPATH", "DYLD_FALLBACK_LIBRARY_PATH"] {
      env.removeValue(forKey: key)
    }
    env["HOME"] = home
    env["WINEPREFIX"] = prefix
    env["WINEDEBUG"] = "-all"
    env["WINEDLLOVERRIDES"] = "mscoree,mshtml,winemenubuilder.exe="
    env["WINE_COMPATDB"] = "v=5\nname=swg-on-mac;exe=*;dxgi=wined3d"
    return env
  }

  func cancel() {
    process?.terminate()
  }

  func clearOperationFeedback() {
    if !isBusy {
      phase = .idle
      step = ""
      stepIndex = nil
      progress = nil
    }
  }

  private func startOperation(
    _ kind: OperationKind,
    arguments: [String],
    serverId: String? = nil,
    onSuccess: (() -> Void)? = nil
  ) {
    guard !isBusy else { return }
    let runId = UUID()
    activeOperationId = runId
    phase = .working(kind)
    stepIndex = nil
    step = kind.title + "…"
    progress = nil
    log = []
    warnings = []
    lastCandidates = []
    lastCreatedId = nil
    lastError = nil
    doneMessage = nil
    if let serverId {
      launchErrors.removeValue(forKey: serverId)
      launchMessages.removeValue(forKey: serverId)
      stoppedServerIds.remove(serverId)
    }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/bash")
    proc.arguments = [script.path] + arguments
    proc.environment = ProcessInfo.processInfo.environment
    proc.standardInput = FileHandle.nullDevice

    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = pipe

    let pipeDrained = DispatchGroup()
    pipeDrained.enter()

    let reader = LineReader { [weak self] line in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.handle(line, kind: kind, runId: runId, serverId: serverId) }
      }
    }
    pipe.fileHandleForReading.readabilityHandler = { handle in
      let data = handle.availableData
      if data.isEmpty {
        handle.readabilityHandler = nil
        reader.finish()
        pipeDrained.leave()
      } else {
        reader.feed(data)
      }
    }
    proc.terminationHandler = { [weak self] p in
      let exitCode = p.terminationStatus
      pipeDrained.notify(queue: .main) {
        MainActor.assumeIsolated {
          self?.finishOperation(
            runId: runId,
            kind: kind,
            serverId: serverId,
            exitCode: exitCode,
            onSuccess: onSuccess
          )
        }
      }
    }

    do {
      try proc.run()
      process = proc
    } catch {
      pipe.fileHandleForReading.readabilityHandler = nil
      pipeDrained.leave()
      activeOperationId = nil
      phase = .failed(kind, "Could not start backend: \(error.localizedDescription)")
    }
  }

  private func handle(_ line: String, kind: OperationKind, runId: UUID, serverId: String?) {
    guard activeOperationId == runId else {
      // Detached running game session: keep appending output to the log and remember any failure message.
      if line.hasPrefix("@error "), let sid = serverId {
        let err = String(line.dropFirst(7))
        launchErrors[sid] = err
        log.append("✕ " + err)
      } else if !line.isEmpty {
        if let sid = serverId, !line.hasPrefix("@") {
          launchMessages[sid] = line
        }
        log.append(line)
      }
      return
    }
    if line.hasPrefix("@step ") {
      step = String(line.dropFirst(6))
      progress = nil
      log.append("▸ " + step)
    } else if line.hasPrefix("@phase ") {
      let maxSteps = max(1, currentSteps(for: kind).count)
      if let n = Int(line.dropFirst(7).trimmingCharacters(in: .whitespaces)), n >= 1, n <= maxSteps {
        stepIndex = n - 1
        progress = nil
        // Once swg.sh launch reaches phase 4 (Launching ...), Wine holds the process for the
        // session duration: detach it so Settings, Updates, Quit, and other servers stay usable.
        if kind == .launch, n == 4, let sid = serverId, let proc = process {
          runningLaunches[sid] = proc
          runningServerIds.insert(sid)
          process = nil
          activeOperationId = nil
          phase = .idle
          step = ""
          stepIndex = nil
          progress = nil
          onIdle?()
        }
      }
    } else if line.hasPrefix("@progress ") {
      let parts = line.split(separator: " ")
      if parts.count >= 4,
         let done = Int64(parts[parts.count - 2]),
         let total = Int64(parts[parts.count - 1])
      {
        let label = parts[1..<(parts.count - 2)].joined(separator: " ")
        progress = TransferProgress(label: label, done: done, total: total)
      }
    } else if line.hasPrefix("@warn ") {
      let text = String(line.dropFirst(6))
      warnings.append(text)
      log.append("⚠︎ " + text)
    } else if line.hasPrefix("@error ") {
      lastError = String(line.dropFirst(7))
      log.append("✕ " + lastError!)
    } else if line.hasPrefix("@done ") {
      doneMessage = String(line.dropFirst(6))
      log.append("✓ " + doneMessage!)
    } else if line.hasPrefix("id=") {
      lastCreatedId = String(line.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
      log.append(line)
    } else if line.hasPrefix("candidate=") {
      let candidate = String(line.dropFirst(10)).trimmingCharacters(in: .whitespacesAndNewlines)
      if !candidate.isEmpty { lastCandidates.append(candidate) }
      log.append(line)
    } else if !line.isEmpty {
      log.append(line)
    }
  }

  private func finishOperation(
    runId: UUID,
    kind: OperationKind,
    serverId: String?,
    exitCode: Int32,
    onSuccess: (() -> Void)?
  ) {
    if activeOperationId != runId {
      // Detached game launch session ended.
      if let sid = serverId {
        runningLaunches.removeValue(forKey: sid)
        runningServerIds.remove(sid)
        let userStopped = stoppedServerIds.remove(sid) != nil
        let err = launchErrors.removeValue(forKey: sid)
        let msg = launchMessages.removeValue(forKey: sid)
        if exitCode != 0, !userStopped, !isBusy {
          let name = servers.first(where: { $0.id == sid })?.displayName ?? sid
          phase = .failed(
            .launch,
            err ?? msg ?? "\(name) exited with status \(exitCode). See wine.log in Collect Logs."
          )
        }
        let scriptURL = script
        Task { await loadState(scriptURL: scriptURL) }
      }
      return
    }
    activeOperationId = nil
    process = nil
    progress = nil
    let succeeded = exitCode == 0
    if succeeded {
      phase = .succeeded(kind, doneMessage ?? "Done.")
    } else {
      phase = .failed(kind, lastError ?? "Failed (exit status \(exitCode)). Check the log for details.")
    }
    let scriptURL = script
    Task {
      await loadState(scriptURL: scriptURL)
      if succeeded { onSuccess?() }
      onIdle?()
    }
  }

  // MARK: Process capture & property helpers

  static func capture(script: URL, arguments: [String]) async -> String {
    await withCheckedContinuation { continuation in
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/bash")
      process.arguments = [script.path] + arguments
      process.environment = ProcessInfo.processInfo.environment
      process.standardInput = FileHandle.nullDevice
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      do {
        try process.run()
      } catch {
        continuation.resume(returning: "")
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        continuation.resume(returning: String(decoding: data, as: UTF8.self))
      }
    }
  }

  static func extractError(from output: String) -> String? {
    output.split(separator: "\n")
      .first { $0.hasPrefix("@error ") }
      .map { String($0.dropFirst(7)) }
  }

  static func readProperties(_ url: URL) -> [String: String] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
    var values: [String: String] = [:]
    for line in text.split(separator: "\n") {
      guard let eq = line.firstIndex(of: "=") else { continue }
      values[String(line[..<eq])] = String(line[line.index(after: eq)...])
    }
    return values
  }
}
