import AppKit

// Test the production geometry without posting events or reading real windows.
func checkDisplayLayouts() {
  checkOccupiedBar()
  checkDividerMovement()
  checkPlacement()
  checkHostedRows()
  typealias Item = StatusRow.Item
  let main = MenuDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
  let primary = StatusLayout.Bar(display: main, divider: 2, selected: [100: 1])
  func bar(_ display: MenuDisplay, _ id: CGWindowID, wide: Bool) -> [Item] {
    let x = display.frame.maxX - 200, y = display.frame.minY
    let width: CGFloat = wide ? 10_000 : 8
    func item(_ offset: CGWindowID, _ pid: pid_t, _ x: CGFloat, _ width: CGFloat, visible: Bool = true) -> Item {
      .init(id: id + offset, frame: CGRect(x: x, y: y, width: width, height: 26), visible: visible, pid: pid)
    }
    return [item(0, 100, x - width - 24, 24, visible: !wide),
            item(1, 200, x - width, width), item(2, 300, x, 24)]
  }
  let start = bar(main, 1, wide: false)
  let folded = bar(main, 1, wide: true)
  for (x,y) in [(-1920, 0), (1440, 0), (-240, -1080), (-240, 900), (-1920, -180), (1440, 100)] {
    let other = MenuDisplay(id: 2, frame: CGRect(x: x, y: y, width: 1920, height: 1080), scale: 1)
    let displays = [main, other]
    let external = StatusLayout.Bar(display: other, divider: 12, selected: [100: 11])
    let peer = bar(other, 11, wide: false), hidden = bar(other, 11, wide: true)
    func plan(_ items: [Item], _ source: StatusLayout.Bar) -> StatusLayout? {
      StatusLayout(displays: displays, source: source, snapshot: .init(items: items), spacerPID: 200)
    }
    let before = start + peer, after = folded + hidden
    for source in [primary, external] {
      let layout = plan(before, source)!
      precondition(layout.left(in: .init(items: before)) == [100])
      precondition(layout.placed(100, expecting: [100], in: .init(items: before)))
      var lifted = before
      lifted[3] = Item(id: 11, frame: peer[0].frame.offsetBy(dx: -15, dy: 0), visible: true, pid: 100)
      precondition(!layout.placed(100, expecting: [100], in: .init(items: lifted)))
      precondition(layout.folded(in: .init(items: after.reversed()), committing: true))
      precondition(layout.dragEdge(in: .init(items: before), lifting: source.selected[100]!) != nil)
      var pending = before
      for index in [0, 3] {
        let target = before[index]
        pending[index] = Item(id: target.id, frame: target.frame.offsetBy(dx: 75, dy: 0), visible: true, pid: 100)
        if index == 0 { precondition(layout.left(in: .init(items: pending)) == nil) }
      }
      precondition(layout.left(in: .init(items: pending)) == [])
      func rejected(_ items: [Item]) {
        precondition(!layout.folded(in: .init(items: items), committing: true))
      }
      // The unselected item must stay in its own row, even if its y differs.
      let wrong = Item(id: 13, frame: hidden[0].frame.offsetBy(dx: -24, dy: 0), visible: false, pid: 300)
      rejected(folded + [hidden[0], hidden[1], wrong])
      rejected(folded + peer)
      rejected(Array(after.dropLast()))
      rejected(folded + bar(other, 21, wide: true))
      rejected(after + [hidden[2]])
      rejected(after + [Item(id: 19, frame: peer[2].frame.offsetBy(dx: 40, dy: 0), visible: true, pid: 400)])
      var spoof = after
      spoof[3].pid = 999
      rejected(spoof)
      precondition(plan(before + [peer[2]], source) == nil)
      precondition(plan(before + [Item(id: 99, frame: peer[0].frame.offsetBy(dx: -50, dy: 0),
                                        visible: true, pid: 100)], primary) == nil)
      let stray = Item(id: 13, frame: peer[0].frame.offsetBy(dx: -24, dy: 0), visible: true, pid: 300)
      let mixed = start + [peer[0], peer[1], stray]
      precondition(plan(mixed, source)?.left(in: .init(items: mixed)) == nil)
      precondition(layout.folded(in: .init(items: Array(after.dropLast()))))
    }

    // A single live row may be on either display. The same window numbers
    // appearing on another display mid-operation invalidate the old endpoints.
    let only = plan(peer, external)!
    precondition(only.folded(in: .init(items: hidden), committing: true))
    precondition(plan(peer, primary) == nil)
    precondition(only.dragEdge(in: .init(items: bar(main, 11, wide: false)), lifting: 11) == nil)
    let relocated = StatusRow(items: bar(main, 11, wide: true))
    precondition(!only.folded(in: relocated))
    precondition(only.followingMove(in: relocated)?.source.display == main)
    precondition(only.followingMove(in: .init(items: [relocated.items[0], relocated.items[1], hidden[2]])) == nil)
    precondition(only.followingMove(in: .init(items: bar(main, 21, wide: true))) == nil)
    precondition(plan(before, primary)?.left(in: .init(items: start)) == nil)
    precondition(StatusLayout.display(of: peer[0].frame, in: displays) == other)
    precondition(StatusLayout.display(of: peer[0].frame, in: displays + [other]) == nil)
    precondition(plan(start + [peer[2]], primary) == nil)
    if x == -1920 && y == 0 {
      let left = Item(id: 1, frame: CGRect(x: -100, y: 0, width: 24, height: 26), visible: false, pid: 100)
      let edge = Item(id: 2, frame: CGRect(x: -76, y: 0, width: 1316, height: 26), visible: true, pid: 200)
      let overlap = StatusRow(items: [left, edge, start[2]])
      precondition(!plan(start, primary)!.folded(in: overlap))
    }
  }
  print("PASS: shared menu bars, paired copies and active row on either screen across six layouts")
  print("PASS: cross-screen drift, ambiguous identity, lost neighbours and mistaken folds are rejected")
}

