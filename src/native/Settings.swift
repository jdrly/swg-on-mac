// Native macOS Settings window (SWG on Mac > Settings…, ⌘,), matching
// docs/design/swgonmac.pen and ADR 0004:
//   - Sidebar panes: Graphics, Game, Keyboard, Mouse, Updates, Troubleshooting.
//   - Per-server scope picker in the top bar for Graphics, Game, Keyboard, Mouse, and
//     Troubleshooting (stored in servers/<id>/instance.json via Resources/swg.sh).
//   - App-wide Updates pane (stored in app.json and synced with Sparkle).
//   - Graphics pane adapts cleanly between DirectX 9 (d9mt) and DirectX 12 (Mullion),
//     preserving both drivers' settings in instance.json and gating Mullion to macOS 26.4+.

import AppKit
import Carbon
import SwiftUI

// Detects non-digit number-row keyboard layouts (such as Czech) so the Keyboard pane
// can suggest enabling "Game keys by keyboard position".
enum NumberRow {
  private static let keyCodes: [UInt16] = [0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19, 0x1D]

  static func nonDigitLayout() -> (name: String, keys: String)? {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
          let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    let typed: [String] = data.withUnsafeBytes { bytes in
      guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return [] }
      return keyCodes.map { code in
        var deadKeys: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(
          layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
          OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, chars.count, &length, &chars
        )
        return status == noErr ? String(utf16CodeUnits: chars, count: length) : ""
      }
    }
    guard typed.count == keyCodes.count, typed.joined() != "1234567890" else { return nil }
    let name = TISGetInputSourceProperty(source, kTISPropertyLocalizedName)
      .map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? "Your keyboard layout"
    return (name, typed.joined(separator: " "))
  }
}

enum SettingsPane: String, CaseIterable, Identifiable {
  case graphics, game, keyboard, mouse, updates, troubleshooting

  var id: Self { self }

  var title: String {
    switch self {
    case .graphics: "Graphics"
    case .game: "Game"
    case .keyboard: "Keyboard"
    case .mouse: "Mouse"
    case .updates: "Updates"
    case .troubleshooting: "Troubleshooting"
    }
  }

  var symbol: String {
    switch self {
    case .graphics: "display"
    case .game: "gamecontroller"
    case .keyboard: "keyboard"
    case .mouse: "computermouse"
    case .updates: "arrow.down.circle"
    case .troubleshooting: "stethoscope"
    }
  }

  var isPerServer: Bool { self != .updates }
}

struct SettingsView: View {
  static let selectedPaneKey = "swgSettingsPane"

  @Bindable var store: ServerStore
  let updates: Updates
  let logs: LogCollector

  @AppStorage(Self.selectedPaneKey) private var selectedPane: SettingsPane = .graphics
  @FocusState private var sidebarFocused: Bool
  @State private var pendingReset: ResetConfirmation?

  struct ResetConfirmation: Identifiable {
    let id = UUID()
    let server: ServerInstance
    let driveCItems: [String]
  }

