import AppKit

// Hand the live gesture to macOS only after the restored item can be hit
// unambiguously. The collection remains unchanged until the real mouse-up.
@MainActor final class MenuReturn {
  private let owner: Launcher
  private let entry: Extra
  private let screen: NSScreen
  private let update: (CGPoint, Bool, Bool) -> Void
  private let finish: (Bool) -> Void
  private var origin: CGPoint?
  private let locate: @Sendable (Extra, CGRect) async -> CGPoint?
  private let matches: (Extra, CGPoint) -> Bool
  private var sort: CommandDrag.NativeSort?
  private var over = true
  private var revealed = false
  private var finished = false
  private var locating: Task<CGPoint?, Never>?
  private var passThrough = false

  init(owner: Launcher, entry: Extra, screen: NSScreen,
       locate: @escaping @Sendable (Extra, CGRect) async -> CGPoint? = MenuReturn.locate,
       matches: @escaping (Extra, CGPoint) -> Bool = MenuReturn.matches,
       update: @escaping (CGPoint, Bool, Bool) -> Void, finish: @escaping (Bool) -> Void) {
    self.owner = owner
    self.entry = entry
    self.screen = screen
    self.locate = locate
    self.matches = matches
    self.update = update
    self.finish = finish
  }

  static func overBar(_ point: CGPoint, panel: CGRect, screen: CGRect, height: CGFloat) -> Bool {
    (point.x < panel.minX || point.x >= panel.maxX)
      && point.x >= screen.minX && point.x < screen.maxX
      && point.y >= screen.maxY - height && point.y <= screen.maxY
  }

  @discardableResult func begin() -> Task<Void, Never> {
    owner.commandDrag.returning = self
    // The tap may already have seen a rapid release queued in AppKit.
    Task { [weak self] in
      while let self, !finished {
        try? await Task.sleep(for: .milliseconds(150))
        guard !finished else { return }
        if !owner.commandDrag.enabled || NSEvent.pressedMouseButtons & 1 == 0 {
          cancel()
          return
        }
      }
    }
    return Task { await prepare() }
  }

  private func prepare() async {
    guard !finished, !owner.updatingPolicy, var bounds = screen.displayBounds,
      !entry.hasKnownSiblings, owner.hidingIssue == nil,
      let policy = owner.hiding.policy, policy.hidden.contains(entry.bundle) else { return }
    owner.updatingPolicy = true
    let ok = await policy.apply(policy.hidden.subtracting([entry.bundle]))
    owner.updatingPolicy = false
    if finished { owner.refreshPolicy(); return }
    revealed = ok
    guard ok else { return }
    bounds.size.height = screen.islandHeight + 1
    await resolveOrigin(in: bounds)
  }

  private func resolveOrigin(in bounds: CGRect) async {
    let task = Task.detached { [locate, entry, bounds] in await locate(entry, bounds) }
    locating = task
    guard let point = await task.value, !finished else { return }
    origin = point
    // The expanded island can cover the leftmost status item. The event tap
    // already owns the gesture, so let the system hit-test underneath it.
    if !owner.panel.ignoresMouseEvents && owner.panel.frame.contains(point.appKitPosition) {
      owner.panel.ignoresMouseEvents = true
      passThrough = true
    }
  }

  nonisolated private static func locate(_ item: Extra, in bounds: CGRect) async -> CGPoint? {
    guard let app = item.app else { return nil }
    var previous: CGRect?
    for _ in 0..<24 {
      guard !Task.isCancelled, !app.isTerminated else { return nil }
      let frame = item.resolve(pid: app.processIdentifier, in: bounds).flatMap(MenuBridge.frame)
      if let frame, frame == previous {
        return CGPoint(x: frame.midX, y: frame.midY)
      }
      previous = frame
      try? await Task.sleep(for: .milliseconds(20))
    }
    return nil
  }

  nonisolated private static func matches(_ entry: Extra, at point: CGPoint) -> Bool {
    guard let pid = entry.app?.processIdentifier else { return false }
    return MenuBridge.hit(at: point, timeout: 0.03)?.pid == pid
  }

  // Only inject a press immediately ahead of a physical drag in the same
  // stream. Never start a new press from an async callback after release.
  private func lift(_ event: CGEvent, forward: (CGEvent) -> Void) {
    guard let origin, event.flags.contains(.maskCommand),
      abs(event.location.x - origin.x) >= 5 else { return }
    self.origin = nil
    guard owner.panel.screen == screen else { return }
    // AX geometry can settle before hit testing catches up. Re-read the
    // frame as well, since other items may still be sliding into place.
    guard matches(entry, origin) else {
      Task { [weak self] in
        guard let self, !finished, var bounds = screen.displayBounds else { return }
        bounds.size.height = screen.islandHeight + 1
        await resolveOrigin(in: bounds)
      }
      return
    }
    guard let up = event.copy(), let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
        mouseCursorPosition: origin, mouseButton: .left) else { return }
    down.flags = .maskCommand
    down.timestamp = event.timestamp
    down.setIntegerValueField(.mouseEventClickState, value: 1)
    down.setIntegerValueField(.mouseEventNumber, value: event.getIntegerValueField(.mouseEventNumber))
    owner.commandDrag.sequence.begin(down)
    sort = CommandDrag.NativeSort(down: down)
    // End the island window's mouse capture before the new native press.
    // Both events go downstream of this tap. Only the user's up commits.
    up.type = .leftMouseUp
    forward(up)
    forward(down)
  }

  func handle(_ event: CGEvent, post: @escaping (CGEvent) -> Void, forward: (CGEvent) -> Void) -> Bool {
    guard event.type != .leftMouseDown else { cancel(); return false }
    let up = event.type == .leftMouseUp
    let cursor = event.location.appKitPosition
    let wasOver = over
    over = Self.overBar(cursor, panel: owner.panel.frame, screen: screen.frame, height: screen.islandHeight)
    if over && !up && sort == nil { lift(event, forward: forward) }
    if sort != nil { owner.commandDrag.sequence.apply(to: event) }
    if wasOver && !over { sort?.restore(at: event, forward: forward) }
    let native = sort != nil && over
    update(cursor, up, native)
    if up {
      if let sort, !over {
        _ = owner.commandDrag.finishSort(sort, at: event, post: post, forward: forward)
      }
      end(cancelled: false)
    }
    // Before handoff, AppKit still owns the press and needs its release.
    return sort != nil && !native
  }

  func cancel() {
    guard !finished else { return }
    if var sort, let cursor = CGEvent(source: nil) {
      if over { sort.restore(at: cursor, forward: CommandDrag.postRelease) }
      sort.returnToOrigin(.leftMouseUp, at: cursor, forward: CommandDrag.postRelease)
    }
    end(cancelled: true)
  }

  private func end(cancelled: Bool) {
    owner.commandDrag.sequence.end()
    finished = true
    locating?.cancel()
    if passThrough { owner.panel.ignoresMouseEvents = false }
    owner.commandDrag.returning = nil
    finish(cancelled)
    if revealed && (cancelled || !over) || owner.needsPolicyRefresh { owner.refreshPolicy() }
  }
}
