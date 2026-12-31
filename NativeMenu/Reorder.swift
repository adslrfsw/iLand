import AppKit

@MainActor final class ReorderGhost: NSView {
  private let source: IslandButton

  init(source: IslandButton, opacity: CGFloat = 0.26) {
    self.source = source
    super.init(frame: source.frame)
    alphaValue = opacity
    isHidden = true
  }

  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    source.drawGlyph()
  }
}

@MainActor final class ReorderPreview {
  let floating: NSPanel
  private let lifted: ReorderGhost
  private var handoff: Task<Void, Never>?
  private let nativeWindows: @Sendable () async -> [CGRect]

  init(_ button: IslandButton,
       nativeWindows: @escaping @Sendable () async -> [CGRect] = ReorderPreview.dragWindows) {
    self.nativeWindows = nativeWindows
    lifted = ReorderGhost(source: button, opacity: 1)
    floating = .dragPreview(lifted, size: button.bounds.size, shadow: 0.65)
    floating.animationBehavior = .none
    floating.alphaValue = 0.86
    lifted.isHidden = false
  }

  nonisolated private static func dragWindows() async -> [CGRect] {
    guard let agent = MenuBridge.menuBarAgent else { return [] }
    return Array(await MenuBridge.dragWindows(agent.processIdentifier).values)
  }

  func end() {
    handoff?.cancel()
    handoff = nil
    floating.orderOut(nil)
  }

  func move(to center: CGPoint, native: Bool) {
    if !native {
      handoff?.cancel()
      handoff = nil
    } else if handoff != nil && !floating.isVisible {
      return
    }
    floating.setFrameOrigin(CGPoint(x: center.x - lifted.bounds.midX, y: center.y - lifted.bounds.midY))
    if !floating.isVisible {
      floating.display()
      floating.orderFrontRegardless()
    }
    guard native, handoff == nil else { return }
    // A forwarded press precedes the system drag window by several frames.
    // Only inspect window geometry during this short transition, off the event tap.
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    handoff = Task { [weak self, nativeWindows] in
      let deadline = ContinuousClock.now + .milliseconds(150)
      while !Task.isCancelled && ContinuousClock.now < deadline {
        let windows = await nativeWindows()
        guard !Task.isCancelled, let self else { return }
        let frame = floating.frame
        let point = CGPoint(x: frame.midX, y: top - frame.midY)
        if windows.contains(where: { $0.insetBy(dx: -12, dy: -12).contains(point) }) { break }
        try? await Task.sleep(for: .milliseconds(7))
      }
      // A system version without an observable drag window still takes ownership.
      if !Task.isCancelled { self?.floating.orderOut(nil) }
    }
  }
}

struct DragAnchor {
  private let delta: CGVector

  init(frame: CGRect, grab: CGPoint) {
    delta = CGVector(dx: frame.midX - grab.x, dy: frame.midY - grab.y)
  }

  func center(at pointer: CGPoint) -> CGPoint {
    CGPoint(x: pointer.x + delta.dx, y: pointer.y + delta.dy)
  }
}