private func checkPlacement() {
  typealias Item = StatusRow.Item
  let screen = MenuDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
  let bar = StatusLayout.Bar(display: screen, divider: 2, selected: [100: 1])
  let edge = Item(id: 2, frame: CGRect(x: 1094, y: 0, width: 24, height: 24), visible: true, pid: 200)
  func row(_ x: CGFloat, visible: Bool = true) -> StatusRow {
    .init(items: [Item(id: 1, frame: CGRect(x: x, y: 0, width: 32, height: 24), visible: visible, pid: 100), edge])
  }
  let plan = StatusLayout(displays: [screen], source: bar, snapshot: row(1118), spacerPID: 200)!
  precondition(!plan.released(in: row(1118)))
  precondition(!plan.released(in: .init(items: Array(row(-3950, visible: false).items.prefix(1)))))
  precondition(plan.released(in: .init(items: Array(row(1118).items.prefix(1)))))
  precondition(plan.released(in: .init(items: [])))
  print("PASS: wait for our old divider to leave and surviving icons to return before adding another")
  precondition(plan.left(in: row(1047)) == [100])
  precondition(!plan.placed(100, expecting: [100], in: row(1047)))
  precondition(!plan.placed(100, expecting: [100], in: row(1062, visible: false)))
  precondition(!plan.placed(100, expecting: [100, 300], in: row(1062)))
  precondition(plan.placed(100, expecting: [100], in: row(1062)))
  let empty = CGRect(x: 0, y: 0, width: 35, height: 24)
  func dormant(_ rect: CGRect, _ visible: Bool, _ bundle: String?) -> Bool {
    Item(id: 3, frame: rect, visible: visible).isInputPlaceholder(owner: bundle)
  }
  let input = "com.apple.TextInputMenuAgent"
  precondition(dormant(empty, false, input))
  precondition(!dormant(empty, true, input) && !dormant(empty, false, nil))
  precondition(!dormant(empty.offsetBy(dx: -70, dy: 0), false, input))
  print("PASS: dormant input placeholder is ignored, every moved copy must land beside its divider")
}

