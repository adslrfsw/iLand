import AppKit

// Capture the window identities while the spacer is narrow. After expansion
// the spacer itself may span several displays, and its neighbours are offscreen.
struct StatusLayout: Equatable {
  struct Bar: Equatable {
    let display: MenuDisplay
    let divider: CGWindowID
    let selected: [pid_t: CGWindowID]
  }

  // The divider slides right to make space for the lifted icon. On Tahoe
  // the slide alone can use the old 600 ms budget. Require a stable interval
  // after movement, even when the window server is slow to deliver samples.
  struct DividerMovement {
    let deadline: ContinuousClock.Instant
    private let startX: CGFloat
    private var previous: CGRect?
    private var since: ContinuousClock.Instant?

    init(from frame: CGRect, now: ContinuousClock.Instant = .now) {
      startX = frame.minX
      deadline = now + .milliseconds(1600)
    }

    mutating func settled(_ frame: CGRect?, now: ContinuousClock.Instant = .now) -> CGRect? {
      if frame != previous {
        previous = frame
        since = now
      }
      guard let frame, frame.minX > startX + 1, let since,
        now - since >= .milliseconds(150), now <= deadline else { return nil }
      return frame
    }
  }

  let displays: [MenuDisplay]
  var source: Bar { bars[0] }
  private var bars: [Bar]
  private var membership: [CGWindowID: CGDirectDisplayID]
  private let owners: [CGWindowID: pid_t]

  static func display(of frame: CGRect, in displays: [MenuDisplay]) -> MenuDisplay? {
    displays.filter {
      abs($0.frame.minY - frame.minY) <= 1 && $0.frame.insetBy(dx: 0, dy: -1).contains(frame)
    }.onlyElement
  }

  init?(displays: [MenuDisplay], source: Bar, snapshot: StatusRow, spacerPID: pid_t,
        controlCenterPID: pid_t? = nil) {
    guard displays.contains(source.display), !source.selected.isEmpty,
      Set(source.selected.values).count == source.selected.count,
      !source.selected.values.contains(source.divider) else { return nil }
    self.displays = displays
    guard displays.count > 1 else {
      bars = [source]
      membership = [:]
      owners = [:]
      return
    }
    guard Set(displays.map(\.id)).count == displays.count else { return nil }
    var membership = [CGWindowID: CGDirectDisplayID]()
    var owners = [CGWindowID: pid_t]()
    for item in snapshot.items {
      guard item.visible, item.pid > 0, membership[item.id] == nil,
        let display = Self.display(of: item.frame, in: displays) else { return nil }
      membership[item.id] = display.id
      owners[item.id] = item.pid
    }
    guard membership[source.divider] == source.display.id,
      source.selected.values.allSatisfy({ membership[$0] == source.display.id }) else { return nil }
    self.membership = membership
    self.owners = owners
    var bars = [source]
    let live = snapshot.items.filter { membership[$0.id] == source.display.id }
    for display in displays where display != source.display {
      let items = snapshot.items.filter { membership[$0.id] == display.id }
      if items.isEmpty { continue }
      if let host = controlCenterPID, owners[source.divider] == host {
        guard let bar = Self.hostedCopy(of: source, in: live, on: display, items: items, host: host)
        else { return nil }
        bars.append(bar)
        continue
      }
      guard let peer = items.filter({ $0.pid == spacerPID }).onlyElement,
        let edge = snapshot[source.divider], abs(peer.frame.width - edge.frame.width) <= 1
      else { return nil }
      var selected = [pid_t: CGWindowID]()
      for pid in source.selected.keys {
        guard let copy = items.filter({ $0.pid == pid }).onlyElement else { return nil }
        selected[pid] = copy.id
      }
      bars.append(Bar(display: display, divider: peer.id, selected: selected))
    }
    self.bars = bars
  }

  // Tahoe's Control Center owns both the real windows and their replicas.
  // Require a bijection of the entire right-anchored strip, including the new
  // divider. Freeze the IDs before moving anything. The move must then put
  // exactly those same IDs across each divider before we can expand it.
  private static func hostedCopy(of source: Bar, in live: [StatusRow.Item], on display: MenuDisplay,
                                 items: [StatusRow.Item], host: pid_t) -> Bar? {
    guard live.count == items.count, host > 0 else { return nil }
    var copies = [CGWindowID: CGWindowID]()
    var used = Set<CGWindowID>()
    for item in live {
      let offset = source.display.frame.maxX - item.frame.maxX
      guard item.pid == host, let copy = items.filter({
        $0.pid == host && abs(display.frame.maxX - $0.frame.maxX - offset) <= 1
          && abs($0.frame.width - item.frame.width) <= 1
      }).onlyElement, used.insert(copy.id).inserted else { return nil }
      copies[item.id] = copy.id
    }
    guard let edge = copies[source.divider] else { return nil }
    let selected = source.selected.compactMapValues { copies[$0] }
    guard selected.count == source.selected.count else { return nil }
    return Bar(display: display, divider: edge, selected: selected)
  }

