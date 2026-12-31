import AppKit

// Keep AX references only for one tracking session. Load submenus on demand.
@MainActor final class AnchoredMenu: NSObject, NSMenuDelegate {
  private typealias AX = MenuBridge
  private var sources = [ObjectIdentifier: AXUIElement]()
  private var failed = false
  private weak var tracking: NSMenu?
  private var cancelled = false

  func cancel() {
    cancelled = true
    tracking?.cancelTracking()
  }

  func build(_ source: AXUIElement) -> NSMenu? {
    let menu = NSMenu()
    fill(menu, from: source)
    return menu.items.contains { !$0.isSeparatorItem } ? menu : nil
  }

  private func fill(_ menu: NSMenu, from source: AXUIElement) {
    menu.autoenablesItems = false
    for row in AX.children(source) {
      guard AX.attr(row, "AXRole") as? String == "AXMenuItem" else { continue }
      guard let title = AX.attr(row, "AXTitle") as? String, !title.isEmpty else {
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        continue
      }
      let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
      item.isEnabled = AX.attr(row, "AXEnabled") as? Bool == true
      if let mark = AX.attr(row, "AXMenuItemMarkChar") as? String, !mark.isEmpty {
        item.state = mark == "–" ? .mixed : .on
      }
      if let sub = AX.menu(of: row) {
        let child = NSMenu(title: title)
        sources[ObjectIdentifier(child)] = sub
        child.delegate = self
        item.submenu = child
      } else if item.isEnabled {
        var actions: CFArray?
        AXUIElementCopyActionNames(row, &actions)
        item.isEnabled = (actions as? [String])?.contains("AXPress") == true
        item.target = self
        item.action = #selector(selectItem(_:))
        item.representedObject = row
      }
    }
    if menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.numberOfItems - 1) }
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard menu.numberOfItems == 0, let source = sources[ObjectIdentifier(menu)] else { return }
    fill(menu, from: source)
  }

  @objc private func selectItem(_ item: NSMenuItem) {
    guard !cancelled else { return }
    guard let row = item.representedObject, CFGetTypeID(row as CFTypeRef) == AXUIElementGetTypeID()
    else {
      failed = true
      return
    }
    let node = row as! AXUIElement
    guard AX.attr(node, "AXTitle") as? String == item.title,
      AX.attr(node, "AXEnabled") as? Bool == true
    else {
      failed = true
      return
    }
    let result = AX.press(node)
    failed = result != .success && result != .cannotComplete
  }

  func show(_ menu: NSMenu, at anchor: CGPoint) -> String? {
    guard !cancelled else { return nil }
    tracking = menu
    defer { tracking = nil }
    let point = CGPoint(x: round(anchor.x - menu.size.width / 2), y: anchor.y - 6)
    menu.popUp(positioning: nil, at: point, in: nil)
    return failed ? localized("菜单项已失效或无法执行") : nil
  }

  // During the opening animation WindowServer reports the scaled rectangle,
  // while AX already exposes the final popover frame and its top anchor.
  static func matchesPopup(_ visible: CGRect, frame: CGRect, popover: Bool, bounds: CGRect) -> Bool {
    guard bounds.intersects(frame), abs(frame.minY - bounds.minY) < 85,
          frame.width >= 40, frame.height >= 24,
          frame.width < bounds.width, frame.height < bounds.height else { return false }
    if visible == frame { return true }
    return popover && visible.width > 0 && visible.height > 0
      && visible.width <= frame.width && visible.height <= frame.height
      && abs(visible.midX - frame.midX) <= 2 && abs(visible.minY - frame.minY) <= 2
      && abs(visible.height - visible.width * frame.height / frame.width) <= 4
  }

  static func movePopup(pid: pid_t, observation: inout MenuBridge.PopupObservation, anchor: CGPoint) -> Bool {
    let fresh = observation.observe(MenuBridge.visibleWindows(pid))
    let old = observation.old, bounds = observation.bounds
    guard let top = NSScreen.screens.first?.frame.maxY, !fresh.isEmpty else { return false }
    let app = AXUIElementCreateApplication(pid)
    let windows = AX.attr(app, "AXWindows") as? [AXUIElement] ?? []
    for visible in fresh.values {
      guard bounds.intersects(visible), abs(visible.minY - bounds.minY) < 85
      else { continue }
      // Popovers may only be reachable from a child under the pointer hit-test.
      var candidate = windows.first { AX.frame($0) == visible }
      if candidate == nil {
        var hit: AXUIElement?
        let y = visible.height < 24 ? visible.minY + 19 : visible.midY
        if AXUIElementCopyElementAtPosition(app, Float(visible.midX), Float(y), &hit)
          == .success, let hit {
          candidate = AX.element(hit, "AXWindow")
        }
      }
      guard let window = candidate, AX.owner(of: window) == pid,
        let rect = AX.frame(window), AX.attr(window, "AXSubrole") as? String != "AXStandardWindow",
        !old.values.contains(rect),
        matchesPopup(visible, frame: rect, popover: AX.attr(window, "AXRole") as? String == "AXPopover",
                     bounds: bounds)
      else { continue }
      var writable = DarwinBoolean(false)
      guard AXUIElementIsAttributeSettable(window, "AXPosition" as CFString, &writable) == .success,
        writable.boolValue
      else { continue }
      var point = CGPoint(
        x: max(bounds.minX, min(round(anchor.x - rect.width / 2), bounds.maxX - rect.width)),
        y: min(top - anchor.y, bounds.maxY - rect.height))
      guard let value = AXValueCreate(.cgPoint, &point) else { continue }
      AXUIElementSetAttributeValue(window, "AXPosition" as CFString, value)
      return AX.frame(window)?.origin == point
    }
    return false
  }
}
