import AppKit

// Lock the axis on the first nonzero delta. One gesture can change tracks only once.
struct PlayerGesture {
  enum Action: Equatable { case volume(Float), command(Int) }
  private enum Phase { case waiting, vertical, horizontal(CGFloat), completed }
  private var phase = Phase.waiting

  mutating func update(_ event: NSEvent) -> Action? {
    guard event.momentumPhase.isEmpty else { return nil }
    return update(x: event.scrollingDeltaX, y: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                  began: event.phase.contains(.began) || event.phase.isEmpty)
  }

  mutating func update(x: CGFloat, y: CGFloat, precise: Bool, began: Bool) -> Action? {
    guard precise else { return y == 0 ? nil : .volume(y > 0 ? 0.025 : -0.025) }
    if began { phase = .waiting }
    if case .waiting = phase, x != 0 || y != 0 {
      phase = abs(x) > abs(y) ? .horizontal(0) : .vertical
    }
    switch phase {
    case .waiting, .completed: return nil
    case .vertical: return y == 0 ? nil : .volume(Float(max(-0.03, min(0.03, y / 600))))
    case .horizontal(let distance):
      let total = distance + x
      guard abs(total) >= 48 else { phase = .horizontal(total); return nil }
      phase = .completed
      return .command(total < 0 ? 4 : 5)
    }
  }
}