  var body: some View {
    NavigationSplitView {
      List(
        SettingsPane.allCases,
        selection: Binding(get: { selectedPane }, set: { if let p = $0 { selectedPane = p } })
      ) { pane in
        Label(pane.title, systemImage: pane.symbol)
      }
      .accessibilityLabel("Settings sections")
      .focused($sidebarFocused)
      .safeAreaInset(edge: .bottom, spacing: 0) { SidebarBrand() }
      .toolbar(removing: .sidebarToggle)
      .navigationSplitViewColumnWidth(min: 184, ideal: 204, max: 250)
    } detail: {
      Form {
        if selectedPane.isPerServer {
          if let server = store.settingsServer {
            perServerSections(for: selectedPane, server: server)
              .disabled(store.savingSetting || store.isBusy)
            paneNotes(for: selectedPane, server: server)
          } else {
            Section {
              Label(
                "Add an SWG server in the main window to configure per-server settings.",
                systemImage: "server.rack"
              )
              .foregroundStyle(.secondary)
            }
          }
        } else {
          updatesSections
            .disabled(store.savingSetting)
          paneNotes(for: .updates, server: nil)
        }
      }
      .formStyle(.grouped)
      .navigationTitle(selectedPane.title)
      .toolbar {
        if selectedPane.isPerServer && !store.servers.isEmpty {
          ToolbarItem(placement: .automatic) {
            HStack(spacing: 6) {
              Text("Server")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
              Picker("Server", selection: serverScopeBinding) {
                ForEach(store.servers) { srv in
                  Text(srv.displayName).tag(srv.id)
                }
              }
              .labelsHidden()
              .frame(minWidth: 150)
            }
          }
        }
      }
    }
    .frame(minWidth: 680, minHeight: 460)
    .onAppear {
      store.refresh()
      sidebarFocused = true
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      store.refresh()
    }
    .alert(
      "Reset Wine Prefix for \(pendingReset?.server.displayName ?? "Server")?",
      isPresented: Binding(get: { pendingReset != nil }, set: { if !$0 { pendingReset = nil } }),
      presenting: pendingReset
    ) { req in
      if !req.driveCItems.isEmpty && req.server.source == .installer {
        Button("Preserve Files & Reset", role: .destructive) {
          pendingReset = nil
          store.resetPrefix(serverId: req.server.id, preserveDriveC: true)
        }
      }
      Button("Reset Prefix", role: .destructive) {
        pendingReset = nil
        store.resetPrefix(serverId: req.server.id, preserveDriveC: false)
      }
      Button("Cancel", role: .cancel) { pendingReset = nil }
    } message: { req in
      if req.driveCItems.isEmpty {
        Text(
          "Rebuilds this server's isolated Wine prefix and D3DX setup while keeping all game files and settings."
        )
      } else {
        let preview = req.driveCItems.prefix(4).joined(separator: "\n")
        Text(
          "Files or launchers were found inside prefix/drive_c/ and will be removed:\n\(preview)\n\n"
            + (req.server.source == .installer
              ? "Choose Preserve Files & Reset to move them into your managed game folder first."
              : "Move any files you want to keep out of drive_c/ before resetting.")
        )
      }
    }
  }

  private var serverScopeBinding: Binding<String> {
    Binding(
      get: { store.settingsServer?.id ?? store.servers.first?.id ?? "" },
      set: { newId in
        store.settingsServerId = newId
        store.utilityMessage = nil
        store.settingError = nil
      }
    )
  }

  // MARK: Per-server panes

  @ViewBuilder private func perServerSections(for pane: SettingsPane, server: ServerInstance) -> some View {
    switch pane {
    case .graphics:
      graphicsSections(for: server)
    case .game:
      gameSections(for: server)
    case .keyboard:
      keyboardSections(for: server)
    case .mouse:
      mouseSections(for: server)
    case .troubleshooting:
      troubleshootingSections(for: server)
    case .updates:
      EmptyView()
    }
  }

