import AppKit

// A click owns its original display, source process and any local tracking menu.
// Do not retarget it to another screen or a relaunched app after a suspension.
@MainActor final class MenuClick {
  let entry: Extra
  let overflow: MenuOverflow?
  let source: NSRunningApplication?
  let display: CGDirectDisplayID
  let bounds: CGRect
  let anchor: CGPoint?
  let presenter = AnchoredMenu()
  private var task: Task<Void, Never>?
  private(set) var sourceBar: (id: CGDirectDisplayID, bounds: CGRect)?

  // Local AX menus may be presented at the island. A native popup belongs
  // to the source display, including when it appears after a delay.
  var popupAnchor: CGPoint? {
    if let sourceBar, sourceBar.id != display { return nil }
    return anchor
  }

  init?(_ entry: Extra, screen: NSScreen, anchor: CGPoint?, overflow: MenuOverflow? = nil) {
    guard let display = screen.displayID else { return nil }
    self.entry = entry
    self.overflow = overflow
    self.source = entry.app
    self.display = display
    self.bounds = CGDisplayBounds(display)
    self.anchor = anchor
  }

  var isCurrent: Bool {
    guard !Task.isCancelled, task?.isCancelled == false, source?.isTerminated != true,
      source == entry.app, NSScreen.screens.contains(where: { $0.displayID == display && $0.displayBounds == bounds })
    else { return false }
    guard let sourceBar else { return true }
    return NSScreen.screens.contains { $0.displayID == sourceBar.id && $0.displayBounds == sourceBar.bounds }
  }

  // AXExtrasMenuBar can follow the active display while the nonactivating
  // island stays on another. Pin the source separately from the local anchor.
  func bindSourceBar(for frame: CGRect) -> CGRect? {
    guard sourceBar == nil, !entry.hasKnownSiblings, !bounds.contains(frame),
      let screen = NSScreen.screens.filter({ screen in
        guard let display = screen.displayBounds else { return false }
        return display.contains(frame) && frame.minY - display.minY < 40
      }).onlyElement, let id = screen.displayID, let rect = screen.displayBounds
    else { return nil }
    sourceBar = (id, rect)
    return rect
  }

  func cancel() {
    task?.cancel()
    presenter.cancel()
  }

  func start(in owner: Launcher) {
    task = Task {
      var recovered = false
      defer {
        task = nil
        owner.menuAction = nil
        owner.endInteraction(.menu) {
          if recovered && !Task.isCancelled { owner.snapshots.storeRecovered(entry) }
        }
        if overflow == nil, !Task.isCancelled, owner.hiding.policy?.hidden.contains(entry.bundle) == false, MenuSnapshot.eligible(entry) {
          owner.snapshots.schedule()
        }
      }
      guard isCurrent else { return }
      if owner.hiding.policy != nil, entry.managed == true, AXIsProcessTrusted(), let source,
        Extra.items(source.processIdentifier).isEmpty {
        recovered = await owner.recoverMenuItem(entry)
      }
      guard isCurrent else { return }
      if let message = await open(in: owner), isCurrent {
        owner.notify((entry.target?.displayName ?? entry.name) + " · " + message)
      }
    }
  }

  private func open(in owner: Launcher) async -> String? {
    guard AXIsProcessTrusted() else { return localized("需要辅助功能权限") }
    if let overflow {
      guard overflow.display.id == display, overflow.display.frame == bounds,
        source?.processIdentifier == overflow.pid, owner.hidingIssue == nil else { return localized("无法确认目标，已跳过") }
      let current = await MenuOverflow.scan(on: overflow.display, excluding: owner.overflowExclusions)
      guard isCurrent, current.contains(overflow), owner.hidingIssue == nil,
        !owner.overflowExclusions.contains(entry.bundle) else { return localized("无法确认目标，已跳过") }
      return await MenuBridge.open(self, live: owner.live)
    }
    var revealed: AXUIElement?
    if let legacy = owner.hiding.spacer, entry.managed == true, let source {
      let click = legacy.prepareClick(entry, anchor: anchor, live: owner.live, presenter: presenter)
      if click.handled { return click.error }
      if let bar = legacy.revealedBar {
        sourceBar = (bar.id, bar.frame)
      }
      let ready = await MenuBridge.waitUntil {
        guard let node = entry.resolve(pid: source.processIdentifier, in: sourceBar?.bounds ?? bounds)
        else { return false }
        if sourceBar == nil { return true }
        guard let rect = MenuBridge.frame(node), legacy.revealedItem(source.processIdentifier, at: rect)
        else { return false }
        revealed = node
        return true
      }
      guard isCurrent, ready || sourceBar == nil else {
        owner.releaseMenu()
        owner.refreshPolicy()
        return nil
      }
    }
    let result = await MenuBridge.open(self, live: owner.live, revealed: revealed)
    if let legacy = owner.hiding.spacer, !(await legacy.finishClick()), legacy.active {
      // Quitting from a popover removes its status window before we can fold it.
      if Task.isCancelled || owner.needsPolicyRefresh || entry.app == nil || sourceBar != nil {
        owner.releaseMenu()
        owner.refreshPolicy()
      } else {
        owner.stopLegacyHiding()
      }
    }
    return result
  }
}

extension Launcher {
  func openOriginal(_ sender: IslandButton) { present(sender, anchored: false) }

  @objc func open(_ sender: IslandButton) { present(sender, anchored: true) }

  private func present(_ sender: IslandButton, anchored: Bool) {
    guard !busy, buttons.contains(sender), let screen = panel.screen else { return }
    if hiding.spacer != nil && updatingPolicy { notify(localized("正在整理菜单栏，请稍后再试")); return }
    let rect = panel.convertToScreen(sender.convert(sender.bounds, to: nil))
    let anchor = anchored ? CGPoint(x: rect.midX, y: panel.frame.minY - 2) : nil
    guard let click = MenuClick(sender.entry, screen: screen, anchor: anchor, overflow: sender.overflow) else { return }
    beginInteraction(.menu)
    menuAction = click
    if !anchored && !pinned { expand(false) }
    click.start(in: self)
  }
}
