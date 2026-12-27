// Domain models (matching ADR 0004 JSON schemas for app.json and instance.json),
// folder/executable scanning helpers, and ServerStore which drives Resources/swg.sh.
//
// Single-writer contract (ADR 0004): Resources/swg.sh owns all writes to app.json,
// instance.json, prefix/.engine-stamp, and servers/<id>/runtime/. The SwiftUI app
// reads metadata for display and sends every create, update, settings, launch, reset,
// and remove operation through swg.sh.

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

  var isLaunchable: Bool { activeExecutable != nil }

  var activeExecutable: String? {
    if usingDirectClient { return directClient?.executable }
    return launcher.executable?.isEmpty == false ? launcher.executable : nil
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

func parseKeyValues(_ text: String) -> [String: String] {
  var values: [String: String] = [:]
  for line in text.split(separator: "\n") {
    guard let eq = line.firstIndex(of: "=") else { continue }
    values[String(line[..<eq])] = String(line[line.index(after: eq)...])
  }
  return values
}

// MARK: - System status (parsed from swg.sh status)

struct SystemStatus: Equatable, Sendable {
  var raw: [String: String] = [:]

  var version: String { raw["version"] ?? "?" }
  var macosVersion: String { raw["macos_version"] ?? "?" }
  var rosettaInstalled: Bool { raw["rosetta"] == "yes" }
  var mullionSupported: Bool { raw["mullion_supported"] == "yes" }
  var engineId: String { raw["engine_id"] ?? "cx-26.3.0-8-x86_64" }
  var engineArch: String { raw["engine_arch"] ?? "x86_64" }
  var engineTitle: String { raw["engine_title"] ?? "CrossOver 26.3" }
  var engineReady: Bool { raw["engine_ready"] == "yes" }
  var isArm64Engine: Bool { engineArch == "aarch64" }

  // The ARM64EC engine runs x86 code in FEX, so only the x86_64 engine needs Rosetta
  var engineReadyForHost: Bool { isArm64Engine || rosettaInstalled }

  // Mach9 ships as an app bundle, so its wine and wineserver sit deeper than CrossOver's
  var engineBinDir: String {
    if let dir = raw["engine_bin_dir"], !dir.isEmpty { return dir }
    let layout = isArm64Engine ? "wine.app/Contents/SharedSupport/wine/bin" : "bin"
    return (appSupport as NSString).appendingPathComponent("engines/\(engineId)/\(layout)")
  }

  var activeServerId: String { raw["active_server_id"] ?? "" }
  var checkForUpdates: Bool { raw["check_for_updates"] != "false" }
  var appSupport: String { raw["app_support"] ?? SystemStatus.defaultAppSupport() }

  // An existing SWGL on Mac install that can still be migrated
  var swglDetected: Bool { raw["swgl_detected"] == "yes" }
  var swglGamePath: String { raw["swgl_game_path"] ?? "" }
  var swglHasSettings: Bool { raw["swgl_has_settings"] == "yes" }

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

  static func parse(_ output: String) -> SystemStatus {
    SystemStatus(raw: parseKeyValues(output))
  }

  // The server's own FEX cache, as FEX_APP_DATA_LOCATION in its runtime/env
  static func fexCache(home: String, serverId: String) -> String {
    (home as NSString).appendingPathComponent("Library/Caches/SWG on Mac/shaders/\(serverId)/fex")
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
    var results: [String] = []

    func walk(_ current: URL, prefix: String, depth: Int) {
      guard let entries = try? FileManager.default.contentsOfDirectory(
        at: current,
        includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
        options: [.skipsHiddenFiles]
      ) else { return }
      for entry in entries {
        let vals = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        let name = entry.lastPathComponent
        if vals?.isRegularFile == true {
          if !isExcludedExecutable(name) { results.append(prefix + name) }
        } else if vals?.isDirectory == true, depth < maxDepth {
          walk(entry, prefix: prefix + name + "/", depth: depth + 1)
        }
      }
    }

    walk(directory.resolvingSymlinksInPath(), prefix: "", depth: 0)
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

    let driveC = (appSupport as NSString).appendingPathComponent("servers/\(server.id)/prefix/drive_c")

    // Dotfiles such as Finder's .DS_Store are skipped, as swg.sh does
    func scan(_ rel: String, ignoring ignored: Set<String> = []) -> [String] {
      let names = (try? FileManager.default.contentsOfDirectory(
        atPath: (driveC as NSString).appendingPathComponent(rel)
      )) ?? []
      return names.sorted()
        .filter { !$0.hasPrefix(".") && !ignored.contains($0) }
        .map { rel.isEmpty ? $0 : "\(rel)/\($0)" }
    }

    var items = scan("", ignoring: [
      "windows", "Windows", "Program Files", "Program Files (x86)", "ProgramData", "users", "openal", "d9mt",
    ])
    for dir in ["Program Files", "Program Files (x86)"] {
      items += scan(dir, ignoring: [
        "Common Files", "Internet Explorer", "Windows Media Player", "Windows NT", "Windows Photo Viewer",
      ])
    }
    items += scan("ProgramData", ignoring: ["Microsoft", "Package Cache"])
    for user in scan("users") {
      for scope in ["AppData/Local", "AppData/Roaming"] {
        items += scan("\(user)/\(scope)", ignoring: ["Temp", "Microsoft", "Packages", "D3DSCache"])
      }
    }
    return found + items.map { "C:/" + $0 }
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
    let kv = parseKeyValues(text)
    guard let eid = kv["engine_id"], !eid.isEmpty,
          let earch = kv["engine_arch"], !earch.isEmpty
    else {
      return "stamp-missing"
    }
    if eid != status.engineId || earch != status.engineArch {
      return "engine-mismatch"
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

// MARK: - Bundled script runner

struct ScriptOutput: Sendable {
  let status: Int32
  let output: String
  let errors: String

  // nil on success; otherwise the script's own @error text, its stderr, or the fallback
  func failure(_ fallback: String) -> String? {
    guard status != 0 else { return nil }
    if let line = output.split(separator: "\n").first(where: { $0.hasPrefix("@error ") }) {
      return String(line.dropFirst(7))
    }
    let details = errors.trimmingCharacters(in: .whitespacesAndNewlines)
    return details.isEmpty ? fallback : details
  }

  static func run(_ script: URL, _ arguments: [String] = []) async -> ScriptOutput {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path] + arguments
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do {
          try process.run()
        } catch {
          continuation.resume(returning: ScriptOutput(status: -1, output: "", errors: error.localizedDescription))
          return
        }
        // Both pipes are read at once: a full one would block the script
        nonisolated(unsafe) var errorData: Data?
        let errorsRead = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: errorsRead) {
          errorData = try? errors.fileHandleForReading.readToEnd()
        }
        let outputData = try? output.fileHandleForReading.readToEnd()
        errorsRead.wait()
        process.waitUntilExit()
        continuation.resume(
          returning: ScriptOutput(
            status: process.terminationStatus,
            output: String(decoding: outputData ?? Data(), as: UTF8.self),
            errors: String(decoding: errorData ?? Data(), as: UTF8.self)
          )
        )
      }
    }
  }
}

