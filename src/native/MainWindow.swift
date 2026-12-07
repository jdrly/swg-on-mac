// Main window matching docs/design/swgonmac.pen:
//   - Ready state (Dark & Light): Server switcher, This Mac 2x2 grid, Selected Server panel
//     with PLAY action, @phase/@step progress, secondary actions, Server Specs card, and footer.
//   - First Run empty state (Dark & Light): This Mac 2x2 grid, Included highlights, drag-and-drop
//     .exe zone, Choose Installer…, and Link Existing Folder….

import AppKit
import SwiftUI
import UniformTypeIdentifiers

let communityDisclaimer = "SWG on Mac is an unofficial community project and is not affiliated with "
  + "any SWG server, Daybreak, Lucasfilm or Disney."

struct MainView: View {
  @Bindable var store: ServerStore
  @Environment(\.openWindow) private var openWindow

  @State private var addSheetRequest: AddSheetRequest?
  @State private var showLogSheet = false
  @State private var executableSheetServer: ServerInstance?
  @State private var pendingRemoveServer: ServerInstance?
  @State private var pendingReset: ResetRequest?
  @State private var dropTargeted = false

  struct AddSheetRequest: Identifiable {
    let id = UUID()
    let mode: AddServerMode
    let installerURL: URL?
    let folderURL: URL?
  }

  struct ResetRequest: Identifiable {
    let id = UUID()
    let server: ServerInstance
    let driveCItems: [String]
  }

  static let wideWidth: CGFloat = 840