  // A second check during a drag must allow the lifted item to move below
  // the top edge, but never allow the drop destination to migrate.
  func dragEdge(in snapshot: StatusRow, lifting id: CGWindowID) -> CGRect? {
    guard let edge = snapshot[source.divider], let lifted = snapshot[id],
      source.selected.values.contains(id),
      Self.display(of: edge.frame, in: displays) == source.display else { return nil }
    if displays.count > 1 {
      guard edge.visible, edge.pid == owners[edge.id], lifted.pid == owners[id],
        source.display.frame.contains(CGPoint(x: lifted.frame.midX, y: lifted.frame.midY))
      else { return nil }
      for bar in bars.dropFirst() {
        guard let peer = snapshot[bar.divider], peer.visible, peer.pid == owners[peer.id],
          Self.display(of: peer.frame, in: displays) == bar.display else { return nil }
      }
    }
    return edge.frame
  }

  func left(in snapshot: StatusRow) -> Set<pid_t>? {
    checked(snapshot, folded: false, strict: true)
  }

  // Removing an NSStatusItem returns before the system has put its
  // neighbours back. A quit application can already have lost its window.
  func released(in snapshot: StatusRow) -> Bool {
    bars.allSatisfy { bar in
      snapshot[bar.divider] == nil && bar.selected.values.allSatisfy { id in
        guard let item = snapshot[id] else { return true }
        return item.visible && Self.display(of: item.frame, in: displays) != nil
      }
    }
  }

  // A lifted window can already be left of the divider while the slot is
  // still empty. Wait for each copy to occupy its slot before folding.
  func placed(_ pid: pid_t, expecting selected: Set<pid_t>, in snapshot: StatusRow) -> Bool {
    guard selected.contains(pid), left(in: snapshot) == selected else { return false }
    return bars.allSatisfy { bar in
      guard let id = bar.selected[pid], let item = snapshot[id], item.visible,
        let edge = snapshot[bar.divider], edge.visible else { return false }
      return abs(item.frame.maxX - edge.frame.minX) <= 1
    }
  }

  func folded(in snapshot: StatusRow, committing: Bool = false) -> Bool {
    if displays.count == 1 {
      return snapshot.folded(Set(source.selected.values), behind: source.divider)
    }
    return checked(snapshot, folded: true, strict: committing) == Set(source.selected.keys)
  }

  // A focus change can carry the whole folded row to another screen without
  // changing window IDs. Only follow an intact, already committed row at rest.
  // Never retarget an outstanding drag or accept a partial migration.
  func followingMove(in snapshot: StatusRow) -> Self? {
    guard displays.count > 1 else { return nil }
    var next = self
    var destinations = [CGDirectDisplayID: CGDirectDisplayID]()
    for (index, bar) in bars.enumerated() {
      guard let edge = snapshot[bar.divider] else { return nil }
      let end = CGRect(x: edge.frame.maxX - 1, y: edge.frame.minY, width: 1, height: edge.frame.height)
      guard let display = Self.display(of: end, in: displays),
        !destinations.values.contains(display.id) else { return nil }
      destinations[bar.display.id] = display.id
      next.bars[index] = Bar(display: display, divider: bar.divider, selected: bar.selected)
    }
    guard next.bars != bars else { return nil }
    next.membership = membership.compactMapValues { destinations[$0] }
    return next.folded(in: snapshot, committing: true) ? next : nil
  }

