// App updates with Sparkle 2 (Contents/Frameworks/Sparkle.framework), modeled on
// swtor-on-mac: SUFeedURL and SUPublicEDKey live in Info.plist, and the update flow
// renders in a native SwiftUI Liquid Glass window instead of Sparkle's default UI.
//
// Development builds (compiled with -D SWG_DEV, SWGChannel dev in Info.plist, version
// X.Y.Z-dev.N) disable automatic update checks; manual "Check for Updates…" still works.
//
// For local testing, `defaults write cz.jandrly.swgonmac SWGUpdateFeedURL <url>` overrides
// the appcast URL (Sparkle permits http only on 127.0.0.1/localhost).

import AppKit
import Sparkle
import SwiftUI

@MainActor @Observable
final class Updates: NSObject, SPUUpdaterDelegate {
  static let appBundleID = "cz.jandrly.swgonmac"
  static let feedOverrideKey = "SWGUpdateFeedURL"

  #if SWG_DEV
  nonisolated static let isDevBuild = true
  #else
  nonisolated static let isDevBuild = false
  #endif

  private(set) var updater: SPUUpdater?
  @ObservationIgnored private var userDriver: UserDriver?
  @ObservationIgnored private var heldInstall: (() -> Void)?

  // True while a server install, link, launch, reset or removal is running
  @ObservationIgnored var isBusy: () -> Bool = { false }
  @ObservationIgnored var sheetOpen: () -> Bool = { false }
  @ObservationIgnored var closeSheets: () -> Void = {}

  func start() {
    let app = Bundle.main
    guard app.bundleIdentifier == Updates.appBundleID else {
      NSLog("SWG on Mac: not running as %@; update checks disabled", Updates.appBundleID)
      return
    }
    let driver = UserDriver()
    let updater = SPUUpdater(hostBundle: app, applicationBundle: app, userDriver: driver, delegate: self)
    do {
      try updater.start()
    } catch {
      NSLog("SWG on Mac: Sparkle did not start: %@", error.localizedDescription)
      return
    }
    userDriver = driver
    self.updater = updater
    if Updates.isDevBuild { updater.automaticallyChecksForUpdates = false }
    NSLog(
      "SWG on Mac: update checks %@, feed %@",
      updater.automaticallyChecksForUpdates ? "automatic" : "manual",
      updater.feedURL?.absoluteString ?? "-"
    )
  }

  var available: Bool { updater != nil }

  func checkForUpdates() { updater?.checkForUpdates() }

  var automaticChecks: Bool {
    get { updater?.automaticallyChecksForUpdates ?? !Updates.isDevBuild }
    set { if !Updates.isDevBuild { updater?.automaticallyChecksForUpdates = newValue } }
  }

  func operationIdle() {
    guard !isBusy(), let install = heldInstall else { return }
    heldInstall = nil
    NSLog("SWG on Mac: operation finished; installing held update")
    if sheetOpen() { installAfterClosingSheets(install) } else { install() }
  }

  // An open sheet would keep the app from quitting for the relaunch
  private func installAfterClosingSheets(_ install: @escaping () -> Void) {
    closeSheets()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { install() }
  }

  // MARK: SPUUpdaterDelegate

  func feedURLString(for updater: SPUUpdater) -> String? {
    let feed = UserDefaults.standard.string(forKey: Updates.feedOverrideKey)
    return (feed?.isEmpty ?? true) ? nil : feed
  }

  func updater(
    _ updater: SPUUpdater,
    shouldPostponeRelaunchForUpdate item: SUAppcastItem,
    untilInvokingBlock installHandler: @escaping () -> Void
  ) -> Bool {
    if !isBusy() {
      guard sheetOpen() else { return false }
      installAfterClosingSheets(installHandler)
      return true
    }
    NSLog("SWG on Mac: holding update %@ until current operation finishes", item.displayVersionString)
    heldInstall = installHandler
    userDriver?.window.showHeld()
    return true
  }

  func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
    NSLog("SWG on Mac: update aborted: %@", error.localizedDescription)
  }
}

// MARK: - Sparkle user driver

@MainActor
final class UserDriver: NSObject, SPUUserDriver {
  let window: UpdateWindow

