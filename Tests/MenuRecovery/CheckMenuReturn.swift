import AppKit

// No global event tap or live mouse events. Record the exact sequence the
// system would receive when the user continues dragging across the row.
@MainActor func checkMenuReturn(_ prefs: UserDefaults) async {
  let screen = NSScreen.screens[0]
  let entry = Extra(bundle: "test.return", name: "Sample", key: nil, value: "", builtin: nil, managed: true)
  let source = CGPoint(x: screen.frame.maxX - 180, y: 12)
  let row = CGPoint(x: source.x + 48, y: 12)
  let outside = CGPoint(x: row.x, y: 140)
  for mode in ["drop", "cancel", "quick", "mismatch", "retry", "reset"] {
    let policy = RecordingPolicy()
    let owner = Launcher(defaults: prefs, hiding: .system(policy))
    owner.attach(to: screen)
    owner.commandDrag.owner = owner
    owner.recovery.updateAccess(true)
    _ = await policy.apply([entry.bundle, "other"])
    var events = [CGEvent]()
    var completed = [Bool]()
    var native = false
    var attempts = 0
    let session = MenuReturn(owner: owner, entry: entry, screen: screen,
      locate: { _, _ in source }, matches: { _, point in
        attempts += 1
        return mode != "mismatch" && (mode != "retry" || attempts > 1) && point == source
      },
      update: { _, _, live in native = live }, finish: { completed.append($0) })
    func record(_ event: CGEvent) { events.append(event) }
    func send(_ type: CGEventType, _ point: CGPoint) -> Bool {
      let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
      event.flags = .maskCommand
      return owner.commandDrag.handle(event, post: record, forward: record)
    }
    let ready = session.begin()
    if mode == "quick" {
      precondition(!send(.leftMouseUp, row))
      await ready.value
      precondition(events.isEmpty && !native && completed == [false])
      continue
    }
    await ready.value
    precondition(policy.hidden == ["other"])
    if mode == "reset" {
      owner.recovery.cancelInteraction()
      precondition(completed == [true] && events.isEmpty)
    } else if mode == "mismatch" {
      precondition(!send(.leftMouseDragged, row) && !send(.leftMouseUp, row))
      precondition(events.isEmpty && !native && completed == [false])
    } else {
      if mode == "retry" {
        precondition(!send(.leftMouseDragged, row) && !native && completed.isEmpty)
        await wait("hit test recovers during the same drag") {
          _ = send(.leftMouseDragged, row)
          return native
        }
      }
      precondition(!send(.leftMouseDragged, row) && native)
      precondition(!send(.leftMouseDragged, CGPoint(x: row.x + 8, y: row.y)))
      precondition(completed.isEmpty && owner.commandDrag.returning === session)
      precondition(events.count == 2 && events[0].type == .leftMouseUp && events[0].location == row)
      precondition(events[1].type == .leftMouseDown && events[1].location == source)
      if mode != "cancel" {
        precondition(!send(.leftMouseUp, row) && completed == [false] && events.count == 2)
      } else {
        precondition(send(.leftMouseDragged, outside) && !native && send(.leftMouseUp, outside))
        await wait("return cancelled at original position") { events.count == 6 }
        precondition(events[2].type == .leftMouseDragged && events[2].location == source)
        precondition(events[4].type == .leftMouseUp && events[4].location == source)
      }
    }
    precondition(owner.commandDrag.returning == nil)
    owner.recovery.stop()
  }
  print("PASS: island to menu bar handoff, original slot, cancellation, early release, mismatch and reset")
}