  var body: some View {
    GeometryReader { geometry in
      let wide = geometry.size.width >= MainView.wideWidth
      VStack(spacing: 0) {
        if wide {
          HeroHeader(store: store, wide: true)
          mainBodyWide
            .padding(.horizontal, 28)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
          ScrollView {
            VStack(spacing: 0) {
              HeroHeader(store: store, wide: false)
              mainBodyNarrow
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
          }
          .scrollBounceBehavior(.basedOnSize)
        }
        WindowFooter(store: store)
      }
      .ignoresSafeArea(edges: .top)
    }
    .background { OrbitalBackground() }
    .frame(minWidth: 560, minHeight: 580)
    .animation(.smooth, value: store.servers.isEmpty && store.unreadableServers.isEmpty)
    .animation(.smooth, value: store.phase)
    .animation(.smooth, value: store.runningServerIds)
    .sheet(item: $addSheetRequest) { req in
      AddServerSheet(
        store: store,
        initialMode: req.mode,
        initialInstallerURL: req.installerURL,
        initialFolderURL: req.folderURL
      )
    }
    .sheet(isPresented: $showLogSheet) {
      LogSheet(store: store)
    }
    .sheet(item: $executableSheetServer) { server in
      ExecutablePickerSheet(store: store, server: server)
    }
    .onChange(of: store.pendingExecutableSelectionServerId) { _, newId in
      guard let newId, let srv = store.servers.first(where: { $0.id == newId }) else { return }
      store.pendingExecutableSelectionServerId = nil
      executableSheetServer = srv
    }
    .onChange(of: store.closeSheets) { _, _ in
      addSheetRequest = nil
      showLogSheet = false
      executableSheetServer = nil
      pendingRemoveServer = nil
      pendingReset = nil
    }
    .onChange(
      of: addSheetRequest != nil || showLogSheet || executableSheetServer != nil
        || pendingRemoveServer != nil || pendingReset != nil
    ) { _, open in
      store.sheetOpen = open
    }
    .alert(
      "Remove \(pendingRemoveServer?.displayName ?? "Server")?",
      isPresented: Binding(get: { pendingRemoveServer != nil }, set: { if !$0 { pendingRemoveServer = nil } }),
      presenting: pendingRemoveServer
    ) { server in
      if server.source == .installer {
        Button("Delete Server & Game Files", role: .destructive) {
          pendingRemoveServer = nil
          store.removeServer(serverId: server.id, deleteGame: true)
        }
        Button("Keep Game Folder") {
          pendingRemoveServer = nil
          store.removeServer(serverId: server.id, deleteGame: false)
        }
      } else {
        Button("Remove Server", role: .destructive) {
          pendingRemoveServer = nil
          store.removeServer(serverId: server.id, deleteGame: nil)
        }
      }
      Button("Cancel", role: .cancel) { pendingRemoveServer = nil }
    } message: { server in
      if server.source == .installer {
        Text(
          "Removes this server's isolated Wine prefix, shader caches, and logs. "
            + "You can delete its managed game folder or preserve it in Application Support."
        )
      } else {
        Text(
          "Removes this server's isolated Wine prefix, shader caches, and logs from SWG on Mac. "
            + "Your linked game folder at \(FolderScanner.abbreviateHome(server.gamePath ?? "")) will not be touched."
        )
      }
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
          "Rebuilds this server's isolated Wine prefix and clears its shader cache. "
            + "Your game folder and server settings are kept."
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

  // MARK: Wide vs narrow body

  private var isFirstRun: Bool {
    store.servers.isEmpty && store.unreadableServers.isEmpty && store.loaded
  }

  @ViewBuilder private var mainBodyWide: some View {
    if isFirstRun {
      HStack(alignment: .top, spacing: 22) {
        VStack(alignment: .leading, spacing: 16) {
          ThisMacPanel(status: store.status)
          IncludedCapabilities()
        }
        .frame(width: 390, alignment: .topLeading)

        FirstRunCard(
          store: store,
          dropTargeted: $dropTargeted,
          onChooseInstaller: chooseInstallerForNewServer,
          onDropInstaller: openInstallerSheet(with:),
          onLinkFolder: chooseFolderForLink,
          onShowLog: { showLogSheet = true }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
    } else {
      HStack(alignment: .top, spacing: 22) {
        VStack(alignment: .leading, spacing: 16) {
          ServersPanel(store: store, onAddServer: {
            addSheetRequest = AddSheetRequest(mode: .installer, installerURL: nil, folderURL: nil)
          })
          Spacer(minLength: 0)
          ThisMacPanel(status: store.status)
        }
        .frame(width: 390, alignment: .topLeading)

        if let selected = store.activeServer {
          SelectedServerPanel(
            store: store,
            server: selected,
            onOpenSettings: {
              store.settingsServerId = selected.id
              openWindow(id: "settings")
            },
            onOpenFolder: { openGameFolder(for: selected) },
            onRunInstaller: { chooseInstallerForExistingServer(selected) },
            onRemove: { pendingRemoveServer = selected },
            onChangeExecutable: { executableSheetServer = selected },
            onResetPrefix: { requestResetPrefix(for: selected) },
            onShowLog: { showLogSheet = true }
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if !store.unreadableServers.isEmpty {
          UnreadableServersPanel(
            servers: store.unreadableServers,
            serversPath: (store.status.appSupport as NSString).appendingPathComponent("servers"),
            onAddServer: {
              addSheetRequest = AddSheetRequest(mode: .installer, installerURL: nil, folderURL: nil)
            }
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
          LoadingPanel()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    }
  }

  @ViewBuilder private var mainBodyNarrow: some View {
    if isFirstRun {
      VStack(alignment: .leading, spacing: 18) {
        FirstRunCard(
          store: store,
          dropTargeted: $dropTargeted,
          onChooseInstaller: chooseInstallerForNewServer,
          onDropInstaller: openInstallerSheet(with:),
          onLinkFolder: chooseFolderForLink,
          onShowLog: { showLogSheet = true }
        )
        ThisMacPanel(status: store.status)
        IncludedCapabilities()
      }
    } else {
      VStack(alignment: .leading, spacing: 18) {
        ServersPanel(store: store, onAddServer: {
          addSheetRequest = AddSheetRequest(mode: .installer, installerURL: nil, folderURL: nil)
        })
        if let selected = store.activeServer {
          SelectedServerPanel(
            store: store,
            server: selected,
            onOpenSettings: {
              store.settingsServerId = selected.id
              openWindow(id: "settings")
            },
            onOpenFolder: { openGameFolder(for: selected) },
            onRunInstaller: { chooseInstallerForExistingServer(selected) },
            onRemove: { pendingRemoveServer = selected },
            onChangeExecutable: { executableSheetServer = selected },
            onResetPrefix: { requestResetPrefix(for: selected) },
            onShowLog: { showLogSheet = true }
          )
        } else if !store.unreadableServers.isEmpty {
          UnreadableServersPanel(
            servers: store.unreadableServers,
            serversPath: (store.status.appSupport as NSString).appendingPathComponent("servers"),
            onAddServer: {
              addSheetRequest = AddSheetRequest(mode: .installer, installerURL: nil, folderURL: nil)
            }
          )
        }
        ThisMacPanel(status: store.status)
      }
    }
  }

  // MARK: Actions

  private func chooseInstallerForNewServer() {
    let panel = NSOpenPanel()
    panel.title = "Choose Server Windows Installer (.exe)"
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    if let exe = UTType(filenameExtension: "exe") {
      panel.allowedContentTypes = [exe]
    }
    if panel.runModal() == .OK, let url = panel.url {
      openInstallerSheet(with: url)
    }
  }

  private func openInstallerSheet(with url: URL) {
    addSheetRequest = AddSheetRequest(mode: .installer, installerURL: url, folderURL: nil)
  }

  private func chooseFolderForLink() {
    let panel = NSOpenPanel()
    panel.title = "Link Existing Folder"
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    if panel.runModal() == .OK, let url = panel.url {
      addSheetRequest = AddSheetRequest(mode: .linkFolder, installerURL: nil, folderURL: url)
    }
  }

  private func chooseInstallerForExistingServer(_ server: ServerInstance) {
    let panel = NSOpenPanel()
    panel.title = "Run Installer in \(server.displayName)"
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    if let exe = UTType(filenameExtension: "exe") {
      panel.allowedContentTypes = [exe]
    }
    if panel.runModal() == .OK, let url = panel.url {
      store.runInstallerExisting(serverId: server.id, installerPath: url.path)
    }
  }

  private func openGameFolder(for server: ServerInstance) {
    let path = server.resolvedGamePath(appSupport: store.status.appSupport)
    guard !path.isEmpty else { return }
    let url = URL(fileURLWithPath: path)
    if FileManager.default.fileExists(atPath: path) {
      NSWorkspace.shared.open(url)
    }
  }

  private func requestResetPrefix(for server: ServerInstance) {
    let items = FolderScanner.inspectDriveC(server: server, appSupport: store.status.appSupport)
    pendingReset = ResetRequest(server: server, driveCItems: items)
  }
}

// MARK: - Hero Header

private struct HeroHeader: View {
  let store: ServerStore
  let wide: Bool
  @State private var showDisclaimer = false

  var body: some View {
    ZStack(alignment: .topTrailing) {
      Group {
        if wide {
          HStack(alignment: .bottom, spacing: 24) {
            wordmarkBlock
            Spacer(minLength: 0)
            summaryText
              .frame(width: 340, alignment: .leading)
          }
        } else {
          VStack(alignment: .leading, spacing: 14) {
            wordmarkBlock
            summaryText
          }
        }
      }
      .padding(.horizontal, wide ? 28 : 20)
      .padding(.top, 46)
      .padding(.bottom, 20)
      .frame(maxWidth: .infinity, alignment: .leading)

      HStack(spacing: 8) {
        #if SWG_DEV
        DevBuildBadge(version: store.appVersion)
        #endif
        Button {
          showDisclaimer.toggle()
        } label: {
          Chip(text: "Unofficial Community Project", symbol: "exclamationmark.shield")
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(communityDisclaimer)
        .popover(isPresented: $showDisclaimer, arrowEdge: .bottom) {
          VStack(alignment: .leading, spacing: 10) {
            Text("Unofficial Community Project")
              .font(.headline)
            Text(communityDisclaimer)
              .font(.callout)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            Text("SWG on Mac never ships or modifies any server's launcher, game client, or game assets.")
              .font(.callout)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(18)
          .frame(width: 340)
        }
      }
      .padding(.top, 14)
      .padding(.trailing, 24)
    }
  }

  private var wordmarkBlock: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("// UNIVERSAL STAR WARS GALAXIES")
        .font(.mono(10.5, .semibold))
        .tracking(1.8)
        .foregroundStyle(Brand.accent)
        .accessibilityLabel("Universal Star Wars Galaxies")
      Wordmark(size: wide ? 52 : 44)
    }
  }

  private var summaryText: some View {
    Text(
      "Play any Star Wars Galaxies community server on Apple Silicon. "
        + "Direct3D 9 on d9mt and Direct3D 12 on Mullion, straight to Metal."
    )
    .font(.system(size: 14))
    .lineSpacing(3)
    .foregroundStyle(Brand.fg2)
    .fixedSize(horizontal: false, vertical: true)
  }
}

#if SWG_DEV
private struct DevBuildBadge: View {
  let version: String

  var body: some View {
    Chip(
      text: "Dev build · \(version)",
      symbol: "hammer",
      tint: Brand.warning,
      fill: Brand.warningSoft,
      stroke: Brand.warning
    )
    .help("Development build. Debug Logging is on by default and automatic update checks are off.")
  }
}
#endif

// MARK: - Left column: Servers panel & This Mac grid

private struct ServersPanel: View {
  let store: ServerStore
  let onAddServer: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      SectionLabel(title: "SERVERS") {
        Button(action: onAddServer) {
          HStack(spacing: 5) {
            Image(systemName: "plus")
              .font(.system(size: 10.5, weight: .bold))
              .foregroundStyle(Brand.accent)
            Text("Add Server")
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(Brand.fg)
          }
          .padding(.leading, 8)
          .padding(.trailing, 9)
          .padding(.vertical, 4)
          .background(Brand.bgRaised, in: .rect(cornerRadius: 5))
          .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Brand.borderStrong, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(store.isBusy)
        .pointerStyle(.link)
      }

      let listRows = VStack(spacing: 0) {
        ForEach(Array(store.servers.enumerated()), id: \.element.id) { index, server in
          if index > 0 {
            Divider().overlay(Brand.border)
          }
          ServerRow(
            server: server,
            selected: server.id == store.activeServer?.id,
            running: store.isPlaying(serverId: server.id),
            mismatch: store.prefixMismatch(for: server),
            launchable: server.isLaunchable
          ) {
            store.selectServer(server.id)
          }
        }
        ForEach(Array(store.unreadableServers.enumerated()), id: \.element.id) { index, broken in
          if index > 0 || !store.servers.isEmpty {
            Divider().overlay(Brand.border)
          }
          UnreadableServerRow(server: broken)
        }
      }

      ViewThatFits(in: .vertical) {
        listRows
        ScrollView { listRows }
          .scrollBounceBehavior(.basedOnSize)
          .frame(maxHeight: 240)
      }
      .brandPanel(cornerRadius: 8)
      .clipShape(RoundedRectangle(cornerRadius: 8))
    }
  }
}

private struct ServerRow: View {
  let server: ServerInstance
  let selected: Bool
  let running: Bool
  let mismatch: Bool
  let launchable: Bool
  let onSelect: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: onSelect) {
      HStack(spacing: 11) {
        Rectangle()
          .fill(selected ? Brand.accent : Color.clear)
          .frame(width: 3, height: 28)

        StatusPip(color: mismatch || !launchable ? Brand.warning : Brand.good)

        Text(server.displayName)
          .font(.system(size: 14, weight: selected ? .semibold : .medium))
          .foregroundStyle(selected ? Brand.fg : Brand.fg2)
          .lineLimit(1)
          .truncationMode(.tail)

        Spacer(minLength: 8)

        if running {
          Text("RUNNING")
            .font(.mono(9, .bold))
            .tracking(0.8)
            .foregroundStyle(Brand.good)
        }

        DriverBadge(driver: server.driver, selected: selected)
      }
      .padding(.trailing, 14)
      .padding(.vertical, 12)
      .background(selected ? Brand.accentSoft : (hovered ? Brand.surfaceHover : Color.clear))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .pointerStyle(.link)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct UnreadableServerRow: View {
  let server: ServerStore.UnreadableServer

  var body: some View {
    HStack(alignment: .top, spacing: 11) {
      Rectangle()
        .fill(Brand.bad)
        .frame(width: 3, height: 28)

      StatusPip(color: Brand.bad)
        .padding(.top, 5)

      VStack(alignment: .leading, spacing: 2) {
        Text(server.id)
          .font(.mono(12.5, .semibold))
          .foregroundStyle(Brand.fg)
          .lineLimit(1)
        Text(server.reason)
          .font(.system(size: 11))
          .foregroundStyle(Brand.fg2)
          .lineLimit(2)
      }
      Spacer(minLength: 8)
    }
    .padding(.trailing, 14)
    .padding(.vertical, 10)
    .help(server.reason)
  }
}

private struct ThisMacPanel: View {
  let status: SystemStatus

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      SectionLabel(title: "THIS MAC") {
        HUDNote(
          text: status.allGood ? "ALL GOOD" : "CHECK SETUP",
          color: status.allGood ? Brand.fg3 : Brand.warning
        )
      }

      VStack(spacing: 0) {
        HStack(spacing: 0) {
          specCell(
            label: "ENGINE",
            value: status.shortEngineTitle,
            pip: status.engineReady ? Brand.good : Brand.accent
          )
          Divider().overlay(Brand.border)
          specCell(
            label: "ROSETTA",
            value: status.rosettaInstalled ? "Installed" : "Not installed",
            pip: status.rosettaInstalled ? Brand.good : Brand.bad
          )
        }
        Divider().overlay(Brand.border)
        HStack(spacing: 0) {
          specCell(
            label: "DRIVERS",
            value: status.driversDisplay,
            pip: Brand.good
          )
          Divider().overlay(Brand.border)
          specCell(
            label: "MACOS",
            value: status.macosDisplay,
            pip: status.mullionSupported ? Brand.good : Brand.warning
          )
        }
      }
      .brandPanel(cornerRadius: 8)
      .clipShape(RoundedRectangle(cornerRadius: 8))
    }
  }

  private func specCell(label: String, value: String, pip: Color) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        StatusPip(color: pip, size: 5)
        Text(label)
          .font(.mono(9.5, .semibold))
          .tracking(1.4)
          .foregroundStyle(Brand.fg3)
      }
      Text(value)
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(Brand.fg)
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
  }
}

private struct IncludedCapabilities: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionLabel("INCLUDED")
      capability(
        symbol: "bolt",
        title: "Direct3D 9 & 12 to Metal",
        detail: "d9mt for DX9 clients and Mullion for DX12 clients, bundled and signed."
      )
      capability(
        symbol: "square.3.layers.3d",
        title: "Isolated per-server prefixes",
        detail: "Run SWG Restoration, Infinity, Legends or any server side by side."
      )
      capability(
        symbol: "gamecontroller",
        title: "Game Mode & raw mouse-look",
        detail: "macOS Game Mode plus patched Wine mouse input with no camera stutter."
      )
    }
    .padding(.top, 4)
  }

  private func capability(symbol: String, title: String, detail: String) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: symbol)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(Brand.accent)
        .frame(width: 18, alignment: .center)
        .padding(.top, 1)
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Brand.fg)
        Text(detail)
          .font(.system(size: 12))
          .foregroundStyle(Brand.fg2)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

// MARK: - Right column: Selected Server Panel

private struct SelectedServerPanel: View {
  let store: ServerStore
  let server: ServerInstance
  let onOpenSettings: () -> Void
  let onOpenFolder: () -> Void
  let onRunInstaller: () -> Void
  let onRemove: () -> Void
  let onChangeExecutable: () -> Void
  let onResetPrefix: () -> Void
  let onShowLog: () -> Void

  private var mismatch: Bool { store.prefixMismatch(for: server) }
  private var isPlaying: Bool { store.isPlaying(serverId: server.id) }

  private var canPlay: Bool {
    !store.isBusy && !isPlaying && server.isLaunchable && store.status.appleSilicon
      && store.status.rosettaInstalled && !mismatch
      && (server.driver == .d9mt || store.status.mullionSupported)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      // Server name + status chip
      HStack(alignment: .center, spacing: 12) {
        Text(server.displayName)
          .font(.system(size: 22, weight: .bold))
          .foregroundStyle(Brand.fg)
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 8)
        statusChip
      }

      // Primary action, active game session bar, or live operation progress
      if case .working(let kind) = store.phase {
        OperationProgressCard(store: store, kind: kind, onShowLog: onShowLog)
      } else if isPlaying {
        HStack(spacing: 10) {
          StatusPip(color: Brand.good, size: 7)
          VStack(alignment: .leading, spacing: 2) {
            Text("\(server.displayName) is running")
              .font(.system(size: 13.5, weight: .semibold))
              .foregroundStyle(Brand.fg)
            Text("Settings, updates, and other servers stay available while you play.")
              .font(.system(size: 11.5))
              .foregroundStyle(Brand.fg3)
          }
          Spacer(minLength: 8)
          if !store.log.isEmpty {
            Button("Show Log", action: onShowLog)
              .buttonStyle(.plain)
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(Brand.accent)
              .pointerStyle(.link)
          }
          Button("End Processes") {
            store.endLeftoverProcesses(serverId: server.id)
          }
          .buttonStyle(BrandSecondaryButtonStyle(minHeight: 32))
          .fixedSize(horizontal: true, vertical: false)
          .pointerStyle(.link)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Brand.surface, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Brand.borderStrong, lineWidth: 1))
      } else {
        VStack(alignment: .leading, spacing: 10) {
          Button {
            store.launch(serverId: server.id)
          } label: {
            HStack(spacing: 10) {
              Image(systemName: "play.fill")
                .font(.system(size: 14, weight: .bold))
              Text(server.playButtonLabel)
            }
          }
          .buttonStyle(BrandPrimaryButtonStyle(minHeight: 52, fontSize: 15, letterSpacing: 2))
          .disabled(!canPlay)
          .pointerStyle(canPlay ? .link : .default)

          if let prerequisite = playPrerequisite {
            HStack(spacing: 8) {
              Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Brand.warning)
              Text(prerequisite)
                .font(.system(size: 12))
                .foregroundStyle(Brand.fg2)
              Spacer(minLength: 4)
              if !server.isLaunchable {
                Button("Choose Executable…", action: onChangeExecutable)
                  .buttonStyle(.plain)
                  .font(.system(size: 12, weight: .semibold))
                  .foregroundStyle(Brand.accent)
              } else if mismatch {
                Button("Reset Prefix…", action: onResetPrefix)
                  .buttonStyle(.plain)
                  .font(.system(size: 12, weight: .semibold))
                  .foregroundStyle(Brand.accent)
              }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Brand.warningSoft, in: .rect(cornerRadius: 6))
          }
        }
      }

