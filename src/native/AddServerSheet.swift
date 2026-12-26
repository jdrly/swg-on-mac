// Add SWG Server sheet supporting both ADR 0004 onboarding flows:
//   1. Run Installer (managed game folder + isolated Wine prefix)
//   2. Link Existing Folder (external folder mounted at S:\, never moved or modified,
//      with launcher and optional direct game client pickers)
//
// In v0.1, Isolated Wine prefix is fixed on (informational, non-toggleable) per ADR 0004.

import SwiftUI

enum AddServerMode: String, CaseIterable, Identifiable {
  case installer
  case linkFolder

  var id: Self { self }

  var title: String {
    switch self {
    case .installer: "Run Installer"
    case .linkFolder: "Link Existing Folder"
    }
  }

  var sheetTitle: String {
    switch self {
    case .installer: "Add SWG Server"
    case .linkFolder: "Link Existing Folder"
    }
  }
}

struct AddServerSheet: View {
  let store: ServerStore
  let initialInstallerURL: URL?
  let initialFolderURL: URL?
  @Environment(\.dismiss) private var dismiss

  @State private var mode: AddServerMode
  @State private var installerURL: URL?
  @State private var isNSIS = false
  @State private var installerSizeText = ""

  @State private var folderURL: URL?
  @State private var folderCandidates: [String] = []
  @State private var selectedLauncher = ""
  @State private var selectedDirectClient = ""
  @State private var launchDirectByDefault = false

  @State private var serverName = ""
  @State private var lastSuggestedName = ""
  @State private var driver: GraphicsDriver = .d9mt

  @State private var sourceError: String?
  @State private var nameError: String?
  @FocusState private var nameFocused: Bool