// MARK: - ServerStore

@MainActor @Observable
final class ServerStore {
  enum OperationKind: String, Equatable {
    case runInstaller
    case linkFolder
    case migrateSWGL
    case launch
    case resetPrefix
    case removeServer

    var title: String {
      switch self {
      case .runInstaller: "Installing server"
      case .linkFolder: "Linking folder"
      case .migrateSWGL: "Migrating from SWGL on Mac"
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

  static let migrateSteps = [
    PhaseStep(id: 1, title: "Game files & engine"),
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
  private var logOperationId: UUID?
  private var lastMetadataTask: Task<Void, Never>?
  private var pendingSelection: String?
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

  var offersSWGLMigration: Bool { status.swglDetected && !isBusy }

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
    case .migrateSWGL: Self.migrateSteps
    case .launch: Self.launchSteps
    case .resetPrefix: Self.resetSteps
    case .removeServer: []
    }
  }

  func prefixMismatch(for server: ServerInstance) -> Bool {
    let state = prefixStates[server.id]
    return state == "stamp-missing" || state == "engine-mismatch"
  }

  // MARK: Refresh

  func refresh() {
    Task { await loadState() }
  }

  // Metadata reads and writes run one after another, so a reload never applies state older than a finished write.
  private func serially<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
    let previous = lastMetadataTask
    let task = Task { @MainActor in
      await previous?.value
      return await work()
    }
    lastMetadataTask = Task { _ = await task.value }
    return await task.value
  }

  private func loadState() async {
    await serially { await self.reloadState() }
  }

  // Runs a metadata change and reloads; returns the error message if it failed.
  private func mutate(_ arguments: [String], fallback: String) async -> String? {
    await serially {
      let failure = await ScriptOutput.run(self.script, arguments).failure(fallback)
      await self.reloadState()
      return failure
    }
  }

