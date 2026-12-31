import AppKit

struct Extra: Codable, Sendable {
  let bundle: String
  let name: String
  let key: String?
  let value: String
  let builtin: String?
  var managed: Bool? = nil
  var snapshotPNG: String? = nil
  var target: Target? { builtin.flatMap(Target.init(rawValue:)) }
  // SwiftUI MenuBarExtra can use a system symbol with no matching template asset.
  // boringNotch 2.7.3 declares MenuBarExtra(systemImage: "sparkle").
  var menuSymbol: String? {
    guard bundle == "theboringteam.boringnotch", key == nil else { return nil }
    return "sparkle"
  }
  var displayName: String { bundle == "theboringteam.boringnotch" ? "boringNotch" : name }
  @MainActor var label: String { key == nil ? (target?.displayName ?? displayName) : displayName + " · " + value }
  var hasKnownSiblings: Bool { key != nil || target?.stats == true }
  var instances: [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundle).filter { !$0.isTerminated }
  }
  var app: NSRunningApplication? { Self.menuOwner(in: instances) }

  static func menuOwner(in apps: [NSRunningApplication]) -> NSRunningApplication? {
    uniqueOwner(in: apps) { MenuBridge.hasExtras($0.processIdentifier) }
  }

  // A sole process can recover a folded item. With shared bundle IDs, every
  // other process must be known to have no extras before choosing a source.
  static func uniqueOwner<T>(in candidates: [T], hasExtras: (T) -> Bool?) -> T? {
    guard candidates.count > 1 else { return candidates.first }
    var owner: T?
    for candidate in candidates {
      guard let present = hasExtras(candidate) else { return nil }
      if present {
        guard owner == nil else { return nil }
        owner = candidate
      }
    }
    return owner
  }

  func sameItem(as other: Extra) -> Bool {
    bundle == other.bundle && key == other.key && value == other.value && builtin == other.builtin
  }

  static func items(_ pid: pid_t) -> [AXUIElement] {
    MenuBridge.extras(pid).filter { MenuBridge.attr($0, "AXRole") as? String == "AXMenuBarItem" }
  }

  typealias Hit = (entry: Extra, width: CGFloat)

  // Resolve only the drag origin. On 26 the AX hit may be a Control Center proxy.
  static func pick(_ point: CGPoint, on display: MenuDisplay?) async -> Hit? {
    guard let pid = MenuBridge.hit(at: point)?.pid, pid != getpid(),
      let app = NSRunningApplication(processIdentifier: pid)
    else { return nil }
    if app.bundleIdentifier == "com.apple.controlcenter", pid == StatusRow.hostPID {
      if let display, let hit = await pickPadding(point, on: display, host: pid) { return hit }
      var found: Hit?
      for candidate in NSWorkspace.shared.runningApplications where !candidate.isTerminated {
        if Task.isCancelled { return nil }
        guard let match = pick(point, in: candidate) else { continue }
        guard found == nil else { return nil }
        found = match
      }
      return found
    }
    return pick(point, in: app)
  }

  // On Tahoe the window reaches the screen edge, but the accessible item
  // can start lower. A first hit may still name Control Center on mouse-down.
  private static func pickPadding(_ point: CGPoint, on display: MenuDisplay, host: pid_t) async -> Hit? {
    var row = StatusRow.read(on: [display])
    guard let slot = row.hostedSlot(at: point, on: display, host: host) else { return nil }
    let middle = CGPoint(x: point.x, y: slot.frame.midY)
    for attempt in 0..<3 {
      if attempt > 0 {
        do { try await Task.sleep(for: .milliseconds(25)) } catch { return nil }
        row = StatusRow.read(on: [display])
        guard row.hostedSlot(at: point, on: display, host: host) == slot,
          MenuBridge.hit(at: point)?.pid == host else { return nil }
      }
      guard let hit = MenuBridge.hit(at: middle), hit.pid != host else { continue }
      guard hit.pid != getpid(), let owner = NSRunningApplication(processIdentifier: hit.pid),
        let bundle = owner.bundleIdentifier, !bundle.hasPrefix("com.apple.") else { return nil }
      let nodes = items(hit.pid)
      if nodes.isEmpty { continue }
      guard let node = nodes.onlyElement, CFEqual(node, hit.node),
        let bounds = MenuBridge.frame(node), !bounds.contains(point), bounds.contains(middle),
        row.item(at: bounds) == slot,
        let entry = identify(node, among: nodes, bundle: bundle, name: owner.localizedName ?? bundle)
      else { return nil }
      return (entry, bounds.width)
    }
    return nil
  }

  static func pick(_ point: CGPoint, in app: NSRunningApplication) -> Hit? {
    guard app.processIdentifier != getpid(), let bundle = app.bundleIdentifier,
      !bundle.hasPrefix("com.apple.") else { return nil }
    let nodes = items(app.processIdentifier)
    let matches = nodes.compactMap { node -> (AXUIElement, CGFloat)? in
      guard let frame = MenuBridge.frame(node), frame.contains(point) else { return nil }
      return (node, frame.width)
    }
    guard let (node, width) = matches.onlyElement else { return nil }
    guard let entry = identify(node, among: nodes, bundle: bundle, name: app.localizedName ?? bundle) else { return nil }
    return (entry, width)
  }

  static func identify(_ node: AXUIElement, among nodes: [AXUIElement], bundle: String, name: String) -> Extra? {
    if let t = Target.allCases.first(where: {
      $0.id == bundle && ($0.stats || nodes.count == 1) && $0.matches(node)
    }) {
      return Extra(bundle: bundle, name: t.rawValue, key: nil, value: "", builtin: t.rawValue)
    }
    if nodes.count == 1 {
      return Extra(bundle: bundle, name: name, key: nil, value: "", builtin: nil)
    }
    for key in ["AXIdentifier", "AXHelp", "AXDescription"] {
      guard let value = MenuBridge.attr(node, key) as? String, !value.isEmpty,
        !value.contains("\n"), value.count <= 80,
        nodes.count(where: { MenuBridge.attr($0, key) as? String == value }) == 1
      else { continue }
      return Extra(bundle: bundle, name: name, key: key, value: value, builtin: nil)
    }
    return nil
  }

  func matching(_ nodes: [AXUIElement]) -> AXUIElement? {
    nodes.filter { node in
      if let target { return target.matches(node) }
      guard let key else { return true }
      return MenuBridge.attr(node, key) as? String == value
    }.onlyElement
  }

  func resolve(pid: pid_t, in bounds: CGRect) -> AXUIElement? {
    if target == nil && app?.processIdentifier != pid { return nil }
    guard let node = matching(Self.items(pid)), MenuBridge.frame(node).map(bounds.contains) == true else { return nil }
    return node
  }
}