  init(
    store: ServerStore,
    initialMode: AddServerMode,
    initialInstallerURL: URL?,
    initialFolderURL: URL?
  ) {
    self.store = store
    self.initialInstallerURL = initialInstallerURL
    self.initialFolderURL = initialFolderURL
    _mode = State(initialValue: initialMode)
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider().overlay(Brand.border)
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          modePicker
          if mode == .installer {
            installerPill
          } else {
            folderPill
          }
          nameField
          if mode == .linkFolder {
            executablePickers
          }
          driverSelector
          isolatedPrefixRow
          if mode == .installer {
            HStack(spacing: 7) {
              Image(systemName: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(Brand.fg3)
              Text("If the Windows installer asks for a destination folder, choose drive S:\\.")
                .font(.system(size: 11.5))
                .foregroundStyle(Brand.fg3)
            }
          }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
      }
      Divider().overlay(Brand.border)
      footer
    }
    .frame(width: 540)
    .frame(minHeight: mode == .linkFolder ? 580 : 472, maxHeight: 680)
    .background(Brand.bgRaised)
    .onAppear {
      if let initialInstallerURL {
        applyInstaller(initialInstallerURL)
      }
      if let initialFolderURL {
        applyFolder(initialFolderURL)
      }
    }
  }

  // MARK: Header & mode switcher

  private var header: some View {
    HStack {
      Text(mode.sheetTitle)
        .font(.system(size: 18, weight: .bold))
        .foregroundStyle(Brand.fg)
      Spacer()
      Button {
        dismiss()
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(Brand.fg3)
          .frame(width: 26, height: 26)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Close")
    }
    .padding(.horizontal, 22)
    .padding(.top, 18)
    .padding(.bottom, 14)
  }

  private var modePicker: some View {
    HStack(spacing: 8) {
      ForEach(AddServerMode.allCases) { option in
        let active = mode == option
        Button {
          mode = option
          sourceError = nil
          if option == .installer, let url = installerURL {
            applySuggestedName(FolderScanner.suggestedServerName(forInstaller: url.path))
          } else if option == .linkFolder, let url = folderURL {
            applySuggestedName(FolderScanner.suggestedServerName(forFolder: url.path))
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: option == .installer ? "shippingbox" : "folder.badge.gearshape")
              .font(.system(size: 11.5, weight: .semibold))
            Text(option.title)
              .font(.system(size: 12.5, weight: active ? .semibold : .medium))
          }
          .foregroundStyle(active ? Brand.accent : Brand.fg2)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 8)
          .background(active ? Brand.accentSoft : Brand.surface, in: .rect(cornerRadius: 6))
          .overlay(
            RoundedRectangle(cornerRadius: 6)
              .strokeBorder(active ? Brand.accentBorder : Brand.border, lineWidth: 1)
          )
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
      }
    }
  }

  // MARK: Source pills

  private var installerPill: some View {
    sourcePill(
      symbol: "shippingbox",
      url: installerURL,
      name: installerURL?.lastPathComponent ?? "",
      nameSize: 12,
      detail: installerMetaLine,
      detailSize: 11.5,
      emptyName: "No installer selected",
      emptyDetail: "Choose a Windows server installer (.exe)",
      onChoose: pickInstaller
    )
  }

  private var installerMetaLine: String {
    if isNSIS {
      return installerSizeText.isEmpty ? "Windows NSIS installer" : "\(installerSizeText), Windows NSIS installer"
    }
    return installerSizeText.isEmpty ? "Windows executable installer" : "\(installerSizeText), Windows installer"
  }

  private var folderPill: some View {
    let path = folderURL?.path ?? ""
    return sourcePill(
      symbol: "folder.badge.gearshape",
      url: folderURL,
      name: FolderScanner.abbreviateHome(path),
      nameSize: 11.5,
      detail: FolderScanner.isSWGLonMacFolder(path)
        ? "SWGL on Mac detected. Original folder is never moved or modified."
        : "Original folder is never moved, copied, or modified.",
      detailSize: 11,
      emptyName: "No folder selected",
      emptyDetail: "Choose an existing SWG game folder or SWGL on Mac Game folder",
      onChoose: pickFolder
    )
  }

  private func sourcePill(
    symbol: String,
    url: URL?,
    name: String,
    nameSize: CGFloat,
    detail: String,
    detailSize: CGFloat,
    emptyName: String,
    emptyDetail: String,
    onChoose: @escaping () -> Void
  ) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Image(systemName: symbol)
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(Brand.accent)
        VStack(alignment: .leading, spacing: 2) {
          Text(url == nil ? emptyName : name)
            .font(url == nil ? .system(size: 12.5, weight: .medium) : .mono(nameSize, .semibold))
            .foregroundStyle(Brand.fg)
            .lineLimit(1)
            .truncationMode(.middle)
          Text(url == nil ? emptyDetail : detail)
            .font(.system(size: url == nil ? 11.5 : detailSize))
            .foregroundStyle(Brand.fg3)
            .lineLimit(1)
        }
        .help(url?.path ?? "")
        Spacer(minLength: 8)
        Button(url == nil ? "Choose…" : "Change…", action: onChoose)
          .buttonStyle(.plain)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Brand.accent)
          .pointerStyle(.link)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 11)
      .background(Brand.surface, in: .rect(cornerRadius: 6))
      .overlay(
        RoundedRectangle(cornerRadius: 6)
          .strokeBorder(sourceError != nil ? Brand.bad : Brand.borderStrong, lineWidth: 1)
      )

      if let sourceError {
        Text(sourceError)
          .font(.system(size: 11.5))
          .foregroundStyle(Brand.bad)
      }
    }
  }

  // MARK: Server name

  private var nameField: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Server name")
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(Brand.fg)
      TextField("e.g. SWG Restoration", text: $serverName)
        .textFieldStyle(.plain)
        .font(.system(size: 13.5, weight: .medium))
        .foregroundStyle(Brand.fg)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Brand.bg, in: .rect(cornerRadius: 6))
        .overlay(
          RoundedRectangle(cornerRadius: 6)
            .strokeBorder(nameError != nil ? Brand.bad : Brand.borderStrong, lineWidth: 1)
        )
        .focused($nameFocused)
        .onChange(of: serverName) { _, newValue in
          if nameError != nil, !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            nameError = nil
          }
        }

      if let nameError {
        Text(nameError)
          .font(.system(size: 11.5))
          .foregroundStyle(Brand.bad)
      }
    }
  }

  // MARK: Link Existing Folder executable pickers

  private var executablePickers: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top, spacing: 10) {
        ExecutablePickerField(
          title: "Server launcher",
          candidates: folderCandidates,
          selection: $selectedLauncher,
          enabled: folderURL != nil
        ) {
          pickExecutableInFolder(forDirectClient: false)
        }
        ExecutablePickerField(
          title: "Direct game client (optional)",
          candidates: folderCandidates,
          selection: $selectedDirectClient,
          enabled: folderURL != nil
        ) {
          pickExecutableInFolder(forDirectClient: true)
        }
      }

      if !selectedDirectClient.isEmpty {
        Toggle(isOn: $launchDirectByDefault) {
          Text("Launch direct game client instead of server launcher")
            .font(.system(size: 12))
            .foregroundStyle(Brand.fg2)
        }
        .toggleStyle(.checkbox)
      }
    }
  }

  // MARK: Graphics driver cards

  private var driverSelector: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Graphics driver")
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(Brand.fg)

      HStack(spacing: 10) {
        ForEach(GraphicsDriver.allCases) { option in
          let selected = driver == option
          let available = option == .d9mt || store.status.mullionSupported
          Button {
            if available { driver = option }
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              Text(option.displayName)
                .font(.mono(12, .semibold))
                .foregroundStyle(selected ? Brand.accent : (available ? Brand.fg2 : Brand.fg3))
              Text(
                available
                  ? option.shortDescription
                  : "Requires macOS 26.4 or later (this Mac runs \(store.status.macosVersion))"
              )
              .font(.system(size: 11.5))
              .foregroundStyle(selected ? Brand.fg2 : Brand.fg3)
              .lineLimit(2)
              .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(selected ? Brand.accentSoft : Brand.surface, in: .rect(cornerRadius: 6))
            .overlay(
              RoundedRectangle(cornerRadius: 6)
                .strokeBorder(selected ? Brand.accent : Brand.border, lineWidth: selected ? 1.5 : 1)
            )
            .opacity(available ? 1 : 0.6)
          }
          .buttonStyle(.plain)
          .disabled(!available)
          .pointerStyle(available ? .link : .default)
          .accessibilityAddTraits(selected ? .isSelected : [])
        }
      }
    }
  }

  // MARK: Fixed-on Isolated Wine prefix row (ADR 0004)

  private var isolatedPrefixRow: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text("Isolated Wine prefix")
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(Brand.fg)
        Text(
          mode == .installer
            ? "Keeps settings, D3DX and mods separate from other servers"
            : "Mounted as S:\\ with separate registry, D3DX and shader cache"
        )
        .font(.system(size: 11.5))
        .foregroundStyle(Brand.fg3)
      }
      Spacer(minLength: 8)
      Chip(
        text: "Always On",
        pip: Brand.good,
        tint: Brand.fg2,
        fill: Brand.bgRaised,
        stroke: Brand.borderStrong,
        tracking: 1.0
      )
      .help("Every server instance gets its own isolated Wine prefix in v0.1.")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(Brand.surface, in: .rect(cornerRadius: 6))
    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Brand.border, lineWidth: 1))
  }

  // MARK: Footer

  private var footer: some View {
    HStack(spacing: 10) {
      Spacer()
      Button("Cancel") {
        dismiss()
      }
      .buttonStyle(BrandSecondaryButtonStyle(minHeight: 36))
      .frame(width: 92)
      .keyboardShortcut(.cancelAction)

      Button(mode == .installer ? "INSTALL SERVER" : "LINK FOLDER") {
        submit()
      }
      .buttonStyle(BrandPrimaryButtonStyle(minHeight: 36, fontSize: 12, letterSpacing: 1.4))
      .frame(width: 168)
      .disabled(store.isBusy)
      .keyboardShortcut(.defaultAction)
    }
    .padding(.horizontal, 22)
    .padding(.vertical, 14)
  }

  // MARK: File pickers & submission

  private func pickInstaller() {
    if let url = FilePicker.chooseExecutable(title: "Choose Server Installer (.exe)") {
      applyInstaller(url)
    }
  }

  private func pickFolder() {
    if let url = FilePicker.chooseFolder(title: "Link Existing Folder") {
      applyFolder(url)
    }
  }

  private func pickExecutableInFolder(forDirectClient: Bool) {
    guard let folderURL, let picked = FilePicker.chooseExecutable(
      title: forDirectClient ? "Choose Direct Game Client (.exe)" : "Choose Server Launcher (.exe)",
      in: folderURL
    ) else { return }
    guard let rel = FolderScanner.relativePath(of: picked, in: folderURL) else {
      sourceError = "Choose an executable inside the selected game folder."
      return
    }
    sourceError = nil
    if forDirectClient {
      selectedDirectClient = rel
    } else {
      selectedLauncher = rel
    }
  }

  private func applyInstaller(_ url: URL) {
    installerURL = url
    sourceError = nil
    isNSIS = FolderScanner.isNSISInstaller(url)
    if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
       let size = attrs[.size] as? Int64
    {
      installerSizeText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    } else {
      installerSizeText = ""
    }
    applySuggestedName(FolderScanner.suggestedServerName(forInstaller: url.path))
  }

  private func applyFolder(_ url: URL) {
    folderURL = url
    sourceError = nil
    let scanned = FolderScanner.scanExecutables(in: url)
    folderCandidates = scanned
    let suggested = FolderScanner.suggestedExecutables(in: scanned)
    selectedLauncher = suggested.launcher
    selectedDirectClient = suggested.directClient
    launchDirectByDefault = suggested.launcher.isEmpty && !suggested.directClient.isEmpty
    applySuggestedName(FolderScanner.suggestedServerName(forFolder: url.path))
  }

  private func applySuggestedName(_ suggested: String) {
    let trimmed = serverName.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || serverName == lastSuggestedName {
      serverName = suggested
      lastSuggestedName = suggested
      nameError = nil
    }
  }

  private func submit() {
    sourceError = nil
    nameError = nil
    let trimmedName = serverName.trimmingCharacters(in: .whitespacesAndNewlines)

    if mode == .installer, installerURL == nil {
      sourceError = "Choose a Windows server installer (.exe) first."
    } else if mode == .linkFolder, folderURL == nil {
      sourceError = "Choose an existing SWG game folder first."
    }

    if trimmedName.isEmpty {
      nameError = "Enter a name for this server."
      nameFocused = true
    }

    guard sourceError == nil, nameError == nil else { return }

    if mode == .installer, let installerURL {
      dismiss()
      store.runInstallerNew(installerPath: installerURL.path, name: trimmedName, driver: driver)
    } else if mode == .linkFolder, let folderURL {
      dismiss()
      store.linkExistingFolder(
        folderPath: folderURL.path,
        name: trimmedName,
        driver: driver,
        launcher: selectedLauncher.isEmpty ? nil : selectedLauncher,
        directClient: selectedDirectClient.isEmpty ? nil : selectedDirectClient,
        directClientEnabled: !selectedDirectClient.isEmpty && launchDirectByDefault
      )
    }
  }
}