@MainActor func checkMenuDragSequence(_ prefs: UserDefaults) async throws {
  func press(_ id: Int64, _ sequence: MenuDragSequence) -> Int64 {
    let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                       mouseCursorPosition: CGPoint(x: 400, y: 20), mouseButton: .left)!
    down.setIntegerValueField(.mouseEventNumber, value: id)
    sequence.begin(down)
    return down.getIntegerValueField(.mouseEventNumber)
  }
  let sequence = MenuDragSequence(defaults: prefs, session: "first")
  precondition(press(21, sequence) == 21)
  sequence.record(21, sustained: false)
  precondition(press(22, sequence) == 22)
  sequence.record(22, sustained: true)
  sequence.end()
  let restored = MenuDragSequence(defaults: prefs, session: "first")
  precondition(press(23, restored) == 22)
  for kind in [CGEventType.leftMouseDragged, .leftMouseUp] {
    let point = CGPoint(x: 345, y: 21)
    let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point, mouseButton: .left)!
    event.setIntegerValueField(.mouseEventNumber, value: 23)
    let timestamp = event.timestamp
    restored.apply(to: event)
    precondition(event.getIntegerValueField(.mouseEventNumber) == 22)
    precondition(event.location == point && event.type == kind && event.timestamp == timestamp)
  }
  restored.end()
  precondition(press(24, MenuDragSequence(defaults: prefs, session: "second")) == 24)
  precondition(press(25, MenuDragSequence(defaults: prefs, session: nil)) == 25)
  precondition(press(26, restored) == 22)
  restored.record(22, sustained: false)
  precondition(press(27, restored) == 27)
  precondition(MenuGlyphs.dragOffset(bundle: "com.tencent.xinWeChat", width: 40) == 0)
  precondition(MenuGlyphs.dragOffset(bundle: "com.tencent.xinWeChat", width: 58) == -7)
  let sample = NSImage(size: CGSize(width: 16, height: 16), flipped: false) { _ in
    NSColor.white.withAlphaComponent(0.5).setFill()
    CGRect(x: 4, y: 0, width: 4, height: 16).fill()
    NSColor.white.setFill()
    CGRect(x: 8, y: 0, width: 4, height: 16).fill()
    return true
  }
  let overlay = MenuDragOverlay(image: MenuGlyphs.rasterize(sample, scale: 2), top: 900, height: 38)
  let view = overlay.panel.contentView!.subviews[0] as! NSImageView
  let rep = NSBitmapImageRep(cgImage: view.image!.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
  precondition(rep.pixelsWide == 32 && view.image!.size == sample.size)
  let center = rep.colorAt(x: 18, y: 12)!
  let edge = rep.colorAt(x: 10, y: 12)!
  precondition(rep.colorAt(x: 2, y: 12)!.alphaComponent == 0)
  precondition(edge.alphaComponent == 1 && edge.redComponent < center.redComponent)
  precondition(center.alphaComponent == 1 && center.redComponent > 0.85)
  let panel = overlay.panel
  precondition(panel.ignoresMouseEvents && panel.level.rawValue > NSWindow.Level.popUpMenu.rawValue + 1 && !panel.isVisible)
  overlay.align(to: CGRect(x: 876, y: -41, width: 48, height: 80))
  precondition(panel.frame.midX == 900 && panel.frame.midY == 881 && panel.isVisible)
  precondition(panel.contentView?.subviews.first?.frame.midY == 14.5)
  overlay.align(to: CGRect(x: 802, y: -41, width: 48, height: 80))
  precondition(panel.frame.midX == 826 && panel.frame.midY == 881)
  let down = CGPoint(x: 826, y: 20)
  overlay.move(to: CGPoint(x: 822, y: 20), from: down)
  precondition(panel.frame.midX == 826 && !overlay.following)
  overlay.move(to: CGPoint(x: 816, y: 20), from: down)
  // The native window can report its previous lift position after the
  // pointer already crossed the threshold. Don't rewind an active drag.
  let stale = CGRect(x: 799, y: -41, width: 48, height: 80)
  overlay.align(to: stale)
  precondition(panel.frame.midX == 816 && overlay.following)
  overlay.move(to: CGPoint(x: 817, y: 20), from: down)
  await wait("pointer reversal") { panel.frame.midX == 817 && overlay.following }
  try await Task.sleep(for: .milliseconds(50))
  overlay.align(to: stale)
  precondition(panel.frame.midX == 823)
  overlay.move(to: CGPoint(x: 815, y: 34), from: down)
  precondition(panel.frame.midX == 823 && !overlay.following)
  overlay.move(to: CGPoint(x: 809, y: 20), from: down)
  overlay.hide()
  try await Task.sleep(for: .milliseconds(20))
  precondition(!panel.isVisible)
  print("PASS: native drag overlay position, click-through and removal")
  print("PASS: verified menu drag number, session isolation, original coordinates and recovery")
}