// Keep the original selection while macOS reorders the row. A single press
// can still turn into a drop, even after another icon has occupied its slot.
@MainActor final class CommandDrag {
  weak var owner: Launcher?
  private var tap: CFMachPort?
  let sequence: MenuDragSequence

  init(defaults: UserDefaults) { sequence = .current(defaults) }

  @MainActor private struct Gesture {
    var sort: NativeSort
    let picked: Task<Extra.Hit?, Never>
    let origin: CGDirectDisplayID?
    var canCollect = true
  }

  @MainActor struct NativeSort {
    let down: CGEvent
    var releaseAfter: ContinuousClock.Instant?
    var returnOffset: CGFloat = 0

    mutating func restore(at event: CGEvent, forward: (CGEvent) -> Void) {
      returnToOrigin(.leftMouseDragged, at: event, forward: forward)
      releaseAfter = .now + .milliseconds(28)
    }

    // The native drag must see the original slot before its release. Keep
    // its button down until the real mouse-up, including on cancelled drops.
    func returnToOrigin(_ type: CGEventType, at event: CGEvent, forward: (CGEvent) -> Void) {
      guard let original = down.copy() else { return }
      original.type = type
      if type == .leftMouseDragged { original.location.x += returnOffset }
      original.timestamp = event.timestamp
      original.flags.insert(.maskNonCoalesced)
      forward(original)
      // Posting a mouse event also updates the cursor. Restore its true
      // location in the same callback without dragging the native item again.
      if event.type != .leftMouseDown, let cursor = event.copy() {
        cursor.type = .mouseMoved
        forward(cursor)
      }
    }
  }

  // MenuBarAgent on 27 draws the original glyph even below the row.
  // Older systems still need the local preview.
  var nativePreview: Bool {
    if #available(macOS 27, *) { return true }
    return false
  }

