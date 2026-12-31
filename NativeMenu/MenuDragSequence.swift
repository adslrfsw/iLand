import AppKit

// On 27.2 WindowServer can reject the same mouse event numbers repeatedly.
// Learn only from a MenuBarAgent drag window that survives startup. Never
// replay presses or change the coordinates, timestamp or source of user input.
@MainActor final class MenuDragSequence {
  private let defaults: UserDefaults
  private let key = "menuDragSequence"
  private static let discovery: Duration = .milliseconds(4)
  private let session: String?
  private let agent: NSRunningApplication?
  private var number: Int64?
  private var monitor: Task<Void, Error>?
  private var pointer = CGPoint.zero
  private var pressed = CGPoint.zero
  private var artwork: Task<Void, Never>?
  private var overlay: MenuDragOverlay?

  init(defaults: UserDefaults, session: String?, agent: NSRunningApplication? = nil) {
    self.defaults = defaults
    self.session = session
    self.agent = agent
  }

  static func current(_ defaults: UserDefaults) -> MenuDragSequence {
    let os = ProcessInfo.processInfo.operatingSystemVersion
    var boot = timeval()
    var length = MemoryLayout.size(ofValue: boot)
    guard os.majorVersion == 27, os.minorVersion == 2,
      let process = MenuBridge.menuBarAgent,
      sysctlbyname("kern.boottime", &boot, &length, nil, 0) == 0
    else { return MenuDragSequence(defaults: defaults, session: nil) }
    return MenuDragSequence(defaults: defaults, session: "\(boot.tv_sec)-\(process.processIdentifier)", agent: process)
  }

  private var verified: Int64? {
    guard let session, let record = defaults.dictionary(forKey: key),
      record["session"] as? String == session else { return nil }
    return (record["number"] as? NSNumber)?.int64Value
  }

  func begin(_ down: CGEvent) {
    end()
    guard session != nil, agent?.isTerminated != true else { return }
    pressed = down.location
    let original = down.getIntegerValueField(.mouseEventNumber)
    number = verified ?? (original == 0 ? Int64.random(in: 1...32767) : original)
    apply(to: down)
  }

  func prepare(_ pick: Task<Extra.Hit?, Never>, glyphs: MenuGlyphs, screen: NSScreen) {
    guard number != nil, let top = NSScreen.screens.first?.frame.maxY else { return }
    let scale = screen.backingScaleFactor, height = screen.islandHeight
    artwork = Task { [weak self] in
      guard let hit = await pick.value, !Task.isCancelled,
        let image = await glyphs.dragTemplate(hit.entry, scale: scale), !Task.isCancelled else { return }
      let offset = MenuGlyphs.dragOffset(bundle: hit.entry.bundle, width: hit.width)
      self?.overlay = MenuDragOverlay(image: image, top: top, height: height, offset: offset)
    }
  }

  func apply(to event: CGEvent) {
    guard let number else { return }
    event.setIntegerValueField(.mouseEventNumber, value: number)
    guard event.type == .leftMouseDragged else { return }
    pointer = event.location
    overlay?.move(to: pointer, from: pressed)
    guard monitor == nil, let pid = agent?.processIdentifier else { return }
    // Window metadata is sampled off the event tap. Once the system locks
    // onto a slot we query only that window until release or disappearance.
    monitor = Task { [weak self] in
      let deadline = ContinuousClock.now + .milliseconds(180)
      var id: Int?
      var confirmed = false
      var delay = Duration.milliseconds(45)
      defer { if !Task.isCancelled { self?.clearOverlay() } }
      while true {
        try await Task.sleep(for: delay)
        let windows = await MenuBridge.dragWindows(pid, only: id)
        guard !Task.isCancelled, let self else { return }
        if id == nil {
          guard .now < deadline else { return }
          id = windows.first { $0.value.insetBy(dx: -24, dy: -16).contains(pointer) }?.key
          delay = Self.discovery
          // Until the native slot unlocks, its first sample can still be at mouse-down.
          if id == nil || overlay?.following != true { continue }
        }
        guard let id, let frame = windows[id] else {
          if !confirmed { record(number, sustained: false) }
          return
        }
        if !confirmed && .now >= deadline {
          record(number, sustained: true)
          confirmed = true
          if overlay == nil { return }
        }
        overlay?.align(to: frame)
        delay = overlay?.needsGeometry == true ? Self.discovery : MenuDragOverlay.settle
      }
    }
  }