  private func reloadState() async {
    nonDigitLayout = NumberRow.nonDigitLayout()
    let statusOut = await ScriptOutput.run(script, ["status"])
    let listOut = await ScriptOutput.run(script, ["server-list"])
    if let failure = statusOut.failure("Could not read the app status.")
      ?? listOut.failure("Could not list servers.")
    {
      // Keep the last good state: an unreadable app.json must not look like a first run
      unreadableServers = [UnreadableServer(id: "SWG on Mac", reason: failure)]
      loaded = true
      return
    }
    let parsedStatus = SystemStatus.parse(statusOut.output)
    let ids = listOut.output.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("@") }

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
    let selected = pendingSelection ?? parsedStatus.activeServerId
    if loadedServers.contains(where: { $0.id == selected }) {
      activeServerId = selected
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
    Task { await saveSelection(id) }
  }

  private func saveSelection(_ id: String) async {
    guard activeServerId != id else { return }
    activeServerId = id
    settingsServerId = id
    pendingSelection = id
    let failure = await mutate(["app-set", "activeServerId", id], fallback: "Could not save the selected server.")
    guard pendingSelection == id else { return }
    pendingSelection = nil
    if let failure {
      settingError = failure
      await loadState()
    }
  }

  private func saveSetting(_ arguments: [String], fallback: String, then: ((String?) -> Void)? = nil) {
    savingSetting = true
    settingError = nil
    Task {
      let failure = await mutate(arguments, fallback: fallback)
      if let failure { settingError = failure }
      savingSetting = false
      then?(failure)
    }
  }

  func setCheckForUpdates(_ enabled: Bool) {
    guard !Updates.isDevBuild else { return }
    updates?.automaticChecks = enabled
    saveSetting(
      ["app-set", "checkForUpdates", enabled ? "true" : "false"],
      fallback: "Could not save update preference."
    )
  }

  func dismissSWGLMigration() {
    saveSetting(
      ["app-set", "swglMigrationDismissed", "true"],
      fallback: "Could not dismiss the SWGL on Mac migration notice."
    )
  }

  func setServerSetting(serverId: String, key: String, value: String) {
    saveSetting(["server-set", serverId, key, value], fallback: "Could not save setting.")
  }

  func updateExecutables(
    serverId: String,
    launcher: String?,
    directClient: String?,
    directClientEnabled: Bool,
    then: ((String?) -> Void)? = nil
  ) {
    saveSetting(
      Self.updateArguments(
        serverId: serverId,
        launcher: launcher,
        directClient: directClient,
        directClientEnabled: directClientEnabled
      ),
      fallback: "Could not update executables.",
      then: then
    )
  }

  private static func updateArguments(
    serverId: String,
    launcher: String?,
    directClient: String?,
    directClientEnabled: Bool
  ) -> [String] {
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
    return args
  }