  var returning: MenuReturn?
  private var gesture: Gesture?
  var dragging: Bool { gesture != nil || returning != nil || pendingUp != nil }
  private var resolving: Task<Extra.Hit?, Never>?
  private var pendingUp: (event: CGEvent, gesture: NativeSort, post: (CGEvent) -> Void)?

  // A session tap proxy is valid only during its callback. A deferred
  // release goes back through the session, tagged to skip our own tap.
  static func postRelease(_ event: CGEvent) {
    if let source = CGEventSource(stateID: .privateState) {
      source.userData = LegacyMenu.eventTag
      event.setSource(source)
    }
    event.setIntegerValueField(.eventSourceUserData, value: LegacyMenu.eventTag)
    event.post(tap: .cgSessionEventTap)
  }

  private func flushRelease() {
    guard let up = pendingUp else { return }
    pendingUp = nil
    if let cursor = CGEvent(source: nil) { up.event.location = cursor.location }
    up.gesture.returnToOrigin(.leftMouseUp, at: up.event, forward: up.post)
  }

  func finishSort(_ gesture: NativeSort, at event: CGEvent,
                  post: @escaping (CGEvent) -> Void, forward: (CGEvent) -> Void) -> Task<Void, Never>? {
    // macOS can commit the previous slot when the return and release arrive
    // in the same display frame. Only hold the remainder of that interval.
    guard let time = gesture.releaseAfter, time > .now, let up = event.copy() else {
      gesture.returnToOrigin(.leftMouseUp, at: event, forward: forward)
      return nil
    }
    pendingUp = (up, gesture, post)
    return Task { [self] in
      try? await Task.sleep(until: time, clock: .continuous)
      if pendingUp?.event === up { flushRelease() }
    }
  }

  func install(on owner: Launcher) {
    guard !enabled, AXIsProcessTrusted() else { return }
    uninstall()
    self.owner = owner
    let mask = [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp].reduce(CGEventMask(0)) {
      $0 | (1 << $1.rawValue)
    }
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap,
        options: .defaultTap, eventsOfInterest: mask,
        callback: { proxy, type, event, context in
          guard let context else { return Unmanaged.passUnretained(event) }
          nonisolated(unsafe) let current = event
          nonisolated(unsafe) let info = context
          nonisolated(unsafe) let stream = proxy
          let consumed = MainActor.assumeIsolated {
            let handler = Unmanaged<CommandDrag>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
              handler.reset()
              if AXIsProcessTrusted(), let port = handler.tap {
                CGEvent.tapEnable(tap: port, enable: true)
              } else {
                handler.owner?.recovery.updateAccess(false)
              }
              return false
            }
            return handler.handle(current, post: CommandDrag.postRelease) { $0.tapPostEvent(stream) }
          }
          return consumed ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return }
    tap = port
    CFRunLoopAddSource(
      CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
  }

  var enabled: Bool {
    guard let tap, CFMachPortIsValid(tap) else { return false }
    return CGEvent.tapIsEnabled(tap: tap)
  }

  func uninstall() {
    reset()
    if let tap { CFMachPortInvalidate(tap) }
    tap = nil
    owner = nil
  }

  func reset() {
    sequence.end()
    returning?.cancel()
    flushRelease()
    gesture?.picked.cancel()
    if gesture != nil { owner?.cancelAdd() }
    gesture = nil
    if let resolving {
      resolving.cancel()
      self.resolving = nil
      owner?.endInteraction(.resolving)
    }
  }

  static func overflowOpen(on screen: NSScreen) -> Bool {
    guard let bounds = screen.displayBounds else { return false }
    return MenuBridge.arrow(bounds)?.1 == true
  }

  // Observe the native press in place. Distance and slope cannot tell a
  // menu-bar reorder from a drag that will eventually enter the island.
  static func reachesDropZone(_ point: CGPoint, panel: CGRect, screen: CGRect, height: CGFloat) -> Bool {
    panel.insetBy(dx: 0, dy: -0.5).contains(point)
      || (point.y < screen.maxY - height - 12 && screen.contains(point))
  }