      // Inline completion or error banner
      operationFeedbackBanner

      // Secondary actions row
      HStack(spacing: 0) {
        secondaryAction(symbol: "slider.horizontal.3", title: "Settings", disabled: store.isBusy, action: onOpenSettings)
        Spacer(minLength: 8)
        secondaryAction(symbol: "folder", title: "Open Folder", disabled: store.isBusy, action: onOpenFolder)
        Spacer(minLength: 8)
        secondaryAction(
          symbol: "shippingbox",
          title: "Run Installer…",
          disabled: store.isBusy || isPlaying,
          action: onRunInstaller
        )
        Spacer(minLength: 8)
        secondaryAction(symbol: "trash", title: "Remove…", disabled: store.isBusy || isPlaying, action: onRemove)
      }
      .padding(.horizontal, 4)

      // Server Specs card
      serverSpecsCard

      Spacer(minLength: 0)

      // Bottom Game Mode / shader cache note
      HStack(spacing: 8) {
        Image(systemName: "info.circle")
          .font(.system(size: 12.5))
          .foregroundStyle(Brand.fg3)
        Text("Game Mode activates automatically in fullscreen. Shaders compile and cache on first visit.")
          .font(.system(size: 11.5))
          .foregroundStyle(Brand.fg3)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(22)
    .brandPanel(cornerRadius: 8)
  }