  @ViewBuilder private func graphicsSections(for server: ServerInstance) -> some View {
    Section {
      if store.status.mullionSupported {
        Picker(selection: driverBinding(for: server)) {
          ForEach(GraphicsDriver.allCases) { drv in
            Text(drv.displayName).tag(drv)
          }
        } label: {
          Text("Graphics Driver")
          Text(server.driver.settingsDescription)
        }
      } else if server.driver == .mullion {
        // Server was configured for Mullion on a newer macOS; allow switching back to d9mt.
        LabeledContent {
          Button("Switch to DirectX 9 (d9mt)") {
            store.setServerSetting(serverId: server.id, key: "driver", value: GraphicsDriver.d9mt.rawValue)
          }
        } label: {
          Text("Graphics Driver")
          Text("DirectX 12 (Mullion) requires macOS 26.4 or later (this Mac runs \(store.status.macosVersion)).")
        }
      } else {
        LabeledContent {
          Text("DirectX 9 (d9mt)")
            .foregroundStyle(.secondary)
        } label: {
          Text("Graphics Driver")
          Text("DirectX 12 (Mullion) requires macOS 26.4 or later (this Mac runs \(store.status.macosVersion)).")
        }
      }

      Toggle(isOn: boolBinding(server: server, key: "graphics.retinaMode", value: server.settings.graphics.retinaMode)) {
        Text("Retina Mode")
        Text("Renders the game at your display's full resolution. Sharper, at some cost in frame rate.")
      }

      Toggle(isOn: boolBinding(server: server, key: "graphics.vsync", value: server.settings.graphics.vsync)) {
        Text("Vsync")
        Text("Waits for the display between frames to prevent tearing in borderless windowed mode.")
      }
    }

    Section {
      if server.driver == .d9mt {
        Picker(selection: vramBinding(for: server)) {
          ForEach(VideoMemoryProfile.allCases) { profile in
            Text(profile.title).tag(profile)
          }
        } label: {
          Text("Video Memory Profile")
          Text("Automatic picks by Mac memory (8 GB Low, 16 GB Medium, 24 GB High, more Ultra).")
        }

        Picker(selection: fpsBinding(for: server)) {
          ForEach(ServerStore.fpsLimits, id: \.0) { limit, label in
            Text(label).tag(limit)
          }
        } label: {
          Text("Frame Rate Limit")
          Text("Caps the frame rate to lower heat and fan noise. Off uses the display refresh rate.")
        }
      } else {
        Picker(selection: fpsBinding(for: server)) {
          ForEach(ServerStore.fpsLimits, id: \.0) { limit, label in
            Text(label).tag(limit)
          }
        } label: {
          Text("Frame Rate Limit")
          Text("Caps the frame rate to lower heat and fan noise. Off uses the display refresh rate.")
        }

        Toggle(
          isOn: boolBinding(
            server: server,
            key: "graphics.mullion.forceSdrOutput",
            value: server.settings.graphics.mullion.forceSdrOutput
          )
        ) {
          Text("Force SDR Output")
          Text("Keeps output in SDR so macOS EDR headroom does not push the game into HDR10.")
        }
      }
    }
  }

  @ViewBuilder private func gameSections(for server: ServerInstance) -> some View {
    Section {
      Toggle(isOn: boolBinding(server: server, key: "game.gameMode", value: server.settings.game.gameMode)) {
        Text("Game Mode")
        Text("Gives the game CPU and GPU priority and lowers Bluetooth latency in full screen.")
      }

      Toggle(
        isOn: boolBinding(
          server: server,
          key: "game.nativeFullscreen",
          value: server.settings.game.nativeFullscreen
        )
      ) {
        Text("Native fullscreen (own Space)")
        Text("Gives fullscreen its own macOS Space. Leave off when recording or streaming.")
      }

      Toggle(isOn: boolBinding(server: server, key: "game.metalHud", value: server.settings.game.metalHud)) {
        Text("Show Metal HUD")
        Text("Shows Apple's frame rate overlay. Press Shift+F9 to toggle it, or Shift+F12 for HUD settings.")
      }

      Picker(selection: hudPosBinding(for: server)) {
        ForEach(MetalHudPosition.allCases) { pos in
          Text(pos.title).tag(pos)
        }
      } label: {
        Text("Metal HUD Position")
      }
      .disabled(!server.settings.game.metalHud)
    }
  }

