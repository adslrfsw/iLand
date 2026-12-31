import AppKit

// Ignore work-area changes caused by the Dock or menu bar. Releasing and
// reapplying the hiding policy on those notifications can form a feedback loop.
struct MenuDisplay: Equatable {
  let id: CGDirectDisplayID
  let frame: CGRect // Global Core Graphics coordinates, including displays left of or above primary.
  let scale: CGFloat

  @MainActor static var current: [Self] {
    NSScreen.screens.compactMap { screen in
      guard let id = screen.displayID else { return nil }
      return Self(id: id, frame: CGDisplayBounds(id), scale: screen.backingScaleFactor)
    }
  }
}

@MainActor final class MenuRecovery: NSObject {
  enum Block: Sendable {
    case stopped, records, access, noDisplay, settling, unavailable

    @MainActor var title: String {
      switch self {
      case .stopped: localized("收纳已停止")
      case .records: localized("收纳记录异常，已停止写入。请检查文件后重启 iLand。")
      case .access: localized("辅助功能未授权，已暂停隐藏")
      case .noDisplay: localized("没有可用显示器，已暂停隐藏")
      case .settling: localized("正在重新定位菜单栏")
      case .unavailable: localized("此系统的隐藏接口不可用")
      }
    }
  }

  private unowned let owner: Launcher
  private var observation: NSKeyValueObservation?
  private var onApplicationsChanged: (([String: Set<pid_t>]) -> Void)?
  private var processes = [String: Set<pid_t>]() {
    didSet { onApplicationsChanged?(processes) }
  }
  private var starting = [String: Task<Void, Error>]()
  private var settling: Task<Void, Error>?
  private var displays = MenuDisplay.current
  private var preferredDisplay: CGDirectDisplayID?
  private(set) var trusted = AXIsProcessTrusted()
  private(set) var generation = 0
  private var stopped = false

  init(_ owner: Launcher) { self.owner = owner }

  var issue: String? { block?.title }

  var block: Block? {
    if stopped { return .stopped }
    if owner.collection.blocked { return .records }
    if !trusted { return .access }
    if displays.isEmpty { return .noDisplay }
    if settling != nil { return .settling }
    if owner.hiding.policy?.available == false { return .unavailable }
    return nil
  }