  private var statusChip: some View {
    let (label, pip): (String, Color) = {
      if store.isBusy { return ("Working", Brand.accent) }
      if isPlaying { return ("Running", Brand.good) }
      if mismatch { return ("Prefix Mismatch", Brand.warning) }
      if !server.isLaunchable { return ("Setup Needed", Brand.warning) }
      return ("Ready", Brand.good)
    }()
    return Chip(
      text: label,
      pip: pip,
      tint: Brand.fg,
      fill: Brand.surface,
      stroke: Brand.borderStrong,
      uppercase: false,
      tracking: 0.8
    )
  }

  private var playPrerequisite: String? {
    if !store.status.appleSilicon { return "SWG on Mac requires an Apple Silicon Mac." }
    if !store.status.rosettaInstalled { return "Install Rosetta 2 to run the x86_64 Wine engine." }
    if server.driver == .mullion && !store.status.mullionSupported {
      return "DirectX 12 (Mullion) requires macOS 26.4 or later. Switch to d9mt to play on this Mac."
    }
    if mismatch { return "This server's Wine prefix does not match the active engine." }
    if !server.isLaunchable { return "No launcher or direct game client executable is configured yet." }
    return nil
  }

  @ViewBuilder private var operationFeedbackBanner: some View {
    switch store.phase {
    case .failed(_, let message):
      HStack(spacing: 8) {
        Image(systemName: "xmark.circle.fill")
          .foregroundStyle(Brand.bad)
        Text(message)
          .font(.system(size: 12))
          .foregroundStyle(Brand.fg)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 6)
        if !store.log.isEmpty {
          Button("Show Log", action: onShowLog)
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Brand.accent)
        }
        Button {
          store.clearOperationFeedback()
        } label: {
          Image(systemName: "xmark").font(.system(size: 11)).foregroundStyle(Brand.fg3)
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)
      .background(Brand.surface, in: .rect(cornerRadius: 6))
      .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Brand.bad.opacity(0.6), lineWidth: 1))
    case .succeeded(let kind, let message) where kind != .launch:
      HStack(spacing: 8) {
        Image(systemName: "checkmark.circle.fill")
          .foregroundStyle(Brand.good)
        Text(message)
          .font(.system(size: 12))
          .foregroundStyle(Brand.fg2)
          .lineLimit(2)
        Spacer(minLength: 6)
        if !store.log.isEmpty {
          Button("Show Log", action: onShowLog)
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Brand.accent)
        }
        Button {
          store.clearOperationFeedback()
        } label: {
          Image(systemName: "xmark").font(.system(size: 11)).foregroundStyle(Brand.fg3)
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(Brand.surface, in: .rect(cornerRadius: 6))
      .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Brand.border, lineWidth: 1))
    default:
      EmptyView()
    }
  }

  private func secondaryAction(
    symbol: String,
    title: String,
    disabled: Bool,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Image(systemName: symbol)
          .font(.system(size: 12, weight: .medium))
        Text(title)
          .font(.system(size: 12.5, weight: .medium))
      }
      .foregroundStyle(disabled ? Brand.fg3 : Brand.fg2)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .pointerStyle(disabled ? .default : .link)
  }

  private var serverSpecsCard: some View {
    let targetDriver: GraphicsDriver = server.driver == .mullion ? .d9mt : .mullion
    let canSwitchDriver = !store.isBusy && !isPlaying && !store.savingSetting
      && (targetDriver == .d9mt || store.status.mullionSupported)

    return VStack(spacing: 0) {
      // Graphics driver row
      HStack {
        Text("Graphics driver")
          .font(.system(size: 12.5))
          .foregroundStyle(Brand.fg2)
        Spacer(minLength: 10)
        HStack(spacing: 10) {
          Text(server.driver.displayName)
            .font(.mono(11.5, .medium))
            .foregroundStyle(Brand.fg)
          Button("Switch") {
            store.setServerSetting(serverId: server.id, key: "driver", value: targetDriver.rawValue)
          }
          .buttonStyle(.plain)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(canSwitchDriver ? Brand.accent : Brand.fg3)
          .disabled(!canSwitchDriver)
          .help(
            targetDriver == .mullion && !store.status.mullionSupported
              ? "DirectX 12 (Mullion) requires macOS 26.4 or later."
              : "Switch to \(targetDriver.displayName)"
          )
          .pointerStyle(canSwitchDriver ? .link : .default)
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 11)

      Divider().overlay(Brand.border)

      // Launcher / direct client row
      HStack {
        Text(server.usingDirectClient ? "Direct client" : "Launcher")
          .font(.system(size: 12.5))
          .foregroundStyle(Brand.fg2)
        Spacer(minLength: 10)
        HStack(spacing: 10) {
          Text(server.activeExecutable ?? "Not configured")
            .font(.mono(11.5, .medium))
            .foregroundStyle(server.activeExecutable != nil ? Brand.fg : Brand.warning)
            .lineLimit(1)
            .truncationMode(.middle)
          Button("Change…", action: onChangeExecutable)
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(store.isBusy || isPlaying ? Brand.fg3 : Brand.accent)
            .disabled(store.isBusy || isPlaying)
            .pointerStyle(store.isBusy || isPlaying ? .default : .link)
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 11)

      Divider().overlay(Brand.border)

      // Wine prefix row
      HStack {
        Text("Wine prefix")
          .font(.system(size: 12.5))
          .foregroundStyle(Brand.fg2)
        Spacer(minLength: 10)
        Text(prefixSummary)
          .font(.mono(11.5, .medium))
          .foregroundStyle(mismatch ? Brand.warning : Brand.fg)
          .lineLimit(1)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 11)
    }
    .background(Brand.surface, in: .rect(cornerRadius: 6))
    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Brand.border, lineWidth: 1))
  }

  private var prefixSummary: String {
    if mismatch { return "Engine mismatch (reset required)" }
    return "Isolated (\(store.status.shortEngineTitle))"
  }
}