  // All observed bars must agree on the logical items to the left. While
  // committing, also require every unselected window to survive on its screen.
  // At rest a newly launched or quit unrelated app can change the neighbours.
  private func checked(_ snapshot: StatusRow, folded: Bool, strict: Bool) -> Set<pid_t>? {
    if displays.count == 1 {
      guard let ids = snapshot.left(of: source.divider), ids.isSubset(of: source.selected.values)
      else { return nil }
      return Set(source.selected.compactMap { ids.contains($0.value) ? $0.key : nil })
    }
    var rows = [CGDirectDisplayID: [StatusRow.Item]]()
    var seen = Set<CGWindowID>()
    for item in snapshot.items {
      guard seen.insert(item.id).inserted else { return nil }
      if let id = membership[item.id] {
        guard owners[item.id] == item.pid else { return nil }
        rows[id, default: []].append(item)
      } else {
        guard !strict, let display = Self.display(of: item.frame, in: displays),
          bars.contains(where: { $0.display == display }) else { return nil }
        rows[display.id, default: []].append(item)
      }
    }
    guard !strict || seen.count == membership.count else { return nil }
    var common: Set<pid_t>?
    for bar in bars {
      let row = StatusRow(items: rows[bar.display.id] ?? [])
      let bounds = bar.display.frame
      // Control Center can mark the entire oversized divider offscreen even
      // when its right end is still inside this bar.
      guard let edge = row[bar.divider], edge.visible || (folded && edge.frame.width >= bounds.width),
        abs(edge.frame.minY - bounds.minY) <= 1,
        edge.frame.maxX > bounds.minX, edge.frame.maxX <= bounds.maxX,
        folded ? edge.frame.minX <= bounds.minX : bounds.contains(edge.frame),
        let ids = row.left(of: edge.id), ids.isSubset(of: bar.selected.values),
        bar.selected.values.allSatisfy({ seen.contains($0) }) else { return nil }
      for item in row.items where item.id != edge.id {
        if folded && ids.contains(item.id) {
          // Tahoe can report an item as on-screen even when its entire
          // window is parked beyond the desktop. Negative x alone proves nothing.
          guard abs(item.frame.minY - bounds.minY) <= 1, item.frame.maxX <= bounds.minX,
            !displays.contains(where: { $0.frame.intersects(item.frame) }) else { return nil }
        } else {
          guard item.visible, Self.display(of: item.frame, in: displays) == bar.display else { return nil }
        }
      }
      let pids = Set(bar.selected.compactMap { ids.contains($0.value) ? $0.key : nil })
      if let common, common != pids { return nil }
      common = pids
    }
    return common
  }
}

extension StatusRow {
  // Capture only the area already parked by another menu utility, before
  // creating our divider. Never classify newly hidden neighbours as parked.
  struct Reservation {
    let offset: CGFloat
    private let displays: [MenuDisplay]
    private let edges: [Item]
    private let owners: [CGWindowID: pid_t]

    init?(in row: StatusRow, displays: [MenuDisplay]) {
      var offsets = [CGFloat]()
      var boundaries = [Item]()
      for display in displays {
        let bar = display.frame
        let matches = row.items.filter {
          abs($0.frame.minY - bar.minY) <= 1 && $0.frame.width >= bar.width &&
            $0.frame.minX < bar.minX && $0.frame.maxX > bar.minX && $0.frame.maxX < bar.maxX
        }
        guard let boundary = matches.onlyElement, boundary.pid > 0 else { return nil }
        let right = row.items.filter {
          $0.visible && StatusLayout.display(of: $0.frame, in: displays) == display
        }.map(\.frame.minX).min()
        guard let right, abs(right - boundary.frame.maxX) <= 1 else { return nil }
        boundaries.append(boundary)
        offsets.append(bar.maxX - right)
      }
      guard let offset = offsets.first, offsets.allSatisfy({ abs($0 - offset) <= 1 }) else { return nil }
      self.offset = offset
      self.displays = displays
      edges = boundaries
      var captured = [CGWindowID: pid_t]()
      for item in row.items where boundaries.contains(item) || Self.parked(item, behind: boundaries, on: displays) {
        guard item.pid > 0, captured.updateValue(item.pid, forKey: item.id) == nil else { return nil }
      }
      owners = captured
    }

    private static func parked(_ item: Item, behind edges: [Item], on displays: [MenuDisplay]) -> Bool {
      !displays.contains { $0.frame.intersects(item.frame) } && edges.contains {
        abs(item.frame.minY - $0.frame.minY) <= 1 && item.frame.maxX <= $0.frame.minX + 1
      }
    }

    func remaining(in row: StatusRow) -> StatusRow? {
      let current = edges.compactMap { row[$0.id] }
      guard current.count == edges.count, zip(edges, current).allSatisfy({ old, new in
        abs(old.frame.width - new.frame.width) <= 1 && abs(old.frame.minY - new.frame.minY) <= 1 &&
          new.frame.maxX <= old.frame.maxX + 1
      }) else { return nil }
      var seen = Set<CGWindowID>()
      var remaining = [Item]()
      for item in row.items {
        guard let owner = owners[item.id] else { remaining.append(item); continue }
        guard item.pid == owner, seen.insert(item.id).inserted,
          current.contains(item) || Self.parked(item, behind: current, on: displays) else { return nil }
      }
      return seen.count == owners.count ? StatusRow(items: remaining) : nil
    }
  }
}
