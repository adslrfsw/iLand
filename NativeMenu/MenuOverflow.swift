import AppKit

// A temporary shortcut belongs to a live element on one display. It must never
// enter the saved list, a hiding policy, or the drag-and-drop ordering.
struct MenuOverflow: Equatable {
  let entry: Extra
  let pid: pid_t
  let display: MenuDisplay
  let node: AXUIElement
  let window: CGWindowID?

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.pid == rhs.pid && lhs.display == rhs.display && lhs.window == rhs.window &&
      lhs.entry.sameItem(as: rhs.entry) && CFEqual(lhs.node, rhs.node)
  }

  // A spacer parks items outside the display. Natural overflow still occupies
  // a regular slot in the menu row but the window server stops drawing it.
  static func slots(in row: StatusRow, on display: MenuDisplay) -> StatusRow {
    let local = row.items.filter { StatusLayout.display(of: $0.frame, in: [display]) == display }
    guard local.contains(where: { $0.visible }) else { return StatusRow(items: []) }
    return StatusRow(items: local.filter { item in
      !item.visible && item.pid > 0 && item.frame.width < display.frame.width &&
        !row.items.contains { other in
          guard other.id != item.id, abs(other.frame.minY - item.frame.minY) <= 1 else { return false }
          if other.frame.width >= display.frame.width && item.frame.maxX <= other.frame.minX + 1 { return true }
          return other.frame.contains(CGPoint(x: item.frame.midX, y: item.frame.midY))
        }
    })
  }

  private static func source(_ pid: pid_t, excluding: Set<String>) -> Extra? {
    guard pid > 0, pid != getpid(), let app = NSRunningApplication(processIdentifier: pid),
      let bundle = app.bundleIdentifier, !bundle.hasPrefix("com.apple."), !excluding.contains(bundle),
      !app.isTerminated else { return nil }
    let entry = Extra(bundle: bundle, name: app.localizedName ?? bundle, key: nil, value: "", builtin: nil)
    return entry.app == app ? entry : nil
  }

  private static func legacy(on display: MenuDisplay, excluding: Set<String>) -> [Self] {
    let row = slots(in: StatusRow.read(on: [display]), on: display)
    guard !row.items.isEmpty else { return [] }
    let host = StatusRow.hostPID
    var matches = [CGWindowID: [Self]]()
    for app in NSWorkspace.shared.runningApplications {
      if Task.isCancelled { return [] }
      let pid = app.processIdentifier
      guard row.items.contains(where: { $0.pid == pid || $0.pid == host }),
        let bundle = app.bundleIdentifier, pid != getpid(), !bundle.hasPrefix("com.apple."), !excluding.contains(bundle),
        let node = Extra.items(pid).onlyElement, MenuBridge.owner(of: node) == pid,
        let frame = MenuBridge.frame(node), let slot = row.item(at: frame),
        slot.pid == pid || slot.pid == host, let entry = source(pid, excluding: excluding) else { continue }
      matches[slot.id, default: []].append(Self(entry: entry, pid: pid, display: display, node: node, window: slot.id))
    }
    return row.items.sorted { $0.frame.minX < $1.frame.minX }.compactMap { matches[$0.id]?.onlyElement }
  }

  // The folded buttons can share a frame and disappear from the application's
  // AXExtrasMenuBar. MenuBarAgent's window still exposes their real AX owners.
  private static func system(on display: MenuDisplay, excluding: Set<String>) -> [Self] {
    let bounds = display.frame
    guard let agent = MenuBridge.menuBarAgent, let (toggle, expanded) = MenuBridge.arrow(bounds),
      !expanded, let arrow = MenuBridge.frame(toggle) else { return [] }
    let app = AXUIElementCreateApplication(agent.processIdentifier)
    AXUIElementSetMessagingTimeout(app, 0.15)
    guard let windows = MenuBridge.attr(app, "AXWindows") as? [AXUIElement] else { return [] }
    for window in windows {
      guard let frame = MenuBridge.frame(window), frame.contains(arrow) else { continue }
      let children = MenuBridge.children(window)
      guard children.contains(where: { CFEqual($0, toggle) }) else { continue }
      var results = [Self]()
      for group in children {
        if Task.isCancelled { return [] }
        guard let slot = MenuBridge.frame(group), folded(slot, behind: arrow, in: bounds),
          MenuBridge.attr(group, "AXRole") as? String == "AXGroup",
          let node = MenuBridge.children(group).onlyElement,
          MenuBridge.attr(node, "AXRole") as? String == "AXButton",
          let pid = MenuBridge.owner(of: node), let entry = source(pid, excluding: excluding)
        else { continue }
        results.append(Self(entry: entry, pid: pid, display: display, node: node, window: nil))
      }
      return results.filter { item in results.count(where: { $0.pid == item.pid }) == 1 }
    }
    return []
  }

  static func folded(_ slot: CGRect, behind arrow: CGRect, in bounds: CGRect) -> Bool {
    bounds.contains(slot) && slot.minY - bounds.minY <= 1 && slot.contains(CGPoint(x: slot.midX, y: arrow.midY))
      && slot.maxX <= arrow.maxX + 1
  }

  @concurrent static func scan(on display: MenuDisplay, excluding: Set<String>) async -> sending [Self] {
    guard !Task.isCancelled, AXIsProcessTrusted() else { return [] }
    if #available(macOS 27, *) { return system(on: display, excluding: excluding) }
    return legacy(on: display, excluding: excluding)
  }
}

extension Launcher {
  var overflowExclusions: Set<String> {
    Set(entries.map(\.bundle)).union(hiding.policy?.hidden ?? [])
  }

  func refreshOverflow() {
    guard expanded, showsIcons, panel.isVisible, hidingIssue == nil else { clearOverflow(); return }
    guard overflowTask == nil, status.isHidden, !busy, !updatingPolicy,
      !commandDrag.dragging, let id = panel.screen?.displayID,
      let display = MenuDisplay.current.first(where: { $0.id == id }) else { return }
    let excluded = overflowExclusions
    overflowTask = Task { [weak self] in
      let items = await MenuOverflow.scan(on: display, excluding: excluded)
      guard !Task.isCancelled, let self else { return }
      defer { if !Task.isCancelled { overflowTask = nil } }
      guard await MenuBridge.waitUntil({ !motion.isAnimating }), !busy, !updatingPolicy,
        expanded, showsIcons, panel.isVisible, status.isHidden, hidingIssue == nil, !commandDrag.dragging,
        panel.screen?.displayID == id, MenuDisplay.current.contains(display),
        overflowExclusions == excluded, NSEvent.pressedMouseButtons == 0 else { return }
      showOverflow(items)
    }
  }

  func clearOverflow() {
    overflowTask?.cancel()
    overflowTask = nil
    if buttons.last?.overflow != nil { showOverflow([]) }
  }
}