// MARK: - Live @phase / @step / @progress card

private struct OperationProgressCard: View {
  let store: ServerStore
  let kind: ServerStore.OperationKind
  let onShowLog: () -> Void

  var body: some View {
    let steps = store.currentSteps(for: kind)
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        ProgressView()
          .controlSize(.small)
        Text(store.step.isEmpty ? kind.title + "…" : store.step)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Brand.fg)
          .lineLimit(2)
        Spacer(minLength: 8)
        Button("Show Log", action: onShowLog)
          .buttonStyle(.plain)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Brand.accent)
          .pointerStyle(.link)
        Button("Cancel") { store.cancel() }
          .buttonStyle(.plain)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(Brand.fg2)
          .pointerStyle(.link)
      }

      if let prog = store.progress, prog.total > 0 {
        VStack(alignment: .leading, spacing: 4) {
          ProgressView(value: Double(min(prog.done, prog.total)), total: Double(prog.total))
            .tint(Brand.accent)
          Text(
            "\(prog.label): \(ByteCountFormatter.string(fromByteCount: prog.done, countStyle: .file)) "
              + "of \(ByteCountFormatter.string(fromByteCount: prog.total, countStyle: .file))"
          )
          .font(.mono(10.5, .medium))
          .foregroundStyle(Brand.fg3)
        }
      } else {
        ProgressView()
          .progressViewStyle(.linear)
          .tint(Brand.accent)
      }

      if !steps.isEmpty {
        HStack(spacing: 8) {
          ForEach(Array(steps.enumerated()), id: \.element.id) { idx, item in
            let current = store.stepIndex ?? 0
            let done = idx < current
            let active = idx == current
            HStack(spacing: 5) {
              StatusPip(color: done ? Brand.good : (active ? Brand.accent : Brand.borderStrong), size: 5)
              Text(item.title)
                .font(.mono(9.5, active ? .semibold : .medium))
                .foregroundStyle(active ? Brand.fg : Brand.fg3)
                .lineLimit(1)
            }
          }
        }
      }
    }
    .padding(14)
    .background(Brand.surface, in: .rect(cornerRadius: 6))
    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Brand.accentBorder, lineWidth: 1))
  }
}