extension Launcher {
  // The island owns this drag until mouse-up, even when the pointer leaves the panel.
  func trackReorder(_ button: IslandButton, down: NSEvent) {
    guard !busy, let screen = panel.screen,
      let source = buttons.firstIndex(of: button), entries.indices.contains(source)
    else { return }
    beginInteraction(.reorder)
    let generation = recovery.generation
    let menuHeight = screen.islandHeight
    enum Phase: Equatable { case pending, inside(Int?), outside, dropped(Int), returned }
    var phase = Phase.pending
    let start = content.convert(down.locationInWindow, from: nil)
    let grab = DragAnchor(frame: button.frame, grab: start)
    let ghost = ReorderGhost(source: button)
    let preview = ReorderPreview(button)
    content.addSubview(ghost, positioned: .below, relativeTo: button)
    func clearSlides() {
      for item in buttons { item.layer?.removeAnimation(forKey: IslandButton.slideKey) }
    }
    func finish(_ cancelled: Bool) {
      preview.end()
      clearSlides()
      ghost.removeFromSuperview()
      button.hover = false
      endInteraction(.reorder) {
        guard !cancelled, generation == recovery.generation else { return }
        if phase == .returned {
          changeOriginal(source, remove: true)
        } else if case .dropped(let target) = phase, let updated = icons.moving(entries, from: source, to: target) {
          save(updated)
        }
      }
      layoutIcons()
    }

    func overBar(_ cursor: CGPoint) -> Bool {
      MenuReturn.overBar(cursor, panel: panel.frame, screen: screen.frame, height: menuHeight)
    }
    func update(_ cursor: CGPoint, _ up: Bool, _ native: Bool) {
      let point = content.convert(panel.convertPoint(fromScreen: cursor), from: nil)
      if phase == .pending {
        guard !up else { return }
        guard hypot(point.x - start.x, point.y - start.y) >= 3 else { return }
      }
      if !up {
        preview.move(to: grab.center(at: cursor), native: native)
        if phase == .pending { button.isHidden = true }
      }
      if !content.bounds.contains(point) {
        let overBar = overBar(cursor)
        if up {
          if overBar { phase = .returned }
          return
        }
        if phase != .outside {
          phase = .outside
          clearSlides()
          ghost.isHidden = true
          buttons.forEach { $0.isHidden = true }
          hint.isHidden = false
        }
        hint.stringValue = overBar ? localized("松开放回菜单栏") : localized("拖到菜单栏放回，其他位置松开取消")
        hint.textColor = overBar ? .systemMint : .lightGray
        return
      }
      let target = icons.destination(at: point).flatMap { entries.indices.contains($0) ? $0 : nil }
      if up {
        if let target { phase = .dropped(target) }
        return
      }
      if phase == .outside {
        layoutIcons()
        button.isHidden = true
      }
      if let target, phase != .inside(target) {
        let frames = icons.preview(moving: source, to: target)
        ghost.frame = frames[source]
        ghost.isHidden = false
        for index in icons.active where index != source {
          buttons[index].slide(to: frames[index].origin)
        }
      }
      phase = .inside(target)
    }

    while true {
      let event = panel.nextEvent(
        matching: [.leftMouseDragged, .leftMouseUp], until: Date(timeIntervalSinceNow: 0.5),
        inMode: .eventTracking, dequeue: true)
      guard recovery.generation == generation else { finish(true); return }
      guard let event else {
        guard NSEvent.pressedMouseButtons & 1 != 0 else { finish(true); return }
        continue
      }
      let cursor = panel.convertPoint(toScreen: event.locationInWindow)
      let up = event.type == .leftMouseUp
      update(cursor, up, false)
      if up { finish(false); return }
      if overBar(cursor), phase == .outside, commandDrag.enabled, let policy = hiding.policy,
        NSEvent.pressedMouseButtons & 1 != 0,
        NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .eventTracking, dequeue: false) == nil,
        button.entry.managed == true, policy.hidden.contains(button.entry.bundle) {
        MenuReturn(owner: self, entry: button.entry, screen: screen,
                   update: update, finish: finish).begin()
        return
      }
    }
  }
}

extension IslandButton {
  fileprivate static let slideKey = "reorderSlide"

  fileprivate func slide(to origin: CGPoint) {
    guard frame.origin != origin else { return }
    let visible = layer?.presentation()?.frame.origin ?? frame.origin
    setFrameOrigin(origin)
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    let slide = CABasicAnimation(keyPath: "position")
    slide.isAdditive = true
    slide.fromValue = NSValue(point: CGPoint(x: visible.x - origin.x, y: visible.y - origin.y))
    slide.toValue = NSValue(point: .zero)
    slide.duration = 0.16
    slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
    layer?.add(slide, forKey: Self.slideKey)
  }
}
