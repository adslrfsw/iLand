import AppKit

@MainActor func checkOverflow(_ owner: Launcher, _ policy: RecordingPolicy) async throws {
  let bounds = CGRect(x: -1280, y: -200, width: 1280, height: 800)
  let display = MenuDisplay(id: 2, frame: bounds, scale: 2)
  func slot(_ id: CGWindowID, _ x: CGFloat, _ visible: Bool, width: CGFloat = 32) -> StatusRow.Item {
    StatusRow.Item(id: id, frame: CGRect(x: x, y: bounds.minY, width: width, height: 30),
      visible: visible, pid: 12)
  }
  let visible = slot(1, -30, true, width: 30)
  let hidden = slot(2, -350, false)
  let foreign = slot(3, -2000, false, width: 1400)
  let parked = slot(4, -2032, false)
  let row = StatusRow(items: [visible, hidden, foreign, parked, slot(5, 20, false)])
  precondition(MenuOverflow.slots(in: row, on: display).items == [hidden])
  precondition(MenuOverflow.slots(in: StatusRow(items: [hidden]), on: display).items.isEmpty)
  let acrossDisplays = StatusRow(items: [visible, hidden, slot(7, -300, false, width: 2000)])
  precondition(MenuOverflow.slots(in: acrossDisplays, on: display).items.isEmpty)
  let moving = StatusRow(items: [visible, hidden, slot(6, -345, true)])
  precondition(MenuOverflow.slots(in: moving, on: display).items.isEmpty)
  print("PASS: overflow uses the target display and rejects parked, ambiguous and invisible rows")

  let arrow = CGRect(x: -585, y: -199, width: 18, height: 27)
  precondition(MenuOverflow.folded(slot(7, -599, false).frame, behind: arrow, in: bounds))
  precondition(!MenuOverflow.folded(slot(8, -560, true).frame, behind: arrow, in: bounds))
  precondition(!MenuOverflow.folded(parked.frame, behind: arrow, in: bounds))
  print("PASS: folded system slots end at the arrow on the same menu bar")

  func extra(_ bundle: String) -> Extra {
    Extra(bundle: bundle, name: bundle, key: nil, value: "", builtin: nil)
  }
  let pinned = [extra("first"), extra("offline"), extra("last")]
  let item = MenuOverflow(entry: extra("overflow"), pid: 123, display: display,
    node: AXUIElementCreateApplication(123), window: hidden.id)
  owner.runningBundles = { ["first", "last", "overflow"] }
  owner.attach(to: NSScreen.main!)
  owner.status.isHidden = true
  precondition(owner.save(pinned))
  _ = await policy.apply(["managed"])
  precondition(owner.overflowExclusions == ["first", "offline", "last", "managed"])
  let data = try Data(contentsOf: owner.store)
  let original = owner.buttons[0]
  owner.showOverflow([item])
  precondition(owner.buttons[0] === original)
  precondition(owner.icons.active == [0, 2, 3] && owner.buttons[3].overflow == item)
  precondition(owner.icons.moving(owner.entries, from: 0, to: 3) == nil)
  precondition(owner.icons.moving(owner.entries, from: 3, to: 2) == nil)
  let moved = owner.icons.moving(owner.entries, from: 0, to: 2)
  precondition(moved?.map(\.bundle) == ["last", "offline", "first"])
  owner.clearOverflow()
  let after = try Data(contentsOf: owner.store)
  precondition(owner.icons.active == [0, 2] && data == after && policy.requests == [["managed"]])
  print("PASS: overflow shortcuts leave hiding, offline slots and saved order untouched")
}