// MARK: - First Run empty state card

private struct FirstRunCard: View {
  let store: ServerStore
  @Binding var dropTargeted: Bool
  let onChooseInstaller: () -> Void
  let onDropInstaller: @MainActor (URL) -> Void
  let onLinkFolder: () -> Void
  let onShowLog: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      SectionLabel(title: "ADD YOUR FIRST SERVER") {
        HUDNote(text: "NO SERVERS YET")
      }

      if case .working(let kind) = store.phase {
        OperationProgressCard(store: store, kind: kind, onShowLog: onShowLog)
      } else {
        dropZone
        Button(action: onChooseInstaller) {
          HStack(spacing: 8) {
            Image(systemName: "plus")
              .font(.system(size: 14, weight: .bold))
            Text("CHOOSE INSTALLER…")
          }
        }
        .buttonStyle(BrandPrimaryButtonStyle(minHeight: 48, fontSize: 14, letterSpacing: 1.8))
        .pointerStyle(.link)
      }

      if case .failed(_, let message) = store.phase {
        HStack(spacing: 8) {
          Image(systemName: "xmark.circle.fill").foregroundStyle(Brand.bad)
          Text(message)
            .font(.system(size: 12))
            .foregroundStyle(Brand.fg)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 6)
          if !store.log.isEmpty {
            Button("Show Log", action: onShowLog)
              .buttonStyle(.plain)
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(Brand.accent)
          }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Brand.surface, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Brand.bad.opacity(0.6), lineWidth: 1))
      }

      Spacer(minLength: 0)

      Button(action: onLinkFolder) {
        HStack(spacing: 8) {
          Image(systemName: "folder.badge.gearshape")
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(Brand.fg2)
          Text("Link Existing Folder…")
        }
      }
      .buttonStyle(BrandSecondaryButtonStyle(minHeight: 40))
      .disabled(store.isBusy)
      .pointerStyle(.link)
    }
    .padding(24)
    .brandPanel(cornerRadius: 8)
  }

  private var dropZone: some View {
    VStack(spacing: 10) {
      Image(systemName: "doc.badge.arrow.up")
        .font(.system(size: 26, weight: .regular))
        .foregroundStyle(Brand.accent)
      Text("Drop a server Windows installer (.exe)")
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(Brand.fg)
      Text("e.g. SWG Restoration Install.exe or Infinity-Launcher-Setup.exe")
        .font(.mono(11, .regular))
        .foregroundStyle(Brand.fg3)
        .lineLimit(1)
        .truncationMode(.middle)
    }
    .frame(maxWidth: .infinity)
    .frame(height: 176)
    .padding(.horizontal, 20)
    .background(dropTargeted ? Brand.accentSoft : Brand.surface, in: .rect(cornerRadius: 8))
    .overlay(
      RoundedRectangle(cornerRadius: 8)
        .strokeBorder(dropTargeted ? Brand.accent : Brand.accentBorder, lineWidth: 1.5)
    )
    .contentShape(Rectangle())
    .onTapGesture { onChooseInstaller() }
    .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
      guard let item = providers.first else { return false }
      item.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
        let url: URL? = {
          if let data = data as? Data { return URL(dataRepresentation: data, relativeTo: nil) }
          return data as? URL
        }()
        guard let url, url.pathExtension.lowercased() == "exe" else { return }
        Task { @MainActor in onDropInstaller(url) }
      }
      return true
    }
  }
}