  override init() {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    window = UpdateWindow(currentVersion: version, icon: NSApp.applicationIconImage)
    super.init()
  }

  private func cancelPreparedInstall(_ reply: @escaping (SPUUserUpdateChoice) -> Void) {
    let defaults = UserDefaults.standard
    let keys = ["SUSkippedVersion", "SUSkippedMajorVersion", "SUSkippedMajorSubreleaseVersion"]
    let before = keys.map { defaults.object(forKey: $0) }
    reply(.skip)
    DispatchQueue.main.async {
      for (key, value) in zip(keys, before) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
      }
    }
  }

  func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
    reply(SUUpdatePermissionResponse(automaticUpdateChecks: !Updates.isDevBuild, sendSystemProfile: false))
  }

  func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
    window.showChecking(cancel: cancellation)
  }

  func showUpdateFound(
    with appcastItem: SUAppcastItem,
    state: SPUUserUpdateState,
    reply: @escaping (SPUUserUpdateChoice) -> Void
  ) {
    let ready = state.stage == .installing
    window.showFound(
      version: appcastItem.displayVersionString,
      notes: appcastItem.itemDescription ?? "",
      notesFormat: appcastItem.itemDescriptionFormat ?? "html",
      readyToInstall: ready
    ) { [weak self] choice in
      if ready && choice == .dismiss {
        self?.cancelPreparedInstall(reply)
      } else {
        reply(choice)
      }
    }
  }

  func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
    let text = String(decoding: downloadData.data, as: UTF8.self)
    let type = downloadData.mimeType ?? ""
    let format = type.contains("html") ? "html"
      : type.contains("markdown") || downloadData.url.pathExtension == "md" ? "markdown" : "plain"
    window.showNotes(text, format: format)
  }

  func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {
    window.showNotes("Could not load release notes.", format: "plain")
  }

  func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
    window.showUpToDate(acknowledge: acknowledgement)
  }

  func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
    window.showError(error.localizedDescription, acknowledge: acknowledgement)
  }

  func showDownloadInitiated(cancellation: @escaping () -> Void) {
    window.showDownloading(cancel: cancellation)
  }

  func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
    window.setExpectedLength(expectedContentLength)
  }

  func showDownloadDidReceiveData(ofLength length: UInt64) {
    window.addReceived(length)
  }

  func showDownloadDidStartExtractingUpdate() {
    window.showExtracting(0)
  }

  func showExtractionReceivedProgress(_ progress: Double) {
    window.showExtracting(progress)
  }

  func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
    window.showReadyToInstall { [weak self] choice in
      if choice == .dismiss { self?.cancelPreparedInstall(reply) } else { reply(choice) }
    }
  }

  func showInstallingUpdate(
    withApplicationTerminated applicationTerminated: Bool,
    retryTerminatingApplication: @escaping () -> Void
  ) {
    window.showInstalling(retry: applicationTerminated ? nil : retryTerminatingApplication)
  }

  func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
    window.close()
    acknowledgement()
  }

  func showUpdateInFocus() {
    window.showAgain()
  }

  func dismissUpdateInstallation() {
    window.close()
  }
}

// MARK: - Update window

@MainActor @Observable
final class UpdateModel {
  enum Phase: Equatable {
    case checking
    case found
    case downloading(received: UInt64, expected: UInt64)
    case extracting(Double)
    case ready
    case installing
    case held
    case upToDate(String)
    case failed(String)
  }

  struct Update: Equatable {
    var version: String
    var notes: String
    var notesFormat: String
    var readyToInstall: Bool
  }

  let currentVersion: String
  let icon: NSImage
  var phase: Phase = .checking
  var update: Update?

  var onInstall: (() -> Void)?
  var onLater: (() -> Void)?
  var onSkip: (() -> Void)?
  var onCancel: (() -> Void)?
  var onAcknowledge: (() -> Void)?
  var onRetryQuit: (() -> Void)?

  init(currentVersion: String, icon: NSImage) {
    self.currentVersion = currentVersion
    self.icon = icon
  }

  func clearActions() {
    onInstall = nil
    onLater = nil
    onSkip = nil
    onCancel = nil
    onAcknowledge = nil
    onRetryQuit = nil
  }
}