  @ViewBuilder private func keyboardSections(for server: ServerInstance) -> some View {
    Section {
      Toggle(
        isOn: boolBinding(
          server: server,
          key: "keyboard.physicalKeyboard",
          value: server.settings.keyboard.physicalKeyboard
        )
      ) {
        Text("Game keys by keyboard position")
        Text("Maps game keys to US positions so the number row is 1–0. Chat still uses your layout.")
      }
    } footer: {
      if let layout = store.nonDigitLayout, !server.settings.keyboard.physicalKeyboard {
        Label(
          "\(layout.name) types \(layout.keys) on the number row. Turn this on to use 1–0 in game.",
          systemImage: "keyboard"
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  @ViewBuilder private func mouseSections(for server: ServerInstance) -> some View {
    Section {
      Toggle(isOn: boolBinding(server: server, key: "mouse.rawMouseLook", value: server.settings.mouse.rawMouseLook)) {
        Text("Raw mouse-look")
        Text("While turning the camera, delivers mouse moves straight from the device and freezes the macOS pointer.")
      }

      Picker(selection: mouseSpeedBinding(for: server)) {
        ForEach(ServerStore.mouseSpeeds, id: \.self) { speed in
          Text(Self.formatSpeedLabel(speed)).tag(speed)
        }
      } label: {
        Text("Mouse-Look Speed")
        Text("Scales raw mouse-look relative to your System Settings pointer speed. In-game sensitivity applies on top.")
      }
      .disabled(!server.settings.mouse.rawMouseLook)
    }
  }

  @ViewBuilder private func troubleshootingSections(for server: ServerInstance) -> some View {
    Section {
      Toggle(
        isOn: boolBinding(
          server: server,
          key: "troubleshooting.debugLogging",
          value: server.settings.troubleshooting.debugLogging
        )
      ) {
        Text("Debug Logging")
        #if SWG_DEV
        Text("On by default in development builds. Records detailed Wine, d9mt and Mullion timings at some performance cost.")
        #else
        Text("Records detailed Wine, d9mt and Mullion timings for bug reports at some performance cost.")
        #endif
      }

      LabeledContent {
        Button(logs.busy ? "Collecting…" : "Collect Logs…") {
          logs.collect()
        }
        .disabled(logs.busy)
      } label: {
        Text("Collect Logs")
        Text("Saves a sanitized zip of app, Wine and driver logs to your Desktop with credentials removed.")
      }
    }

    Section {
      LabeledContent {
        Button("Open winecfg") {
          store.openWinecfg(serverId: server.id)
        }
      } label: {
        Text("Wine Configuration")
        Text("Opens winecfg inside this server's isolated Wine prefix.")
      }

      LabeledContent {
        Button("End Processes") {
          store.endLeftoverProcesses(serverId: server.id)
        }
      } label: {
        Text("Leftover Wine Processes")
        Text("Stops background Wine processes belonging to this server's prefix.")
      }

      LabeledContent {
        Button("Reset Prefix…") {
          let items = FolderScanner.inspectDriveC(server: server, appSupport: store.status.appSupport)
          pendingReset = ResetConfirmation(server: server, driveCItems: items)
        }
        .disabled(store.isPlaying(serverId: server.id))
        .help(
          store.isPlaying(serverId: server.id)
            ? "Stop this server's running Wine processes before resetting its prefix."
            : ""
        )
      } label: {
        Text("Reset Wine Prefix")
        Text("Rebuilds this server's Wine prefix and D3DX setup while keeping all game files.")
      }
    }
  }

  // MARK: App-wide Updates pane

  @ViewBuilder private var updatesSections: some View {
    Section {
      #if SWG_DEV
      Toggle(isOn: .constant(false)) {
        Text("Check for updates automatically")
        Text("Disabled in development builds. Use Check for Updates… to check manually.")
      }
      .disabled(true)
      #else
      Toggle(
        isOn: Binding(
          get: { store.status.checkForUpdates },
          set: { store.setCheckForUpdates($0) }
        )
      ) {
        Text("Check for updates automatically")
        Text("Checks daily for new SWG on Mac versions and notifies you. Updates install only when you approve them.")
      }
      #endif

      LabeledContent {
        Button("Check for Updates…") {
          updates.checkForUpdates()
        }
        .disabled(!updates.available)
      } label: {
        Text("Software Update")
        Text("Version \(store.appVersion)")
      }
    }
  }

  // MARK: Footnotes

  @ViewBuilder private func paneNotes(for pane: SettingsPane, server: ServerInstance?) -> some View {
    let showFootnote = pane.isPerServer && pane != .troubleshooting && server != nil
    if store.settingError != nil || store.utilityMessage != nil || showFootnote {
      Section {
      } footer: {
        VStack(alignment: .leading, spacing: 8) {
          if let error = store.settingError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
          }
          if let note = store.utilityMessage {
            Label(note, systemImage: "checkmark.circle")
              .foregroundStyle(.secondary)
          }
          if showFootnote, let server {
            Label(
              "Changes take effect the next time \(server.displayName) starts.",
              systemImage: "info.circle"
            )
          }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  // MARK: Bindings routed to swg.sh server-set

  private func boolBinding(server: ServerInstance, key: String, value: Bool) -> Binding<Bool> {
    Binding(
      get: { value },
      set: { store.setServerSetting(serverId: server.id, key: key, value: $0 ? "true" : "false") }
    )
  }

  private func driverBinding(for server: ServerInstance) -> Binding<GraphicsDriver> {
    Binding(
      get: { server.driver },
      set: { store.setServerSetting(serverId: server.id, key: "driver", value: $0.rawValue) }
    )
  }

  private func vramBinding(for server: ServerInstance) -> Binding<VideoMemoryProfile> {
    Binding(
      get: { server.settings.graphics.d9mt.videoMemoryProfile },
      set: { store.setServerSetting(serverId: server.id, key: "graphics.d9mt.videoMemoryProfile", value: $0.rawValue) }
    )
  }

  private func fpsBinding(for server: ServerInstance) -> Binding<Int> {
    Binding(
      get: { server.settings.graphics.frameRateLimit },
      set: { store.setServerSetting(serverId: server.id, key: "graphics.frameRateLimit", value: String($0)) }
    )
  }

  private func hudPosBinding(for server: ServerInstance) -> Binding<MetalHudPosition> {
    Binding(
      get: { server.settings.game.metalHudPosition },
      set: { store.setServerSetting(serverId: server.id, key: "game.metalHudPosition", value: $0.rawValue) }
    )
  }

  private func mouseSpeedBinding(for server: ServerInstance) -> Binding<Double> {
    Binding(
      get: {
        let cur = server.settings.mouse.mouseLookSpeed
        return ServerStore.mouseSpeeds.min(by: { abs($0 - cur) < abs($1 - cur) }) ?? 1.0
      },
      set: { store.setServerSetting(serverId: server.id, key: "mouse.mouseLookSpeed", value: Self.formatSpeedValue($0)) }
    )
  }

  private static func formatSpeedValue(_ speed: Double) -> String {
    if speed.rounded() == speed { return String(format: "%.1f", speed) }
    return String(format: "%g", speed)
  }

  private static func formatSpeedLabel(_ speed: Double) -> String {
    if abs(speed - 1.0) < 0.001 { return "1× (same as pointer)" }
    return "\(String(format: "%g", speed))×"
  }
}

// Bottom of the Settings sidebar: small SWG ON MAC wordmark + version.
private struct SidebarBrand: View {
  private var version: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Divider()
      HStack(alignment: .lastTextBaseline, spacing: 7) {
        Text("SWG")
          .font(.display(16, .heavy, relativeTo: .headline))
          .tracking(-0.6)
          .foregroundStyle(Brand.fg)
        Text("ON MAC")
          .font(.display(8.5, .regular, relativeTo: .caption2))
          .tracking(2.4)
          .foregroundStyle(Brand.accent)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("SWG on Mac")
      Text(
        ([version] + [AppActions.componentVersions().components(separatedBy: " · ").first ?? ""])
          .filter { !$0.isEmpty }
          .joined(separator: " · ")
      )
      .font(.mono(9, .medium))
      .tracking(0.6)
      .foregroundStyle(Brand.fg3)
      .textSelection(.enabled)
      .lineLimit(1)
    }
    .padding(.horizontal, 18)
    .padding(.bottom, 14)
  }
}