private struct UnreadableServersPanel: View {
  let servers: [ServerStore.UnreadableServer]
  let serversPath: String
  let onAddServer: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 10) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: 18))
          .foregroundStyle(Brand.bad)
        Text("Unreadable Server Configuration")
          .font(.system(size: 18, weight: .bold))
          .foregroundStyle(Brand.fg)
      }

      Text(
        "One or more server instance.json files could not be loaded. "
          + "Update SWG on Mac if a file uses a newer schemaVersion, or inspect the file in Finder."
      )
      .font(.system(size: 13))
      .foregroundStyle(Brand.fg2)
      .fixedSize(horizontal: false, vertical: true)

      VStack(alignment: .leading, spacing: 8) {
        ForEach(servers) { item in
          VStack(alignment: .leading, spacing: 2) {
            Text(item.id)
              .font(.mono(12, .semibold))
              .foregroundStyle(Brand.fg)
            Text(item.reason)
              .font(.system(size: 12))
              .foregroundStyle(Brand.fg2)
              .fixedSize(horizontal: false, vertical: true)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .background(Brand.surface, in: .rect(cornerRadius: 6))
          .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Brand.bad.opacity(0.5), lineWidth: 1))
        }
      }

      Spacer(minLength: 0)

      HStack(spacing: 10) {
        Button("Open Servers Folder") {
          NSWorkspace.shared.open(URL(fileURLWithPath: serversPath))
        }
        .buttonStyle(BrandSecondaryButtonStyle(minHeight: 38))
        .pointerStyle(.link)

        Button("ADD SERVER…", action: onAddServer)
          .buttonStyle(BrandPrimaryButtonStyle(minHeight: 38, fontSize: 12.5, letterSpacing: 1.5))
          .pointerStyle(.link)
      }
    }
    .padding(22)
    .brandPanel(cornerRadius: 8)
  }
}

private struct LoadingPanel: View {
  var body: some View {
    VStack(spacing: 12) {
      ProgressView()
      Text("Checking servers…")
        .font(.system(size: 13))
        .foregroundStyle(Brand.fg2)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .brandPanel(cornerRadius: 8)
  }
}

// MARK: - Window Footer

private struct WindowFooter: View {
  let store: ServerStore

  var body: some View {
    HStack(spacing: 16) {
      Text(communityDisclaimer)
        .font(.system(size: 11))
        .foregroundStyle(Brand.fg3)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 8)
      Button {
        if let repo = store.credits["repo"], let url = URL(string: repo) {
          NSWorkspace.shared.open(url)
        } else if let url = URL(string: "https://github.com/jdrly/swg-on-mac") {
          NSWorkspace.shared.open(url)
        }
      } label: {
        Text("v\(store.appVersion) github.com/jdrly/swg-on-mac")
          .font(.mono(10.5, .medium))
          .foregroundStyle(Brand.fg3)
      }
      .buttonStyle(.plain)
      .pointerStyle(.link)
    }
    .padding(.horizontal, 28)
    .padding(.vertical, 12)
    .overlay(alignment: .top) {
      Divider().overlay(Brand.border)
    }
  }
}

// MARK: - Executable picker sheet (post-install or Change…)

private struct ExecutablePickerSheet: View {
  @Bindable var store: ServerStore
  let server: ServerInstance
  @Environment(\.dismiss) private var dismiss