@MainActor
final class UpdateWindow: NSObject, NSWindowDelegate {
  private let model: UpdateModel
  private var window: NSWindow?

  init(currentVersion: String, icon: NSImage) {
    model = UpdateModel(currentVersion: currentVersion, icon: icon)
    super.init()
  }

  func showChecking(cancel: @escaping () -> Void) {
    model.clearActions()
    model.update = nil
    model.onCancel = cancel
    show(.checking)
  }

  func showFound(
    version: String,
    notes: String,
    notesFormat: String,
    readyToInstall: Bool,
    reply: @escaping (SPUUserUpdateChoice) -> Void
  ) {
    model.clearActions()
    model.update = .init(version: version, notes: notes, notesFormat: notesFormat, readyToInstall: readyToInstall)
    var replied = false
    let once: (SPUUserUpdateChoice) -> Void = { choice in
      guard !replied else { return }
      replied = true
      reply(choice)
    }
    model.onInstall = { once(.install) }
    model.onLater = { once(.dismiss) }
    model.onSkip = { once(.skip) }
    show(.found)
  }

  func showNotes(_ notes: String, format: String) {
    model.update?.notes = notes
    model.update?.notesFormat = format
  }

  func showDownloading(cancel: @escaping () -> Void) {
    model.clearActions()
    model.onCancel = cancel
    show(.downloading(received: 0, expected: 0))
  }

  func setExpectedLength(_ expected: UInt64) {
    if case .downloading(let received, _) = model.phase {
      model.phase = .downloading(received: received, expected: expected)
    }
    if let window { fit(window) }
  }

  func addReceived(_ length: UInt64) {
    if case .downloading(let received, let expected) = model.phase {
      model.phase = .downloading(received: received + length, expected: expected)
    }
  }

  func showExtracting(_ progress: Double) {
    // Each progress step must not reopen the window or bring it to the front
    if case .extracting = model.phase {
      model.phase = .extracting(progress)
      return
    }
    model.clearActions()
    show(.extracting(progress))
  }

  func showReadyToInstall(reply: @escaping (SPUUserUpdateChoice) -> Void) {
    model.clearActions()
    var replied = false
    model.onInstall = { if !replied { replied = true; reply(.install) } }
    model.onLater = { if !replied { replied = true; reply(.dismiss) } }
    show(.ready)
  }

  func showHeld() {
    model.clearActions()
    model.onAcknowledge = { [weak self] in self?.close() }
    show(.held)
  }

  // retry asks the app to quit again: something can stop the first attempt
  func showInstalling(retry: (() -> Void)?) {
    model.clearActions()
    model.onRetryQuit = retry
    show(.installing)
  }

  func showUpToDate(acknowledge: @escaping () -> Void) {
    model.clearActions()
    model.update = nil
    model.onAcknowledge = { [weak self] in acknowledge(); self?.close() }
    show(.upToDate("SWG on Mac \(model.currentVersion) is the latest version."))
  }

  func showError(_ message: String, acknowledge: @escaping () -> Void) {
    model.clearActions()
    model.update = nil
    model.onAcknowledge = { [weak self] in acknowledge(); self?.close() }
    show(.failed(message))
  }

  // Reopens the window if it was closed while the update went on
  func showAgain() {
    if window == nil { show(model.phase) } else { bringToFront() }
  }

  private func bringToFront() {
    guard let window else { return }
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
  }

  func close() {
    model.clearActions()
    window?.delegate = nil
    window?.close()
    window = nil
    model.update = nil
  }

  private func show(_ phase: UpdateModel.Phase) {
    withAnimation(.smooth) { model.phase = phase }
    if let window {
      fit(window)
    } else {
      // Disable SwiftUI auto-sizing so fit() resizes outside AppKit's constraint pass (macOS 26).
      let hosting = NSHostingController(rootView: UpdateView(model: model))
      hosting.sizingOptions = []
      let window = NSWindow(contentViewController: hosting)
      window.styleMask = [.titled, .closable, .fullSizeContentView]
      window.titlebarAppearsTransparent = true
      window.titleVisibility = .hidden
      window.title = "Software Update"
      window.isReleasedWhenClosed = false
      window.delegate = self
      fit(window)
      fit(window)
      window.center()
      self.window = window
    }
    bringToFront()
  }