  func start() {
    NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged),
      name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    if owner.hiding.spacer != nil {
      NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged),
        name: NSWorkspace.didWakeNotification, object: nil)
    }
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(appearanceChanged),
      name: .init("AppleInterfaceThemeChangedNotification"), object: nil)
    checkAccess()
    owner.refreshPolicy(warm: true)
    if owner.collection.blocked { owner.notify(Block.records.title) }
    else if let reason = owner.safety.reason { owner.notify(reason) }
    else if !trusted { explainAccess() }
  }

  func stop() {
    stopped = true
    observation = nil
    onApplicationsChanged = nil
    DistributedNotificationCenter.default().removeObserver(self)
    owner.menuReadings?.cancel()
    NotificationCenter.default.removeObserver(self)
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    settling?.cancel()
    settling = nil
    stopHiding()
  }

  private func stopHiding() {
    cancelInteraction()
    owner.commandDrag.uninstall()
    owner.releaseMenu()
  }

  // Keep an interrupted drag, pending AX action or policy reply from committing
  // even if permission or the original display returns before it finishes.
  func cancelInteraction() {
    generation &+= 1
    owner.clearOverflow()
    owner.snapshots.cancel(clear: true)
    owner.needsPolicyRefresh = false
    owner.menuAction?.cancel()
    owner.commandDrag.reset()
    owner.cancelAdd()
    for task in starting.values { task.cancel() }
    starting.removeAll()
  }

  private func explainAccess() {
    if owner.entries.contains(where: { $0.managed == true }) {
      owner.notify(localized("收纳已暂停，请在辅助功能中允许 iLand"))
    }
  }

  func checkAccess() {
    guard !stopped else { return }
    updateAccess(AXIsProcessTrusted())
    owner.snapshots.checkAccess()
    if trusted && !owner.commandDrag.enabled {
      owner.commandDrag.install(on: owner)
      if owner.commandDrag.enabled { owner.layoutIcons() }
    }
    owner.guide?.syncAccess()
    guard let legacy = owner.hiding.spacer, !owner.busy, !owner.updatingPolicy else { return }
    if owner.needsPolicyRefresh {
      owner.refreshPolicy()
    } else if legacy.active && !legacy.verified(owner.managedPIDs, followMove: true) {
      // Focus can move the active menu bar without changing screen parameters.
      if followsActiveBar { settleDisplays() } else { owner.refreshPolicy() }
    }
  }

  func updateAccess(_ authorized: Bool) {
    guard trusted != authorized else { return }
    trusted = authorized
    if !trusted {
      owner.menuReadings?.cancel()
      owner.menuReadings = nil
      for button in owner.buttons { button.reading = nil }
      stopHiding()
      owner.layoutIcons()
      explainAccess()
    } else {
      owner.refreshPolicy()
    }
    owner.guide?.syncAccess()
    owner.settings.refresh()
  }

  // A backend can detect a revoked permission or a disconnected monitor
  // before the next tick or AppKit notification. Treat it as a temporary stop.
  func recheckEnvironment() {
    guard !stopped else { return }
    if !AXIsProcessTrusted() { updateAccess(false) }
    updateDisplays(MenuDisplay.current)
  }

  func selectDisplay(_ screen: NSScreen) {
    if let click = owner.menuAction, click.display != screen.displayID || click.bounds != screen.displayBounds {
      click.cancel()
    }
    owner.snapshots.cancel(clear: true)
    owner.clearOverflow()
    preferredDisplay = screen.displayID
    if followsActiveBar, owner.panel.screen?.displayID != preferredDisplay,
      owner.commandDrag.dragging || owner.adding || owner.updatingPolicy {
      settleDisplays()
      return
    }
    owner.finishDisplayChange()
    owner.attach(to: screen)
    owner.snapshots.schedule()
  }

  @objc private func appearanceChanged() { owner.snapshots.schedule() }

  private var followsActiveBar: Bool {
    displays.count > 1 && owner.hiding.spacer != nil
  }

  @objc func spaceChanged() {
    if !stopped, followsActiveBar, let legacy = owner.hiding.spacer,
      owner.busy || owner.updatingPolicy || (legacy.active && !legacy.verified(owner.managedPIDs, followMove: true)) {
      settleDisplays()
      return
    }
    screensChanged()
  }

  @objc private func screensChanged() {
    let next = MenuDisplay.current
    if displays != next { updateDisplays(next); return }
    // A change to the available work area alone must not trigger a policy loop.
    guard !stopped, settling == nil, let screen = owner.panel.screen,
      screen.islandHeight != owner.geometry.compact.height else { return }
    owner.attach(to: screen)
  }

  func updateDisplays(_ next: [MenuDisplay]) {
    guard displays != next, !stopped else { return }
    displays = next
    settleDisplays()
  }

  private func settleDisplays() {
    settling?.cancel()
    cancelInteraction()
    owner.releaseMenu()
    owner.finishDisplayChange()
    settling = Task { [weak self] in
      try await Task.sleep(for: .milliseconds(350))
      guard let self else { return }
      settling = nil
      owner.settings.fitToDisplays()
      let screens = NSScreen.screens
      if let screen = screens.first(where: { $0.displayID == preferredDisplay })
        ?? screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? screens.first {
        owner.attach(to: screen)
      }
      owner.refreshPolicy(warm: true)
      owner.snapshots.schedule()
    }
    owner.settings.refresh()
  }

  // The ordinary launch notification can miss accessory apps. Compare PIDs
  // even when a fast restart never changes the set of visible bundle IDs.
  private static func running() -> [String: Set<pid_t>] {
    var result = [String: Set<pid_t>]()
    for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
      if let id = app.bundleIdentifier { result[id, default: []].insert(app.processIdentifier) }
    }
    return result
  }

  func observeApplications(onChange: (([String: Set<pid_t>]) -> Void)? = nil) {
    onApplicationsChanged = onChange
    observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
      Task { @MainActor [weak self] in self?.applicationsChanged(Self.running()) }
    }
    processes = Self.running()
  }

  // A fresh isTerminated query can synchronously contact LaunchServices for
  // every app. The row and the hiding policy must use the same observed PIDs.
  func runningBundles() -> Set<String> {
    Set((observation == nil ? Self.running() : processes).keys)
  }

  func applicationsChanged(_ next: [String: Set<pid_t>]) {
    guard !stopped, next != processes else { return }
    let previous = processes
    processes = next
    if let click = owner.menuAction, let source = click.source,
      next[click.entry.bundle]?.contains(source.processIdentifier) != true || click.entry.app != source {
      click.cancel()
    }
    owner.syncRunningApps()
    if next.contains(where: { !$0.key.hasPrefix("com.apple.") && previous[$0.key] != $0.value }) {
      owner.snapshots.schedule(after: .milliseconds(950))
    }
    guard owner.hidingIssue == nil else { return }
    let managed = Set(owner.entries.filter { $0.managed == true }.map(\.bundle))
    guard !managed.isEmpty else { return }
    let changed = managed.filter { previous[$0] != next[$0] }
    for id in changed {
      starting.removeValue(forKey: id)?.cancel()
      if let pids = next[id], !pids.isEmpty { waitForItem(id, pids: pids) }
    }
    // The modern API takes an allowlist. Include new, unrelated apps too.
    if !changed.isEmpty {
      owner.refreshPolicy()
    } else if owner.hiding.policy != nil && next.keys.contains(where: { previous[$0] == nil }) {
      owner.refreshPolicy(allowNewAppsOnly: true)
    }
  }

  func isStarting(_ bundle: String) -> Bool { starting[bundle] != nil }

  // Leave only the relaunched bundle unrestricted until its status item exists.
  // Bound the wait so an item folded by macOS still gets the normal AX fallback.
  private func waitForItem(_ id: String, pids: Set<pid_t>) {
    starting[id] = Task { [weak self] in
      for delay in [120, 240, 480, 960, 1600, 2400] {
        try await Task.sleep(for: .milliseconds(delay))
        guard let self, let entry = owner.entries.first(where: { $0.managed == true && $0.bundle == id }),
          owner.hidingIssue == nil else { break }
        guard let pid = entry.app?.processIdentifier else {
          if pids.count == 1 { break }
          continue
        }
        guard pids.contains(pid) else { break }
        if !Extra.items(pid).isEmpty && owner.hiding.policy?.supported(entry) != false { break }
      }
      guard !Task.isCancelled, let self else { return }
      if let entry = owner.entries.first(where: { $0.bundle == id }), MenuSnapshot.eligible(entry) {
        await owner.snapshots.refresh(settle: true)
        guard !Task.isCancelled else { return }
      }
      starting[id] = nil
      owner.refreshPolicy()
    }
  }
}