  @State private var candidates: [String] = []
  @State private var scanning = true
  @State private var launcher = ""
  @State private var directClient = ""
  @State private var directEnabled = false
  @State private var error: String?

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Launch Executables — \(server.displayName)")
          .font(.system(size: 16, weight: .bold))
          .foregroundStyle(Brand.fg)
        Spacer()
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 16)

      Divider().overlay(Brand.border)

      VStack(alignment: .leading, spacing: 16) {
        if scanning {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Scanning game folder and Wine prefix for executables…")
              .font(.system(size: 12.5))
              .foregroundStyle(Brand.fg2)
          }
        }

        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text("Server launcher")
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(Brand.fg)
            Spacer()
            Button("Browse…") { browseExecutable(forDirect: false) }
              .buttonStyle(.plain)
              .font(.system(size: 11.5, weight: .semibold))
              .foregroundStyle(Brand.accent)
          }
          Picker("Server launcher", selection: $launcher) {
            Text("None").tag("")
            ForEach(allOptions(including: launcher), id: \.self) { rel in
              Text(rel).tag(rel)
            }
          }
          .labelsHidden()
          .pickerStyle(.menu)
        }

        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text("Direct game client (optional)")
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(Brand.fg)
            Spacer()
            Button("Browse…") { browseExecutable(forDirect: true) }
              .buttonStyle(.plain)
              .font(.system(size: 11.5, weight: .semibold))
              .foregroundStyle(Brand.accent)
          }
          Picker("Direct game client", selection: $directClient) {
            Text("None").tag("")
            ForEach(allOptions(including: directClient), id: \.self) { rel in
              Text(rel).tag(rel)
            }
          }
          .labelsHidden()
          .pickerStyle(.menu)
        }

        if !directClient.isEmpty {
          Toggle(isOn: $directEnabled) {
            Text("Launch direct game client instead of server launcher")
              .font(.system(size: 12.5))
              .foregroundStyle(Brand.fg2)
          }
          .toggleStyle(.checkbox)
        }

        if let error {
          Text(error)
            .font(.system(size: 12))
            .foregroundStyle(Brand.bad)
        }
      }
      .padding(20)

      Divider().overlay(Brand.border)

      HStack(spacing: 10) {
        Spacer()
        Button("Cancel") { dismiss() }
          .buttonStyle(BrandSecondaryButtonStyle(minHeight: 34))
          .frame(width: 90)
          .keyboardShortcut(.cancelAction)
        Button("SAVE") { save() }
          .buttonStyle(BrandPrimaryButtonStyle(minHeight: 34, fontSize: 12, letterSpacing: 1.4))
          .frame(width: 110)
          .disabled(store.savingSetting)
          .keyboardShortcut(.defaultAction)
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
    }
    .frame(width: 480)
    .background(Brand.bgRaised)
    .onAppear {
      launcher = server.launcher.executable ?? ""
      directClient = server.directClient?.executable ?? ""
      directEnabled = server.directClient?.enabled ?? false
      Task {
        let scanned = await store.scanServerExecutables(serverId: server.id)
        candidates = Array(Set(scanned + store.lastCandidates)).sorted()
        if launcher.isEmpty {
          let detected = FolderScanner.autoDetect(in: candidates)
          launcher = detected.launcher ?? (candidates.count == 1 ? candidates[0] : "")
          if directClient.isEmpty, let dc = detected.directClient {
            directClient = dc
          }
        }
        scanning = false
      }
    }
  }

  private func allOptions(including current: String) -> [String] {
    var set = candidates
    if !current.isEmpty, !set.contains(current) { set.append(current) }
    return set.sorted()
  }

  private func browseExecutable(forDirect: Bool) {
    let gamePath = server.resolvedGamePath(appSupport: store.status.appSupport)
    let driveCPath = (store.status.appSupport as NSString)
      .appendingPathComponent("servers/\(server.id)/prefix/drive_c")
    let panel = NSOpenPanel()
    panel.title = forDirect ? "Choose Direct Game Client (.exe)" : "Choose Server Launcher (.exe)"
    if !gamePath.isEmpty {
      panel.directoryURL = URL(fileURLWithPath: gamePath)
    }
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    if let exe = UTType(filenameExtension: "exe") {
      panel.allowedContentTypes = [exe]
    }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let full = url.standardizedFileURL.path
    let stdGame = gamePath.isEmpty ? "" : URL(fileURLWithPath: gamePath).standardizedFileURL.path
    let stdDriveC = URL(fileURLWithPath: driveCPath).standardizedFileURL.path

    let entry: String?
    if !stdGame.isEmpty && full.hasPrefix(stdGame + "/") {
      entry = String(full.dropFirst(stdGame.count + 1))
    } else if full.hasPrefix(stdDriveC + "/") {
      entry = "C:/" + String(full.dropFirst(stdDriveC.count + 1))
    } else {
      error = "Choose an executable inside this server's game folder or Wine prefix drive_c."
      return
    }
    error = nil
    if let entry {
      if forDirect { directClient = entry } else { launcher = entry }
    }
  }

  private func save() {
    error = nil
    store.updateExecutables(
      serverId: server.id,
      launcher: launcher.isEmpty ? nil : launcher,
      directClient: directClient.isEmpty ? nil : directClient,
      directClientEnabled: !directClient.isEmpty && directEnabled
    ) { err in
      if let err {
        error = err
      } else {
        dismiss()
      }
    }
  }
}

// MARK: - Operation log sheet

private struct LogSheet: View {
  let store: ServerStore
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Operation Log")
          .font(.system(size: 16, weight: .bold))
          .foregroundStyle(Brand.fg)
        Spacer()
        Button("Copy") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(store.log.joined(separator: "\n"), forType: .string)
        }
        .buttonStyle(.bordered)
        Button("Close") { dismiss() }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.cancelAction)
      }
      .padding(16)

      Divider()

      ScrollView {
        Text(store.log.isEmpty ? "No output yet." : store.log.joined(separator: "\n"))
          .font(.mono(11.5, .regular))
          .foregroundStyle(Brand.fg2)
          .frame(maxWidth: .infinity, alignment: .leading)
          .textSelection(.enabled)
          .padding(16)
      }
      .background(Brand.bg)
    }
    .frame(width: 620, height: 420)
  }
}