  private func fit(_ window: NSWindow) {
    guard let hosting = window.contentViewController as? NSHostingController<UpdateView> else { return }
    hosting.view.layoutSubtreeIfNeeded()
    let size = hosting.sizeThatFits(in: CGSize(width: UpdateView.width, height: 10_000))
    var frame = window.frameRect(forContentRect: CGRect(origin: .zero, size: size))
    guard frame.size != window.frame.size else { return }
    frame.origin = CGPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
    window.setFrame(frame, display: true)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    window = nil
    // Without one of these the update goes on, and showAgain needs the remaining actions
    if let action = model.onCancel ?? model.onLater ?? model.onAcknowledge {
      model.clearActions()
      action()
    }
    return true
  }
}

struct UpdateView: View {
  static let width: CGFloat = 540
  let model: UpdateModel

  var body: some View {
    VStack(spacing: 18) {
      UpdateHeader(model: model)
      if let update = model.update, model.phase != .checking {
        NotesCard(update: update)
      }
      UpdateStatusCard(phase: model.phase)
      UpdateButtons(model: model)
    }
    .padding(.horizontal, 32)
    .padding(.top, 30)
    .padding(.bottom, 24)
    .frame(width: UpdateView.width)
    .animation(.smooth, value: model.phase)
  }
}

private struct UpdateHeader: View {
  let model: UpdateModel

  var body: some View {
    HStack(spacing: 16) {
      Image(nsImage: model.icon)
        .resizable()
        .frame(width: 64, height: 64)
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
          .font(.title2.weight(.semibold))
        if let subtitle {
          Text(subtitle)
            .foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 0)
    }
  }

  private var title: String {
    switch model.phase {
    case .checking: "Checking for updates…"
    case .upToDate: "You're up to date"
    case .failed: "Could not update SWG on Mac"
    default: "Update available"
    }
  }

  private var subtitle: String? {
    switch model.phase {
    case .checking: nil
    case .upToDate(let message), .failed(let message): message
    default: model.update.map { "Version \($0.version). You have \(model.currentVersion)." }
    }
  }
}

private struct NotesCard: View {
  let update: UpdateModel.Update

  var body: some View {
    ScrollView {
      ReleaseNotes(text: update.notes, format: update.notesFormat)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
    }
    .frame(height: 220)
    .glassEffect(.regular, in: .rect(cornerRadius: 18))
  }
}

struct ReleaseNotes: View {
  let text: String
  let format: String

