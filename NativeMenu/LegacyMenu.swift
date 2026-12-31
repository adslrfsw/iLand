import AppKit

// On macOS 14–26 a separator pushes *every* item to its left out of view.
// Match only the user's AX selections, using window geometry, never titles or images.
struct StatusRow {
  struct Item: Equatable {
    let id: CGWindowID
    let frame: CGRect
    let visible: Bool
    var pid: pid_t = 0

    // TextInputMenuAgent can reserve a window at (0, 0) even on an inactive
    // display. A parked icon or an unknown owner still participates in checks.
    func isInputPlaceholder(owner: @autoclosure () -> String?) -> Bool {
      !visible && frame.origin == .zero && owner() == "com.apple.TextInputMenuAgent"
    }
  }

  let items: [Item]

  // On Tahoe the AX hit and the window owner can both be Control Center.
  static var hostPID: pid_t? {
    guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26 else { return nil }
    return NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter")
      .onlyElement?.processIdentifier
  }

  static func read(on displays: [MenuDisplay], dragging source: CGWindowID? = nil) -> StatusRow {
    let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
    let layer = Int(CGWindowLevelForKey(.statusWindow))
    return StatusRow(items: windows.compactMap { window in
      guard window[kCGWindowLayer as String] as? Int == layer,
        let id = window[kCGWindowNumber as String] as? CGWindowID,
        let rect = window[kCGWindowBounds as String] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: rect), !frame.isEmpty,
        // During a drag the lifted window can follow the pointer below the row.
        (id == source || displays.contains { abs(frame.minY - $0.frame.minY) <= 1 }), (16...80).contains(frame.height)
      else { return nil }
      let item = Item(id: id, frame: frame, visible: window[kCGWindowIsOnscreen as String] as? Bool == true,
                      pid: window[kCGWindowOwnerPID as String] as? pid_t ?? 0)
      if item.isInputPlaceholder(owner: NSRunningApplication(processIdentifier: item.pid)?.bundleIdentifier) {
        return nil
      }
      return item
    })
  }

  subscript(_ id: CGWindowID) -> Item? { items.first { $0.id == id } }

  func item(at rect: CGRect) -> Item? {
    // AX omits some horizontal padding. The AX and window centers should coincide.
    return items.filter {
      abs($0.frame.midX - rect.midX) <= 3 && $0.frame.insetBy(dx: -1, dy: -1).contains(rect)
    }.onlyElement
  }

  func hostedSlot(at point: CGPoint, on display: MenuDisplay, host: pid_t) -> Item? {
    guard let slot = items.filter({ $0.visible && $0.frame.contains(point) }).onlyElement,
      slot.pid == host, StatusLayout.display(of: slot.frame, in: [display]) == display else { return nil }
    return slot
  }

  func left(of divider: CGWindowID) -> Set<CGWindowID>? {
    guard let edge = self[divider]?.frame else { return nil }
    var ids: Set<CGWindowID> = []
    for item in items where item.id != divider {
      if item.frame.maxX <= edge.minX + 1 { ids.insert(item.id) }
      else if item.frame.minX < edge.maxX - 1 { return nil } // Still animating.
    }
    return ids
  }

  func folded(_ selected: Set<CGWindowID>, behind divider: CGWindowID) -> Bool {
    guard !selected.isEmpty, left(of: divider) == selected else { return false }
    return items.allSatisfy { !selected.contains($0.id) || (!$0.visible && $0.frame.maxX <= 0) }
  }
}

@MainActor final class LegacyMenu {
  static let eventTag: Int64 = 0x694C414E4401
  private var spacer: NSStatusItem?
  private var layout: StatusLayout?
  private var reservation: StatusRow.Reservation?
  private var generation = 0

  private func row(on displays: [MenuDisplay], dragging source: CGWindowID? = nil) -> StatusRow {
    let snapshot = StatusRow.read(on: displays, dragging: source)
    guard let reservation else { return snapshot }
    // A changed reservation invalidates the whole move, including a pending fold.
    return reservation.remaining(in: snapshot) ?? StatusRow(items: [])
  }
  weak var overlay: NSPanel?
  private var revealing = false

  var active: Bool { spacer != nil }

  var guidance: String {
    if NSScreen.screens.count > 1 {
      return localized("多屏收纳（实验）共用一份列表，请从灵动岛所在屏幕拖入。图标顺序可能改变，打开部分弹窗时原图标会短暂出现。")
    }
    return localized("兼容收纳（实验）会调整菜单栏顺序。打开部分弹窗时，原图标会短暂出现。")
  }

