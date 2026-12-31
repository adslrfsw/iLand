import AppKit

extension Collection {
  // An ambiguous match must never pick an arbitrary menu item or process.
  var onlyElement: Element? { count == 1 ? first : nil }
}

extension NSScreen {
  var displayID: CGDirectDisplayID? {
    deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID
  }

  var displayBounds: CGRect? {
    displayID.map(CGDisplayBounds)
  }
}

extension CGPoint {
  @MainActor var appKitPosition: CGPoint {
    CGPoint(x: x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - y)
  }
}

enum Target: String, CaseIterable {
  case docker = "Docker"
  case tailscale = "Tailscale"
  case ble = "BLEUnlock"
  case network = "网速"
  case cpu = "CPU"

  var id: String {
    switch self {
    case .docker: "com.electron.dockerdesktop"
    case .tailscale: "io.tailscale.ipn.macsys"
    case .ble: "jp.sone.BLEUnlock"
    case .network, .cpu: "eu.exelban.Stats"
    }
  }
  @MainActor var displayName: String { self == .network ? localized("网速") : rawValue }
  var stats: Bool { self == .network || self == .cpu }
  func matches(_ h: AXUIElement) -> Bool {
    let help = MenuBridge.attr(h, "AXHelp") as? String
    switch self {
    case .network: return help == "网络: 速度"
    case .cpu: return help == "CPU: 迷你"
    default: return true
    }
  }
}