  var body: some View {
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      Text("No release notes.").foregroundStyle(.secondary)
    } else if format == "html" {
      Text(Self.plainText(html: text)).textSelection(.enabled)
    } else if format == "markdown" {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
          switch block {
          case .heading(let level, let text):
            Text(inline(text))
              .font(level <= 2 ? .headline : .subheadline.weight(.semibold))
              .padding(.top, 4)
          case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
              Text("•").foregroundStyle(.secondary)
              Text(inline(text))
            }
          case .paragraph(let text):
            Text(inline(text))
          }
        }
      }
      .textSelection(.enabled)
    } else {
      Text(text).textSelection(.enabled)
    }
  }

  private enum Block { case heading(Int, String), bullet(String), paragraph(String) }

  private var blocks: [Block] {
    var blocks: [Block] = []
    var paragraph: [String] = []
    func flush() {
      if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
      paragraph = []
    }
    for raw in text.components(separatedBy: .newlines) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.isEmpty {
        flush()
      } else if line.hasPrefix("#") {
        flush()
        let level = line.prefix { $0 == "#" }.count
        blocks.append(.heading(level, line.dropFirst(level).trimmingCharacters(in: .whitespaces)))
      } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
        flush()
        blocks.append(.bullet(String(line.dropFirst(2))))
      } else if raw.hasPrefix("  "), case .bullet(let previous)? = blocks.last, paragraph.isEmpty {
        blocks[blocks.count - 1] = .bullet(previous + " " + line)
      } else {
        paragraph.append(line)
      }
    }
    flush()
    return blocks
  }

  private func inline(_ text: String) -> AttributedString {
    (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
  }

  // Not NSAttributedString's HTML importer: it runs WebKit in a nested run loop, which isn't safe in body
  static func plainText(html: String) -> String {
    var text = html
    for (pattern, replacement) in [
      (#"<!--[\s\S]*?-->|<(head|style|script)\b[\s\S]*?</\1\s*>"#, ""),
      (#"\s+"#, " "),
      (#" ?<br\b[^>]*> ?"#, "\n"),
      (#" ?<li\b[^>]*> ?"#, "\n• "),
      (#" ?</li\s*> ?"#, ""),
      (#" ?</?(p|div|h[1-6]|ul|ol|table|tr|blockquote|pre)\b[^>]*> ?"#, "\n\n"),
      (#"<[^>]+>"#, ""),
      (#"\n\s*\n"#, "\n\n"),
      (#"\n\n(?=• )"#, "\n"),
      (#"•\s+"#, "• "),
    ] {
      text = text.replacingOccurrences(of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive])
    }
    text = text.replacing(#/&#(?:x([0-9a-fA-F]+)|([0-9]+));/#) { match in
      let code = match.1.flatMap { UInt32($0, radix: 16) } ?? match.2.flatMap { UInt32($0) }
      return code.flatMap(Unicode.Scalar.init).map { String($0) } ?? String(match.0)
    }
    for (entity, character) in [
      ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&"),
    ] {
      text = text.replacingOccurrences(of: entity, with: character)
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

private struct UpdateStatusCard: View {
  let phase: UpdateModel.Phase

  var body: some View {
    Group {
      switch phase {
      case .checking:
        card { ProgressView().progressViewStyle(.linear) }
      case .downloading(let received, let expected):
        card {
          if expected > 0 {
            ProgressView(value: Double(received), total: Double(max(expected, received)))
            Text("Downloading… \(bytes(received)) of \(bytes(expected))")
          } else {
            ProgressView().progressViewStyle(.linear)
            Text("Downloading…")
          }
        }
      case .extracting(let progress):
        card {
          ProgressView(value: progress)
          Text("Preparing update…")
        }
      case .ready:
        card { Label("Ready to install.", systemImage: "checkmark.circle.fill") }
      case .installing:
        card {
          ProgressView().progressViewStyle(.linear)
          Text("Installing update. SWG on Mac will relaunch shortly.")
        }
      case .held:
        card {
          Label(
            "Waiting for the current operation to finish. The update will install and relaunch automatically.",
            systemImage: "hourglass"
          )
          .multilineTextAlignment(.leading)
        }
      case .found, .upToDate, .failed:
        EmptyView()
      }
    }
    .transition(.blurReplace)
  }

  private func card(@ViewBuilder _ content: () -> some View) -> some View {
    VStack(spacing: 10) { content() }
      .font(.callout)
      .foregroundStyle(.secondary)
      .padding(16)
      .frame(maxWidth: .infinity)
      .glassEffect(.regular, in: .rect(cornerRadius: 18))
  }

  private func bytes(_ count: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
  }
}

private struct UpdateButtons: View {
  let model: UpdateModel

  var body: some View {
    GlassEffectContainer(spacing: 12) {
      HStack(spacing: 12) {
        if let skip = model.onSkip {
          Button("Skip This Version", action: skip)
            .buttonStyle(.glass)
        }
        Spacer(minLength: 0)
        if let cancel = model.onCancel {
          Button("Cancel", action: cancel)
            .buttonStyle(.glass)
            .keyboardShortcut(.cancelAction)
        }
        if let later = model.onLater {
          Button("Remind Me Later", action: later)
            .buttonStyle(.glass)
            .keyboardShortcut(.cancelAction)
        }
        if let retry = model.onRetryQuit {
          Button("Quit and Relaunch", action: retry)
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
        }
        if let install = model.onInstall {
          Button(
            model.phase == .ready || model.update?.readyToInstall == true
              ? "Install and Relaunch" : "Install Update",
            action: install
          )
          .buttonStyle(.glassProminent)
          .keyboardShortcut(.defaultAction)
        }
        if let acknowledge = model.onAcknowledge {
          Button("Close", action: acknowledge)
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
        }
      }
      .controlSize(.large)
      .pointerStyle(.link)
    }
  }
}