private func checkDividerMovement() {
  let start = ContinuousClock.now
  let divider = CGRect(x: 1152, y: 0, width: 24, height: 30)
  var movement = StatusLayout.DividerMovement(from: divider, now: start)
  func sample(_ ms: Int, _ offset: CGFloat?) -> CGRect? {
    movement.settled(offset.map { divider.offsetBy(dx: $0, dy: 0) }, now: start + .milliseconds(ms))
  }
  precondition(sample(0, 0) == nil && sample(200, 0) == nil)
  precondition(sample(320, 24) == nil && sample(460, 31) == nil)
  precondition(sample(590, 32) == nil && sample(650, 32) == nil)
  precondition(sample(750, 32) == divider.offsetBy(dx: 32, dy: 0))
  precondition(sample(800, nil) == nil && sample(900, 32) == nil)
  precondition(sample(950, 32) == nil && sample(1700, 32) == nil)
  print("PASS: divider must move and settle after a slow slide, missing samples reset the wait")
}

// On Tahoe both copies of every status item can be hosted by Control Center.
// Keep a same-width neighbour next to the target throughout the move.
private func checkHostedRows() {
  typealias Item = StatusRow.Item
  let main = MenuDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
  let other = MenuDisplay(id: 2, frame: CGRect(x: -1280, y: 0, width: 1280, height: 800), scale: 1)
  let source = StatusLayout.Bar(display: main, divider: 1, selected: [100: 2])
  func row(_ screen: MenuDisplay, _ base: CGWindowID, left: Bool = false, folded: Bool = false) -> [Item] {
    let right = screen.frame.maxX - 232
    func item(_ offset: CGWindowID, _ x: CGFloat, _ width: CGFloat) -> Item {
      Item(id: base + offset, frame: CGRect(x: x, y: 0, width: width, height: 30),
           visible: x >= screen.frame.minX, pid: 385)
    }
    let width: CGFloat = folded ? 5016 : 24
    let edge = right - (left ? 32 : 64) - width
    return [item(0, edge, width), item(1, left ? edge - 32 : right - 32, 32),
            item(2, left ? right - 32 : right - 64, 32), item(3, right, 32)]
  }
  let initial = row(main, 1) + row(other, 11)
  func plan(_ items: [Item], host: pid_t? = 385) -> StatusLayout? {
    StatusLayout(displays: [main, other], source: source, snapshot: .init(items: items),
                 spacerPID: 200, controlCenterPID: host)
  }
  guard let layout = plan(initial.reversed()) else { fatalError("Control Center hosted rows not recognized") }
  precondition(layout.left(in: .init(items: initial)) == [])
  let moved = row(main, 1, left: true) + row(other, 11, left: true)
  precondition(layout.left(in: .init(items: moved)) == [100])
  let hidden = row(main, 1, left: true, folded: true) + row(other, 11, left: true, folded: true)
  precondition(layout.folded(in: .init(items: hidden), committing: true))
  let switched = row(other, 1, left: true, folded: true) + row(main, 11, left: true, folded: true)
  let migrated = layout.followingMove(in: .init(items: switched))
  precondition(migrated?.source.display == other)
  precondition(migrated?.followingMove(in: .init(items: hidden)) == layout)
  precondition(layout.followingMove(in: .init(items: Array(switched.dropLast()))) == nil)
  let sameBar = row(main, 1, left: true, folded: true) + row(main, 11, left: true, folded: true)
  precondition(layout.followingMove(in: .init(items: sameBar)) == nil)
  precondition(plan(initial, host: nil) == nil && plan(initial, host: 999) == nil)
  precondition(plan(Array(initial.dropLast())) == nil)
  var wrong = moved
  wrong[5] = Item(id: 13, frame: moved[5].frame, visible: true, pid: 385)
  wrong[6] = Item(id: 12, frame: moved[6].frame, visible: true, pid: 385)
  precondition(layout.left(in: .init(items: wrong)) == nil)
  var ambiguous = initial
  ambiguous[6] = Item(id: 13, frame: initial[5].frame, visible: true, pid: 385)
  precondition(plan(ambiguous) == nil)
  var mixed = initial
  mixed[5].pid = 999
  precondition(plan(mixed) == nil)
  print("PASS: hosted Tahoe rows retain target identities through reorder and offscreen fold")
}