  func record(_ candidate: Int64, sustained: Bool) {
    guard let session, candidate == number else { return }
    if sustained {
      if verified != candidate { defaults.set(["session": session, "number": candidate], forKey: key) }
    } else if verified == candidate {
      defaults.removeObject(forKey: key)
    }
  }

  private func clearOverlay() {
    artwork?.cancel()
    artwork = nil
    overlay?.hide()
    overlay = nil
  }

  func end() {
    clearOverlay()
    monitor?.cancel()
    monitor = nil
    number = nil
  }
}

// Only window geometry crosses the process boundary. The glyph comes from
// the source bundle and covers the native drag glyph without intercepting input.
@MainActor final class MenuDragOverlay {
  static let settle: Duration = .milliseconds(24)
  let panel = NSPanel.islandOverlay(size: CGSize(width: 68, height: 30))
  private let origin: CGPoint
  private var firstFrame: CFTimeInterval?
  private var frame: CGRect?
  private var pointerX: CGFloat = 0
  private var moved = ContinuousClock.now
  private var queued = false
  private(set) var following = false
  private var moving: Bool { ContinuousClock.now - moved < Self.settle }
  var needsGeometry: Bool { moving && !following }

  init(image: NSImage, top: CGFloat, height: CGFloat, offset: CGFloat = 0) {
    let size = panel.frame.size
    let halfRow = (height + 1) / 2
    origin = CGPoint(x: offset - size.width / 2, y: top + ceil(halfRow) - size.height / 2)
    // MenuBarAgent's drag window is one level above pop-up menus on 27.2.
    panel.level = .init(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
    panel.animationBehavior = .none
    panel.hasShadow = false
    let view = NSImageView(image: image)
    view.imageScaling = .scaleNone
    // Window origins snap to whole points. Keep the half-point component
    // inside the view so the two templates share a Retina pixel row.
    view.frame = CGRect(origin: .zero, size: size).offsetBy(dx: 0, dy: halfRow - ceil(halfRow))
    panel.contentView?.addSubview(view)
    panel.displayIfNeeded()
  }

  // Keep AppKit out of the event tap. One queued update reads the latest
  // pointer, even if several events arrive before the run loop is free.
  func move(to point: CGPoint, from down: CGPoint) {
    pointerX = point.x.rounded()
    moved = .now
    following = abs(point.y - down.y) < 6 && (following || abs(point.x - down.x) >= 10)
    guard following, frame != nil, !queued else { return }
    queued = true
    DispatchQueue.main.async { [weak self] in
      self?.queued = false
      self?.render()
    }
  }

  func align(to frame: CGRect) {
    self.frame = frame
    render()
  }

  private func render() {
    guard let frame else { return }
    // Keep the native slot until lift. While sorting, a delayed sample
    // must never move the image back behind the pointer.
    let x = following && moving ? pointerX : frame.midX
    // Match the source item's short fade out while the drag image lifts.
    let now = CACurrentMediaTime()
    let start = firstFrame ?? now
    firstFrame = start
    let opacity = min(1, 0.48 + (now - start) * 11)
    if panel.alphaValue != opacity { panel.alphaValue = opacity }
    let position = CGPoint(x: origin.x + x, y: origin.y - frame.maxY)
    if panel.frame.origin != position { panel.setFrameOrigin(position) }
    if !panel.isVisible { panel.orderFrontRegardless() }
  }

  func hide() {
    frame = nil
    panel.orderOut(nil)
  }
}