  func release() {
    generation &+= 1
    if let spacer { NSStatusBar.system.removeStatusItem(spacer) }
    spacer = nil
    layout = nil
    reservation = nil
    revealing = false
  }

  func verified(_ pids: Set<pid_t>, followMove: Bool = false) -> Bool {
    guard let layout, !revealing, pids == Set(layout.source.selected.keys),
      layout.displays == MenuDisplay.current else { return false }
    let snapshot = row(on: layout.displays)
    if layout.folded(in: snapshot) { return true }
    guard followMove, let moved = layout.followingMove(in: snapshot) else { return false }
    self.layout = moved
    return true
  }

  private func frame(_ item: NSStatusItem) -> CGRect? {
    guard let rect = item.button?.window?.frame, let screen = NSScreen.screens.first else { return nil }
    return CGRect(x: rect.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
  }

  private func valid(_ item: NSStatusItem, on displays: [MenuDisplay]) -> Bool {
    spacer === item && !Task.isCancelled && AXIsProcessTrusted()
      && NSScreen.screens.count == displays.count && displays == MenuDisplay.current
  }

  private static func hitMatches(_ point: CGPoint, app: NSRunningApplication) -> Bool {
    guard let pid = MenuBridge.hit(at: point)?.pid else { return false }
    return pid == app.processIdentifier || pid == StatusRow.hostPID
  }

  // A saved selection is never enough to authorize a drag. Require the live AX
  // hit and a unique status window immediately before the mouse-down.
  private func move(_ source: StatusRow.Item, entry: Extra, beside edge: StatusRow.Item,
                    spacer item: NSStatusItem, layout: StatusLayout) async -> Bool {
    guard valid(item, on: layout.displays), source.visible, NSEvent.pressedMouseButtons == 0,
      let app = entry.app else { return false }
    let point = CGPoint(x: source.frame.midX, y: source.frame.midY)
    // On a narrow screen the just-expanded island can cover the original
    // icon. Uncover it for the native move, then check the real AX hit again.
    let cover = overlay.flatMap { panel in
      panel.isVisible && panel.frame.contains(point.appKitPosition)
        && MenuBridge.hit(at: point)?.pid == getpid() ? panel : nil
    }
    let animation = cover?.animationBehavior
    cover?.animationBehavior = .none
    cover?.orderOut(nil)
    defer {
      if let cover, let animation {
        cover.orderFrontRegardless()
        cover.animationBehavior = animation
      }
    }
    if cover != nil {
      guard await MenuBridge.waitUntil({
        valid(item, on: layout.displays) && Self.hitMatches(point, app: app)
      }) else { return false }
    }
    guard valid(item, on: layout.displays), NSEvent.pressedMouseButtons == 0, entry.app == app,
      Extra.pick(point, in: app)?.entry.sameItem(as: entry) == true,
      Self.hitMatches(point, app: app),
      let field = CGEventField(rawValue: 0x33),
      let events = CGEventSource(stateID: .privateState),
      let down = CGEvent(mouseEventSource: events, mouseType: .leftMouseDown,
        mouseCursorPosition: point, mouseButton: .left),
      let up = CGEvent(mouseEventSource: events, mouseType: .leftMouseUp,
        mouseCursorPosition: point, mouseButton: .left)
    else { return false }
    for (event, target) in [(down, source), (up, edge)] {
      event.flags = event === down ? .maskCommand : []
      event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
      // The window routing field is private. Both the real start point and
      // the window ID identify the same icon if the OS ignores the field.
      for key in [field, .mouseEventWindowUnderMousePointer,
                  .mouseEventWindowUnderMousePointerThatCanHandleThisEvent] {
        event.setIntegerValueField(key, value: Int64(target.id))
      }
    }
    let before = row(on: layout.displays)
    guard valid(item, on: layout.displays), let prior = layout.left(in: before),
      let pid = layout.source.selected.first(where: { $0.value == source.id })?.key,
      !prior.contains(pid), app.processIdentifier == pid,
      before.item(at: source.frame) == source, before.item(at: edge.frame) == edge,
      let drag = down.copy() else { return false }
    drag.type = .leftMouseDragged
    // At a shared boundary the centre must cross our divider for the
    // system to insert a new slot. Release only after our divider moves.
    let delta: CGFloat = reservation == nil ? 1 : -source.frame.width / 2
    drag.location = CGPoint(x: edge.frame.minX + delta, y: edge.frame.midY)
    down.post(tap: .cgSessionEventTap)
    // Keep the pointer on the menu bar. If the bar disappears mid-gesture,
    // finish back at the source rather than targeting a stale window.
    try? await Task.sleep(for: .milliseconds(35))
    var destination: CGRect?
    if valid(item, on: layout.displays),
      layout.dragEdge(in: row(on: layout.displays, dragging: source.id), lifting: source.id) == edge.frame {
      drag.post(tap: .cgSessionEventTap)
      destination = await stableEdge(layout, source: source.id, from: edge.frame, spacer: item)
    }
    if let destination {
      up.location = CGPoint(x: destination.minX + 1, y: destination.midY)
    } else {
      for key in [field, .mouseEventWindowUnderMousePointer,
                  .mouseEventWindowUnderMousePointerThatCanHandleThisEvent] {
        up.setIntegerValueField(key, value: Int64(source.id))
      }
    }
    up.post(tap: .cgSessionEventTap)
    guard destination != nil else { return false }
    let expected = prior.union([pid])
    var landed: ContinuousClock.Instant?
    return await MenuBridge.waitUntil {
      guard valid(item, on: layout.displays), entry.app == app,
        layout.placed(pid, expecting: expected, in: row(on: layout.displays))
      else { landed = nil; return false }
      guard let landed else { landed = .now; return false }
      return ContinuousClock.now - landed >= .milliseconds(100)
    }
  }

  private func stableEdge(_ layout: StatusLayout, source: CGWindowID, from start: CGRect,
                          spacer: NSStatusItem) async -> CGRect? {
    var movement = StatusLayout.DividerMovement(from: start)
    while ContinuousClock.now < movement.deadline {
      try? await Task.sleep(for: .milliseconds(25))
      guard valid(spacer, on: layout.displays) else { return nil }
      let row = row(on: layout.displays, dragging: source)
      if let frame = movement.settled(layout.dragEdge(in: row, lifting: source)) { return frame }
    }
    return nil
  }

  // AppKit's status item and all AX targets must agree on one live menu bar.
  // NSScreen.main can refer to the focused app instead of the active bar.
  private func locate(_ targets: [(Extra, pid_t)], item: NSStatusItem, displays: [MenuDisplay],
                      origin: CGDirectDisplayID?) -> StatusLayout? {
    guard let rect = frame(item) else { return nil }
    let snapshot = row(on: displays)
    guard let edge = snapshot.item(at: rect),
      let display = StatusLayout.display(of: edge.frame, in: displays),
      origin == nil || origin == display.id else { return nil }
    var chosen = [pid_t: CGWindowID]()
    for (entry, pid) in targets {
      guard entry.app?.processIdentifier == pid, !entry.hasKnownSiblings,
        let node = Extra.items(pid).onlyElement, entry.matching([node]) != nil,
        let rect = MenuBridge.frame(node), display.frame.contains(rect),
        let window = snapshot.item(at: rect), window.id != edge.id
      else { return nil }
      chosen[pid] = window.id
    }
    let bar = StatusLayout.Bar(display: display, divider: edge.id, selected: chosen)
    guard let layout = StatusLayout(displays: displays, source: bar, snapshot: snapshot, spacerPID: getpid(),
      controlCenterPID: displays.count > 1 ? StatusRow.hostPID : nil),
      layout.left(in: snapshot) != nil else { return nil }
    return layout
  }

  private func settledLayout(_ targets: [(Extra, pid_t)], item: NSStatusItem, displays: [MenuDisplay],
                             origin: CGDirectDisplayID?) async -> StatusLayout? {
    // A new status item or a focus change can precede the WindowServer layout.
    var previous: StatusLayout?
    var previousFrame: CGRect?
    for _ in 0..<16 {
      guard valid(item, on: displays) else { return nil }
      let current = locate(targets, item: item, displays: displays, origin: origin)
      let bounds = frame(item)
      // A reserved position can still be animating even on one display.
      if let current, (displays.count == 1 && reservation == nil)
        || (current == previous && bounds == previousFrame) { return current }
      previous = current
      previousFrame = bounds
      try? await Task.sleep(for: .milliseconds(current == nil ? 180 : 90))
    }
    return nil
  }

  func apply(_ entries: [Extra], from origin: CGDirectDisplayID? = nil) async -> Bool {
    let targets = entries.compactMap { entry in entry.app.map { (entry, $0.processIdentifier) } }
    guard targets.count == entries.count else { release(); return false }
    let pids = Set(targets.map { $0.1 })
    if origin == nil && verified(pids, followMove: true) { return true }
    let previous = layout
    release()
    guard !targets.isEmpty else { return true }
    let displays = MenuDisplay.current
    guard pids.count == targets.count, !displays.isEmpty, displays.count == NSScreen.screens.count
    else { return false }
    // Do not mistake our outgoing divider for another app's hidden region.
    if let previous {
      let token = generation
      guard await MenuBridge.waitUntil({
        token != generation || previous.released(in: .read(on: displays))
      }), token == generation, displays == MenuDisplay.current, AXIsProcessTrusted() else { return false }
    }
    reservation = StatusRow.Reservation(in: .read(on: displays), displays: displays)
    let item = NSStatusBar.system.statusItem(withLength: 8)
    spacer = item
    item.button?.isEnabled = false
    if let reservation {
      // Ask AppKit to place our own divider immediately to the right of
      // the existing one. Only the verified window layout can authorize a move.
      let name = "iLandCollection"
      UserDefaults.standard.set(max(0, Int(reservation.offset) - 2), forKey: "NSStatusItem Preferred Position " + name)
      item.autosaveName = name
    }
    var committed = false
    defer { if !committed && spacer === item { release() } }
    guard let plan = await settledLayout(targets, item: item, displays: displays, origin: origin)
    else { return false }
    for (entry, pid) in targets {
      guard valid(item, on: displays), entry.app?.processIdentifier == pid else { return false }
      let snapshot = row(on: displays)
      guard let left = plan.left(in: snapshot),
        let id = plan.source.selected[pid], let source = snapshot[id],
        let edge = snapshot[plan.source.divider] else { return false }
      if left.contains(pid) { continue }
      guard await move(source, entry: entry, beside: edge, spacer: item, layout: plan) else { return false }
    }
    guard await fold(item, plan), targets.allSatisfy({ $0.0.app?.processIdentifier == $0.1 })
    else { return false }
    layout = plan
    committed = true
    return true
  }

  // A normal AXMenu can be presented locally without showing the other icons.
  // A custom popover needs an on-screen anchor before sending AXPress.
  func prepareClick(_ entry: Extra, anchor: CGPoint?, live: LiveItems, presenter: AnchoredMenu)
    -> (handled: Bool, error: String?) {
    guard let app = entry.app, let previous = layout, let id = previous.source.selected[app.processIdentifier],
      let item = spacer, !revealing else { return (false, nil) }
    let snapshot = row(on: previous.displays)
    guard valid(item, on: previous.displays),
      let current = previous.folded(in: snapshot) ? previous : previous.followingMove(in: snapshot)
    else { return (true, localized("正在重新定位菜单栏")) }
    layout = current
    if let anchor, let window = snapshot[id],
      let node = entry.resolve(pid: app.processIdentifier, in: window.frame.insetBy(dx: -1, dy: -1)),
      let menu = MenuBridge.menu(of: node) {
      if let local = presenter.build(menu) {
        if let target = entry.target { live.remember(target, app, menu) }
        return (true, presenter.show(local, at: anchor))
      }
    }
    revealing = true
    item.length = 8
    return (false, nil)
  }

  var revealedBar: MenuDisplay? {
    guard revealing, let layout, layout.displays.count > 1 else { return nil }
    return layout.source.display
  }

  func revealedItem(_ pid: pid_t, at rect: CGRect) -> Bool {
    guard revealing, let layout, let item = spacer, valid(item, on: layout.displays),
      let id = layout.source.selected[pid] else { return false }
    let snapshot = row(on: layout.displays)
    return snapshot.item(at: rect)?.id == id && snapshot[id]?.visible == true
  }

  func finishClick() async -> Bool {
    guard revealing, let item = spacer, let layout else { return true }
    revealing = false
    // A neighbour may have appeared since the previous fold. Capture a fresh
    // baseline without changing the source bar or accepting a new target.
    guard valid(item, on: layout.displays),
      let current = StatusLayout(displays: layout.displays, source: layout.source,
        snapshot: row(on: layout.displays), spacerPID: getpid(), controlCenterPID: StatusRow.hostPID),
      await fold(item, current) else { return false }
    self.layout = current
    return true
  }

  private func fold(_ item: NSStatusItem, _ layout: StatusLayout) async -> Bool {
    guard valid(item, on: layout.displays),
      layout.left(in: row(on: layout.displays)) == Set(layout.source.selected.keys) else { return false }
    item.length = 10_000
    var stable = 0
    let folded = await MenuBridge.waitUntil {
      guard valid(item, on: layout.displays) else { return false }
      let confirmed = layout.folded(in: row(on: layout.displays), committing: true)
      stable = confirmed ? stable + 1 : 0
      return stable >= (layout.displays.count == 1 ? 1 : 3)
    }
    return folded && valid(item, on: layout.displays)
  }
}