// A second app has a wide separator and an existing item offscreen.
// Never infer that a newly offscreen item belongs to that app.
private func checkOccupiedBar() {
  typealias Item = StatusRow.Item
  let main = MenuDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
  let other = MenuDisplay(id: 2, frame: CGRect(x: -1280, y: 0, width: 1280, height: 800), scale: 1)
  func row(_ dx: CGFloat, _ base: CGWindowID, shifted: CGFloat = 0) -> [Item] {
    func item(_ id: CGWindowID, _ x: CGFloat, _ width: CGFloat, _ visible: Bool) -> Item {
      Item(id: base + id, frame: CGRect(x: dx + x, y: 0, width: width, height: 30), visible: visible, pid: 91)
    }
    return [item(1, -3902 - shifted, 32, false), item(2, -3870 - shifted, 5016, false),
            item(3, 1146, 32, true), item(4, 1178, 32, true)]
  }
  let front = row(0, 0)
  let initial = StatusRow(items: front)
  let edge = CGPoint(x: 1162, y: 0)
  let bounds = CGRect(x: 1145, y: 3, width: 34, height: 24)
  precondition(initial.hostedSlot(at: edge, on: main, host: 91) == front[2])
  precondition(initial.hostedSlot(at: edge, on: main, host: 32) == nil)
  precondition(initial.hostedSlot(at: edge, on: other, host: 91) == nil)
  precondition(initial.hostedSlot(at: .init(x: 1044, y: 0), on: main, host: 91) == nil)
  precondition(initial.hostedSlot(at: .init(x: 1162, y: 30), on: main, host: 91) == nil)
  precondition(initial.item(at: bounds) == front[2])
  let duplicate = Item(id: 5, frame: front[2].frame, visible: true, pid: 91)
  precondition(StatusRow(items: front + [duplicate]).hostedSlot(at: edge, on: main, host: 91) == nil)
  let replaced = StatusRow(items: [duplicate])
  precondition(replaced.hostedSlot(at: edge, on: main, host: 91) != front[2])
  let shifted = Item(id: front[2].id, frame: front[2].frame.offsetBy(dx: 1, dy: 0), visible: true, pid: 91)
  precondition(StatusRow(items: [shifted]).hostedSlot(at: edge, on: main, host: 91) != front[2])
  for displays in [[main], [main, other]] {
    let items = front + (displays.count > 1 ? row(-1440, 10) : [])
    let baseline = StatusRow(items: items)
    let reserved = StatusRow.Reservation(in: baseline, displays: displays)!
    precondition(reserved.offset == 294)
    let moved = row(0, 0, shifted: 5016) + (displays.count > 1 ? row(-1440, 10, shifted: 5016) : [])
    let visible = reserved.remaining(in: StatusRow(items: moved))!
    precondition(visible.items == moved.filter(\.visible))
    precondition(reserved.remaining(in: StatusRow(items: Array(moved.dropFirst()))) == nil)
    var changed = moved
    changed[0] = Item(id: 1, frame: moved[0].frame, visible: false, pid: 92)
    precondition(reserved.remaining(in: .init(items: changed)) == nil)
    changed[0] = Item(id: 1, frame: bounds, visible: true, pid: 91)
    precondition(reserved.remaining(in: .init(items: changed)) == nil)
    let extra = Item(id: 99, frame: moved[0].frame, visible: false, pid: 91)
    precondition(reserved.remaining(in: .init(items: moved + [extra]))?[99] == extra)
  }
  precondition(StatusRow.Reservation(in: .init(items: Array(front.dropFirst(2))), displays: [main]) == nil)
  print("PASS: Tahoe edge hit requires one visible hosted window on the origin display")
  print("PASS: a pre-existing hidden region is isolated by IDs and owners on one or two displays")
}