  func scanServerExecutables(serverId: String) async -> [String] {
    let result = await ScriptOutput.run(script, ["scan-executables", serverId])
    if let failure = result.failure("Could not scan for executables.") {
      settingError = failure
      return []
    }
    return result.output.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("@") }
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
      guard let self, let id = self.lastCreatedId else { return nil }
      await self.saveSelection(id)
      if let created = self.servers.first(where: { $0.id == id }), !created.isLaunchable {
        self.pendingExecutableSelectionServerId = id
      }
      return nil
    }
  }

  func runInstallerExisting(serverId: String, installerPath: String) {
    let args = ["run-installer", "--id", serverId, "--installer", installerPath]
    startOperation(.runInstaller, arguments: args) { [weak self] in
      guard let self else { return nil }
      if let updated = self.servers.first(where: { $0.id == serverId }), !updated.isLaunchable {
        self.pendingExecutableSelectionServerId = serverId
      }
      return nil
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
    startOperation(.linkFolder, arguments: args) { [weak self] in
      guard let self, let id = self.lastCreatedId else { return nil }
      await self.saveSelection(id)
      // Honor explicit "None" choices (swg.sh link-folder auto-detects omitted flags) and directClient.enabled.
      let created = self.servers.first(where: { $0.id == id })
      let wantLauncher = launcher?.isEmpty == false ? launcher : nil
      let wantDirect = directClient?.isEmpty == false ? directClient : nil
      let wantDirectEnabled = wantDirect != nil && directClientEnabled
      let needsUpdate = (created?.launcher.executable != wantLauncher)
        || (created?.directClient?.executable != wantDirect)
        || ((created?.directClient?.enabled ?? false) != wantDirectEnabled)
      guard needsUpdate else { return nil }
      return await self.mutate(
        Self.updateArguments(
          serverId: id,
          launcher: wantLauncher,
          directClient: wantDirect,
          directClientEnabled: wantDirectEnabled
        ),
        fallback: "Linked folder, but could not save executable selection."
      )
    }
  }

  func migrateFromSWGL() {
    startOperation(.migrateSWGL, arguments: ["migrate-swgl"]) { [weak self] in
      guard let self, let id = self.lastCreatedId else { return nil }
      await self.saveSelection(id)
      return nil
    }
  }

  func launch(serverId: String) {
    guard !isBusy, !isPlaying(serverId: serverId) else { return }
    startOperation(.launch, arguments: ["launch", serverId], serverId: serverId)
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
    do {
      try wineTool("wine", ["winecfg"], serverId: serverId).run()
      utilityMessage = "Opened winecfg for this server's prefix."
    } catch {
      settingError = "Could not open winecfg: \(error.localizedDescription)"
    }
  }

  func endLeftoverProcesses(serverId: String) {
    utilityMessage = nil
    settingError = nil
    guard let wineserver = try? wineTool("wineserver", ["-k"], serverId: serverId) else {
      utilityMessage = "No running Wine processes found for this prefix."
      return
    }
    if runningServerIds.contains(serverId) {
      stoppedServerIds.insert(serverId)
    }
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result {
        try wineserver.run()
        wineserver.waitUntilExit()
      }
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          let problem: String
          switch result {
          case .failure(let error):
            problem = error.localizedDescription
          case .success:
            let status = wineserver.terminationStatus
            let exited = wineserver.terminationReason == .exit
            if exited, status == 0 {
              self.utilityMessage = "Stopped background Wine processes for this server."
              return
            }
            // wineserver -k exits with 1 when the prefix has no wineserver
            if exited, status == 1, !self.runningServerIds.contains(serverId) {
              self.utilityMessage = "No running Wine processes found for this prefix."
              return
            }
            problem = "wineserver ended with status \(status)."
          }
          self.stoppedServerIds.remove(serverId)
          self.settingError = "Could not stop Wine processes: \(problem)"
        }
      }
    }
  }

  private enum WineToolError: LocalizedError {
    case noEngine, noPrefix

    var errorDescription: String? {
      switch self {
      case .noEngine: "Wine engine is not installed yet. Launch or install a server first."
      case .noPrefix: "Wine prefix has not been created for this server yet."
      }
    }
  }

  private func wineTool(_ name: String, _ arguments: [String], serverId: String) throws -> Process {
    let appSupport = status.appSupport as NSString
    let tool = (status.engineBinDir as NSString).appendingPathComponent(name)
    let prefix = appSupport.appendingPathComponent("servers/\(serverId)/prefix")
    guard FileManager.default.isExecutableFile(atPath: tool) else { throw WineToolError.noEngine }
    guard FileManager.default.fileExists(atPath: prefix) else { throw WineToolError.noPrefix }
    let home = SystemStatus.effectiveHome()
    var fexCache: String?
    if status.isArm64Engine {
      let dir = SystemStatus.fexCache(home: home, serverId: serverId)
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      fexCache = dir
    }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: tool)
    proc.arguments = arguments
    proc.environment = Self.cleanWineEnvironment(home: home, prefix: prefix, fexCache: fexCache)
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    return proc
  }

  // Mirrors wine_in_prefix in swg.sh. Only the ARM64 engine has a FEX cache.
  nonisolated static func cleanWineEnvironment(home: String, prefix: String, fexCache: String?) -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    for key in [
      "WINELOADER", "WINESERVER", "WINEDLLPATH", "DYLD_FALLBACK_LIBRARY_PATH",
      "SWG_APP_ICON", "SWG_APP_NAME", "SWG_APP_BUNDLE", "SWG_APP_BUNDLE_ID",
      "WINE_MAC_APP_ICON", "WINE_MAC_APP_NAME", "WINE_MAC_APP_BUNDLE", "WINE_MAC_APP_BUNDLE_ID",
      "WINE_MACDRV_MOUSE_SCALE", "WINE_MAC_STEAM_OVERLAY", "FEX_APP_DATA_LOCATION",
    ] {
      env.removeValue(forKey: key)
    }
    env["HOME"] = home
    env["WINEPREFIX"] = prefix
    env["WINEDEBUG"] = "-all"
    env["WINEDLLOVERRIDES"] = "mscoree,mshtml,winemenubuilder.exe="
    if let fexCache {
      env["FEX_HARDWARE_TSO"] = "1"
      env["FEX_APP_DATA_LOCATION"] = fexCache
      env["WINE_COMPATDB"] = "exe=*;dxgi=wined3d"
    } else {
      // CrossOver's compatdb needs the version and name header
      env["WINE_COMPATDB"] = "v=5\nname=swg-on-mac;exe=*;dxgi=wined3d"
    }
    return env
  }

  func cancel() {
    guard let process, process.isRunning else { return }
    Self.signalTree(process, SIGTERM)
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { Self.signalTree(process, SIGKILL) }
  }

  // Foundation starts a Process as the leader of its own process group, so downloads and
  // installers started by swg.sh are in it too.
  private nonisolated static func signalTree(_ process: Process, _ signal: Int32) {
    let pid = process.processIdentifier
    if process.isRunning {
      if getpgid(pid) != pid || kill(-pid, signal) != 0 { kill(pid, signal) }
    } else if getpgid(pid) == -1 {
      // The leader is gone and its pid is unused: any group with this id is what it left behind
      kill(-pid, signal)
    }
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
    onSuccess: (@MainActor () async -> String?)? = nil
  ) {
    guard !isBusy else { return }
    let runId = UUID()
    activeOperationId = runId
    logOperationId = runId
    phase = .working(kind)
    stepIndex = nil
    step = kind.title + "…"
    progress = nil
    log = []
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

    let drained = DispatchSemaphore(value: 0)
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
        drained.signal()
      } else {
        reader.feed(data)
      }
    }
    proc.terminationHandler = { [weak self] p in
      let exitCode = p.terminationStatus
      DispatchQueue.global(qos: .userInitiated).async {
        // A process that outlives swg.sh can hold the pipe open, so don't wait for its end for good
        if drained.wait(timeout: .now() + 2) == .timedOut {
          pipe.fileHandleForReading.readabilityHandler = nil
          reader.finish()
        }
        DispatchQueue.main.async {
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
    }

    do {
      try proc.run()
      process = proc
    } catch {
      pipe.fileHandleForReading.readabilityHandler = nil
      activeOperationId = nil
      phase = .failed(kind, "Could not start backend: \(error.localizedDescription)")
    }
  }

  private static func logText(_ line: String) -> String? {
    if line.isEmpty || line.hasPrefix("@phase ") || line.hasPrefix("@progress ") { return nil }
    for (tag, mark) in [("@step ", "▸ "), ("@warn ", "⚠︎ "), ("@error ", "✕ "), ("@done ", "✓ ")]
    where line.hasPrefix(tag) {
      return mark + String(line.dropFirst(tag.count))
    }
    return line
  }

  private func handle(_ line: String, kind: OperationKind, runId: UUID, serverId: String?) {
    // A detached game session writes to the log only until another operation starts its own
    if logOperationId == runId, let text = Self.logText(line) { log.append(text) }
    guard activeOperationId == runId else {
      guard let sid = serverId, runningServerIds.contains(sid) else { return }
      if line.hasPrefix("@error ") {
        launchErrors[sid] = String(line.dropFirst(7))
      } else if !line.isEmpty, !line.hasPrefix("@") {
        launchMessages[sid] = line
      }
      return
    }
    if line.hasPrefix("@step ") {
      step = String(line.dropFirst(6))
      progress = nil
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
          refresh()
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
    } else if line.hasPrefix("@error ") {
      lastError = String(line.dropFirst(7))
    } else if line.hasPrefix("@done ") {
      doneMessage = String(line.dropFirst(6))
    } else if line.hasPrefix("id=") {
      lastCreatedId = String(line.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }

  private func finishOperation(
    runId: UUID,
    kind: OperationKind,
    serverId: String?,
    exitCode: Int32,
    onSuccess: (@MainActor () async -> String?)?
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
        refresh()
      }
      return
    }
    activeOperationId = nil
    process = nil
    progress = nil
    let backendFailure = exitCode == 0
      ? nil : lastError ?? "Failed (exit status \(exitCode)). Check the log for details."
    // The phase stays .working until the follow-up is saved, so nothing else can start in between
    Task {
      await loadState()
      var failure = backendFailure
      if failure == nil, let onSuccess { failure = await onSuccess() }
      if let failure {
        phase = .failed(kind, failure)
      } else {
        phase = .succeeded(kind, doneMessage ?? "Done.")
      }
      onIdle?()
    }
  }

  static func readProperties(_ url: URL) -> [String: String] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
    return parseKeyValues(text)
  }
}