  func handle(_ event: CGEvent, post: @escaping (CGEvent) -> Void, forward: (CGEvent) -> Void) -> Bool {
    guard let owner,
      event.getIntegerValueField(.eventSourceUserData) != LegacyMenu.eventTag else { return false }
    if let returning { return returning.handle(event, post: post, forward: forward) }
    let point = event.location
    if event.type == .leftMouseDown {
      if let up = pendingUp {
        pendingUp = nil
        up.gesture.returnToOrigin(.leftMouseUp, at: event, forward: forward)
      }
      guard resolving == nil else { return false }
      reset()
      guard event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]) == .maskCommand,
        !owner.busy, AXIsProcessTrusted(), let screen = owner.panel.screen else { return false }
      let local = point.appKitPosition
      guard
        screen.frame.insetBy(dx: 0, dy: -0.5).contains(local),
        // A drawn island can extend below the real menu bar on external displays.
        local.y >= screen.frame.maxY - screen.islandHeight,
        !owner.panel.frame.contains(local),
        local.x >= screen.frame.midX || Self.overflowOpen(on: screen), let down = event.copy()
      else { return false }
      owner.snapshots.cancel()
      sequence.begin(event)
      down.setIntegerValueField(.mouseEventNumber, value: event.getIntegerValueField(.mouseEventNumber))
      let display = owner.hiding.spacer == nil ? nil : MenuDisplay.current.first { $0.id == screen.displayID }
      let picked = Task.detached(priority: .userInitiated) { await Extra.pick(point, on: display) }
      gesture = Gesture(sort: NativeSort(down: down), picked: picked, origin: screen.displayID)
      sequence.prepare(picked, glyphs: owner.glyphs, screen: screen)
      return false
    }
    guard var drag = gesture else { return false }
    sequence.apply(to: event)
    let local = point.appKitPosition
    // At the exact midpoint the displaced neighbour can keep the slot.
    let delta = drag.sort.down.location.x - point.x
    if nativePreview && abs(delta) > 1 { drag.sort.returnOffset = delta > 0 ? 1 : -1 }
    if !owner.adding {
      if !event.flags.contains(.maskCommand) { drag.canCollect = false }
      guard drag.canCollect, !owner.busy, let screen = owner.panel.screen,
        Self.reachesDropZone(local, panel: owner.panel.frame, screen: screen.frame,
                             height: owner.geometry.compact.height)
      else {
        if event.type == .leftMouseUp {
          reset()
          owner.snapshots.schedule()
        } else { gesture = drag }
        return false
      }
      owner.startCommandDrop()
      if !nativePreview {
        sequence.end()
        owner.preview.begin(drag.picked, owner: owner)
        drag.sort.restore(at: event, forward: forward)
      }
    }
    let inside = owner.panel.frame.insetBy(dx: 0, dy: -0.5).contains(local)
    if !nativePreview { owner.preview.move(to: local, inside: inside) }
    owner.hint.textColor = inside ? .systemMint : .white
    let action = owner.canRetryDrop ? localized("松开以恢复收纳") : localized("松开添加")
    owner.hint.stringValue = inside ? action : localized("拖进灵动岛添加 · 移到外面松开取消")
    guard event.type == .leftMouseUp else {
      gesture = drag
      return !nativePreview
    }
    if nativePreview {
      sequence.end()
      drag.sort.restore(at: event, forward: forward)
    }
    let release = finishSort(drag.sort, at: event, post: post, forward: forward)
    let task = drag.picked
    let origin = drag.origin
    gesture = nil
    if inside {
      resolving = task
      owner.beginInteraction(.resolving)
      owner.cancelAdd()
      Task { [self] in
        await release?.value
        var entry = await task.value?.entry
        guard resolving == task else { return }
        if let selected = entry,
          !owner.entries.contains(where: { $0.sameItem(as: selected) && $0.managed == true }) {
          entry?.snapshotPNG = await owner.snapshots.forCollection(selected, preferCached: true)
          // The system drag may still be returning the icon to its slot.
          if let policy = owner.hiding.policy, !selected.hasKnownSiblings {
            _ = await MenuBridge.waitUntil { resolving != task || policy.supported(selected) }
          }
        }
        guard resolving == task else { return }
        resolving = nil
        owner.endInteraction(.resolving) {
          if AXIsProcessTrusted() { owner.completeDrop(entry, from: origin) }
        }
      }
    } else {
      owner.snapshots.schedule()
      task.cancel()
      owner.cancelAdd()
    }
    return true
  }
}

extension Launcher {
  func startCommandDrop() {
    notice?.cancel()
    status.isHidden = true
    beginInteraction(.drop)
    showIcons()
    expand(true)
  }

  func cancelAdd() {
    guard adding else { return }
    preview.end()
    endInteraction(.drop) { layoutIcons() }
  }
}
