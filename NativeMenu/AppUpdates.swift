import AppKit
import Combine
#if canImport(Sparkle)
import Sparkle
#endif

// Only the signed bundle selects the channel. In particular, a development
// build must never pick up a public feed left in the user's preferences.
struct UpdateFeed {
  enum Channel: String { case local, stable, beta }
  let channel: Channel
  let url: URL

  init?(_ info: [String: Any]) {
    guard let name = info["iLandUpdateChannel"] as? String, let channel = Channel(rawValue: name),
      let address = info["SUFeedURL"] as? String, let url = URL(string: address),
      let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
      url.query == nil, url.fragment == nil, url.lastPathComponent == "appcast.xml"
    else { return nil }
    if channel == .local {
      guard url.scheme == "http", host == "127.0.0.1", url.port != nil else { return nil }
    } else {
      guard url.scheme == "https", url.deletingLastPathComponent().lastPathComponent == name else { return nil }
    }
    self.channel = channel
    self.url = url
  }

  func accepts(_ download: URL?) -> Bool {
    guard let download, download.pathExtension == "dmg", download.query == nil, download.fragment == nil else {
      return false
    }
    return download.deletingLastPathComponent() == url.deletingLastPathComponent()
  }
}

@MainActor final class AppUpdates: NSObject, ObservableObject {
  let feed = UpdateFeed(Bundle.main.infoDictionary ?? [:])
  @Published private(set) var failedToStart = false
  @Published private(set) var canCheck = false
  @Published private(set) var automaticChecks = false
  @Published private(set) var automaticInstall = false
  @Published private(set) var lastCheck: Date?
  @Published private(set) var reminder: String? {
    didSet { onReminder?(reminder != nil) }
  }
  var onReminder: ((Bool) -> Void)?

  #if canImport(Sparkle)
  private var controller: SPUStandardUpdaterController?

  func start() {
    guard controller == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
    guard feed != nil else { failedToStart = true; return }
    let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self,
                                                  userDriverDelegate: self)
    let updater = controller.updater
    do { try updater.start() }
    catch { failedToStart = true; return }
    self.controller = controller
    updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticChecks)
    updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$automaticInstall)
    updater.publisher(for: \.lastUpdateCheckDate).assign(to: &$lastCheck)
  }

  func check() {
    if canCheck { controller?.checkForUpdates(nil) }
  }

  func setAutomaticChecks(_ value: Bool) { controller?.updater.automaticallyChecksForUpdates = value }
  func setAutomaticInstall(_ value: Bool) { controller?.updater.automaticallyDownloadsUpdates = value }
  #else
  // The unpackaged demo, compatibility probes and ad-hoc builds have no feed.
  func start() {}
  func check() {}
  func setAutomaticChecks(_ value: Bool) {}
  func setAutomaticInstall(_ value: Bool) {}
  #endif
}

#if canImport(Sparkle)
extension AppUpdates: SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
  func feedURLString(for updater: SPUUpdater) -> String? { feed?.url.absoluteString }

  func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
               updateCheck: SPUUpdateCheck) throws {
    guard feed?.accepts(item.fileURL) == true else { throw URLError(.unsupportedURL) }
  }

  // A scheduled check only marks the gear. A click in About brings Sparkle's
  // pending release notes and installer to the foreground, even at login.
  var supportsGentleScheduledUpdateReminders: Bool { true }

  func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                            andInImmediateFocus immediateFocus: Bool) -> Bool {
    false
  }

  func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                state: SPUUserUpdateState) {
    if !handleShowingUpdate {
      let version = update.displayVersionString
      reminder = version == Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        ? "\(version) (\(update.versionString))" : version
    }
  }

  func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { reminder = nil }
  func standardUserDriverWillFinishUpdateSession() { reminder = nil }
}
#endif