enum MenuBridge {
  static func attr(_ n: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(n, key as CFString, &value) == .success else { return nil }
    return value
  }
  static func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
    guard let value = attr(node, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
  }
  static func owner(of node: AXUIElement) -> pid_t? {
    var pid: pid_t = 0
    return AXUIElementGetPid(node, &pid) == .success ? pid : nil
  }
  static func hit(at point: CGPoint, timeout: Float? = nil) -> (node: AXUIElement, pid: pid_t)? {
    let system = AXUIElementCreateSystemWide()
    if let timeout { AXUIElementSetMessagingTimeout(system, timeout) }
    var node: AXUIElement?
    guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &node) == .success,
      let node, let pid = owner(of: node) else { return nil }
    return (node, pid)
  }
  static func children(_ n: AXUIElement) -> [AXUIElement] {
    attr(n, "AXChildren") as? [AXUIElement] ?? []
  }
  // A timeout or inaccessible process is not evidence of an empty menu bar.
  static func hasExtras(_ pid: pid_t) -> Bool? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.1)
    var value: CFTypeRef?
    switch AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &value) {
    case .noValue, .attributeUnsupported: return false
    case .success:
      guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
      let bar = value as! AXUIElement
      AXUIElementSetMessagingTimeout(bar, 0.1)
      guard let nodes = attr(bar, "AXChildren") as? [AXUIElement] else { return nil }
      return !nodes.isEmpty
    default: return nil
    }
  }
  static func extras(_ pid: pid_t) -> [AXUIElement] {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.2)
    return element(app, "AXExtrasMenuBar").map(children) ?? []
  }
  static func frame(_ n: AXUIElement) -> CGRect? {
    var r = CGRect.zero
    guard let v = attr(n, "AXFrame"), CFGetTypeID(v) == AXValueGetTypeID(),
      AXValueGetValue(v as! AXValue, .cgRect, &r), !r.isEmpty
    else { return nil }
    return r
  }
  static var menuBarAgent: NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first
  }
  private static func overflowState(_ node: AXUIElement) -> Bool? {
    switch attr(node, "AXIdentifier") as? String {
    case "menu-bar-overflow-indicator": false
    case "menu-bar-overflow-indicator-expanded": true
    default: nil
    }
  }
  static func unfolded(_ nodes: [AXUIElement]) -> Bool {
    !nodes.isEmpty && !nodes.contains { overflowState($0) != nil }
  }
  static func arrow(_ bounds: CGRect, near original: CGRect? = nil) -> (AXUIElement, Bool)? {
    guard let p = menuBarAgent else { return nil }
    var nodes = extras(p.processIdentifier)
    // AXExtrasMenuBar can switch displays while a native menu tracks the pointer.
    // Re-hit-test the original arrow only. Never click a coordinate directly.
    if let original, let hit = hit(at: CGPoint(x: original.midX, y: original.midY)),
      hit.pid == p.processIdentifier {
      nodes.insert(hit.node, at: 0)
    }
    for n in nodes {
      guard let expanded = overflowState(n), frame(n).map(bounds.contains) == true
      else { continue }
      return (n, expanded)
    }
    return nil
  }
  static func menu(of item: AXUIElement) -> AXUIElement? {
    children(item).first { attr($0, "AXRole") as? String == "AXMenu" }
  }

  static func dragWindows(_ pid: pid_t, only id: Int? = nil) async -> [Int: CGRect] {
    visibleWindows(pid, minimumLayer: Int(CGWindowLevelForKey(.popUpMenuWindow)), only: id)
  }
  static func visibleWindows(_ pid: pid_t, minimumLayer: Int = .min, only: Int? = nil) -> [Int: CGRect] {
    let options: CGWindowListOption = only == nil ? .optionOnScreenOnly : .optionIncludingWindow
    let list = CGWindowListCopyWindowInfo(options, only.map(CGWindowID.init) ?? kCGNullWindowID)
      as? [[String: Any]] ?? []
    var windows = [Int: CGRect]()
    for w in list where w["kCGWindowOwnerPID"] as? pid_t == pid {
      guard (w["kCGWindowLayer"] as? Int ?? .min) >= minimumLayer,
        only == nil || w["kCGWindowIsOnscreen"] as? Bool == true else { continue }
      guard let id = w["kCGWindowNumber"] as? Int, let dict = w["kCGWindowBounds"] as? NSDictionary,
        let r = CGRect(dictionaryRepresentation: dict)
      else { continue }
      windows[id] = r
    }
    return windows
  }
  @discardableResult static func press(_ h: AXUIElement) -> AXError {
    // Native menu tracking can outlive the AX timeout. Never retry a click.
    AXUIElementSetMessagingTimeout(h, 0.08)
    return AXUIElementPerformAction(h, kAXPressAction as CFString)
  }

  // A replacement display can inherit the old one's coordinates. Only undo
  // our own expansion if the same menu bar and arrow can still be identified.
  @MainActor final class OpenedOverflow {
    typealias Toggle = (expanded: Bool, press: () -> AXError)
    private let lookup: () -> Toggle?
    private var finished = false
    var isExpanded: Bool? { lookup()?.expanded }

    init?(_ toggle: Toggle, lookup: @escaping () -> Toggle?) {
      guard !toggle.expanded else { return nil }
      let result = toggle.press()
      guard result == .success || result == .cannotComplete else { return nil }
      self.lookup = lookup
    }

    convenience init?(_ toggle: AXUIElement, in bounds: CGRect) {
      guard let id = NSScreen.screens.first(where: { $0.displayBounds == bounds })?.displayID,
        let rect = frame(toggle), AXIsProcessTrusted(),
        let pid = owner(of: toggle),
        attr(toggle, "AXIdentifier") as? String == "menu-bar-overflow-indicator"
      else { return nil }
      self.init((false, { press(toggle) })) {
        guard AXIsProcessTrusted(),
          NSScreen.screens.contains(where: { $0.displayID == id && $0.displayBounds == bounds }),
          let (current, expanded) = arrow(bounds, near: rect),
          owner(of: current) == pid,
          CFEqual(current, toggle) || frame(current)?.intersects(rect) == true
        else { return nil }
        return (expanded, { press(current) })
      }
    }

    func confirmExpansion() async -> Bool {
      if await waitUntil({ isExpanded == true }) { return true }
      // A late expansion may become observable just as the wait expires.
      close()
      return false
    }

    func close() {
      guard !finished else { return }
      finished = true
      guard let current = lookup(), current.expanded else { return }
      _ = current.press()
    }
  }

  @MainActor static func waitUntil(_ test: () -> Bool) async -> Bool {
    for _ in 0..<30 {
      if Task.isCancelled { return false }
      if test() { return true }
      do { try await Task.sleep(for: .milliseconds(20)) } catch { return false }
    }
    return test()
  }

  // A menu can open and close before the last sample. Remember actual
  // appearances and dismissals, not a resize of an existing window.
  struct PopupObservation {
    let old: [Int: CGRect]
    let bounds: CGRect
    private(set) var confirmed = false

    @discardableResult mutating func observe(_ now: [Int: CGRect]) -> [Int: CGRect] {
      let fresh = now.filter { old[$0.key] == nil && $0.value.intersects(bounds) }
      if !fresh.isEmpty || old.contains(where: { now[$0.key] == nil && $0.value.intersects(bounds) }) {
        confirmed = true
      }
      return fresh
    }
  }

  // Successful actions stay silent. Return only messages that need to be shown.
  @MainActor static func open(_ click: MenuClick, live: LiveItems, revealed: AXUIElement? = nil) async -> String? {
    guard click.isCurrent else { return nil }
    let entry = click.entry, anchor = click.anchor
    guard AXIsProcessTrusted() else { return localized("需要辅助功能权限") }
    let target = entry.target
    guard let app = click.source, target == nil || target?.id == entry.bundle else {
      return target == nil ? localized("应用未运行或存在多个实例") : localized("未找到唯一的来源进程")
    }
    let pid = app.processIdentifier
    var bounds = click.sourceBar?.bounds ?? click.bounds
    var lockedItem = revealed
    func resolve() -> AXUIElement? {
      if let overflow = click.overflow {
        guard owner(of: overflow.node) == pid, frame(overflow.node).map(bounds.contains) == true else { return nil }
        return overflow.node
      }
      guard let node = entry.resolve(pid: pid, in: bounds) else { return nil }
      if let lockedItem, !CFEqual(lockedItem, node) { return nil }
      return node
    }
    var overflow: OpenedOverflow?
    defer { overflow?.close() }
    let missingHere = resolve() == nil
    if missingHere, click.sourceBar != nil || click.overflow != nil { return localized("无法确认目标，已跳过") }
    if missingHere, NSScreen.screens.count > 1, !entry.hasKnownSiblings,
      let item = Extra.items(pid).onlyElement, owner(of: item) == pid,
      let frame = frame(item), let sourceBounds = click.bindSourceBar(for: frame) {
      bounds = sourceBounds
      lockedItem = item
    }
    // Never expand a different display's overflow to find a missing item.
    if missingHere && lockedItem == nil {
      guard let (toggle, wasOpen) = arrow(bounds) else { return localized("未找到菜单栏入口，请检查应用的菜单栏设置") }
      guard !wasOpen else { return localized("菜单栏已展开，仍未找到该入口") }
      guard let opened = OpenedOverflow(toggle, in: bounds) else { return localized("无法展开菜单栏") }
      overflow = opened
      guard await opened.confirmExpansion() else {
        return Task.isCancelled ? nil : localized("未确认箭头展开，请检查菜单栏")
      }
    }
    let found = await waitUntil { resolve() != nil }
    guard click.isCurrent else { return nil }
    guard found, AXIsProcessTrusted(), let node = resolve() else { return localized("无法确认目标，已跳过") }
    let menu = Self.menu(of: node)
    if let menu, let target { live.remember(target, app, menu) }
    // Recheck the exact item after AX calls, before either kind of activation.
    guard target == nil || target?.stats == true || menu != nil,
      let check = resolve(), CFEqual(check, node) else { return localized("无法确认目标，已跳过") }
    let local = anchor == nil ? nil : menu.flatMap(click.presenter.build)
    guard click.isCurrent else { return nil }
    var observation = PopupObservation(old: visibleWindows(pid), bounds: bounds)
    var moved = false
    var sawMenu = false
    func detectMenu() -> Bool {
      guard let current = menu ?? Self.menu(of: check), frame(current)?.intersects(bounds) == true
      else { return false }
      sawMenu = true
      return true
    }
    if local == nil {
      press(check)
      _ = await waitUntil {
        if detectMenu() { return true }
        observation.observe(visibleWindows(pid))
        return observation.confirmed
      }
      if let anchor = click.popupAnchor, menu == nil, !sawMenu {
        // AX can lag the first visible frame. Check for menus before moving a popover.
        for attempt in 0..<6 {
          if attempt > 0 { try? await Task.sleep(for: .milliseconds(8)) }
          if !click.isCurrent || detectMenu() { break }
          moved = AnchoredMenu.movePopup(pid: pid, observation: &observation, anchor: anchor)
          if moved { break }
        }
      }
    }
    if let overflow {
      overflow.close()
      if !click.isCurrent { return nil }
      guard await waitUntil({ overflow.isExpanded == false }) else {
        return localized("请检查箭头是否已收起")
      }
    }
    guard click.isCurrent, AXIsProcessTrusted() else { return nil }
    if let local, let anchor { return click.presenter.show(local, at: anchor) }
    // A menu created by the press is already tracking. Leave it in place.
    // A second click during native tracking dismisses it, not a new activation.
    if sawMenu {
      let deadline = ContinuousClock.now + .seconds(NSEvent.doubleClickInterval)
      while click.isCurrent, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(50))
        if !detectMenu() && NSEvent.pressedMouseButtons == 0 { break }
      }
      return nil
    }
    try? await Task.sleep(for: .milliseconds(180))
    guard click.isCurrent else { return nil }
    if !moved, let anchor = click.popupAnchor, menu == nil {
      for _ in 0..<5 {
        if !click.isCurrent || detectMenu() { return nil }
        if AnchoredMenu.movePopup(pid: pid, observation: &observation, anchor: anchor) { break }
        try? await Task.sleep(for: .milliseconds(65))
      }
    }
    guard click.isCurrent else { return nil }
    observation.observe(visibleWindows(pid))
    return observation.confirmed || detectMenu() ? nil : localized("未确认弹窗变化")
  }
}
