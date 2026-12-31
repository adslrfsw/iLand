import AppKit

@MainActor func checkMenuClicks(_ owner: Launcher, policy: RecordingPolicy) async {
  let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
  let popup = CGRect(x: 450, y: 40, width: 180, height: 140)
  let original = [1: bounds]
  var observation = MenuBridge.PopupObservation(old: original, bounds: bounds)
  observation.observe([1: bounds.offsetBy(dx: 1, dy: 0), 2: popup.offsetBy(dx: 1300, dy: 0)])
  precondition(!observation.confirmed)
  observation.observe([1: bounds, 3: popup])
  observation.observe(original)
  precondition(observation.confirmed)
  var closing = MenuBridge.PopupObservation(old: [1: bounds, 3: popup], bounds: bounds)
  closing.observe(original)
  precondition(closing.confirmed)
  print("PASS: retain a brief popup or dismissal without counting movement or another screen's popup")

  typealias Overflow = MenuBridge.OpenedOverflow
  var presses = 0
  var visible = false
  func toggle() -> AXError {
    presses += 1
    visible.toggle()
    return .cannotComplete
  }
  let existing = Overflow((true, toggle)) { (true, toggle) }
  precondition(existing == nil && presses == 0)
  let opened = Overflow((false, toggle)) { (visible, toggle) }!
  let confirmed = await opened.confirmExpansion()
  precondition(confirmed && visible && presses == 1)
  opened.close()
  opened.close()
  precondition(!visible && presses == 2)
  let lost = Overflow((false, toggle)) { nil }!
  lost.close()
  precondition(presses == 3)
  print("PASS: preserve an existing expansion, undo only our own once, leave an unknown arrow alone")

  visible = false
  let interrupted = Overflow((false, toggle)) { (visible, toggle) }!
  let task = Task { await interrupted.confirmExpansion() }
  task.cancel()
  let accepted = await task.value
  precondition(!accepted && !visible && presses == 5)
  let delayed = Overflow((false, toggle)) { nil }!
  let timedOut = await delayed.confirmExpansion()
  precondition(!timedOut && presses == 6)
  print("PASS: cancellation restores the original arrow and a timeout never retries an unknown target")

  owner.safety.load(beside: owner.store)
  let entry = Extra(bundle: "test.iland.click", name: "Click", key: nil, value: "", builtin: nil, managed: true)
  owner.runningBundles = { [entry.bundle] }
  owner.status.isHidden = true
  owner.expanded = true
  owner.pinned = true
  owner.recovery.updateAccess(true)
  let screens = NSScreen.screens
  owner.attach(to: screens[0])
  precondition(owner.save([entry]))
  owner.refreshPolicy()
  await wait("apply before switching displays") { policy.hidden == [entry.bundle] }
  let requests = policy.requests.count
  let generation = owner.recovery.generation
  owner.open(owner.buttons[0])
  let first = owner.menuAction!
  precondition(first.isCurrent && first.anchor != nil && owner.busy)
  owner.openOriginal(owner.buttons[0])
  precondition(owner.menuAction === first)
  owner.recovery.selectDisplay(screens[0])
  precondition(first.isCurrent)
  if screens.count > 1 {
    let other = screens[1].displayBounds!
    let slot = CGRect(x: other.midX, y: other.minY + 4, width: 24, height: 24)
    precondition(first.bindSourceBar(for: slot.offsetBy(dx: 0, dy: 200)) == nil)
    precondition(first.bindSourceBar(for: slot) == other)
    precondition(first.anchor != nil && first.popupAnchor == nil)
    precondition(first.bounds == screens[0].displayBounds && first.isCurrent)
    precondition(first.bindSourceBar(for: slot) == nil)
    print("PASS: pin a unique source bar separately while preserving the island display")
    owner.recovery.selectDisplay(screens[1])
    precondition(!first.isCurrent && owner.recovery.generation == generation)
    precondition(policy.hidden == [entry.bundle] && policy.requests.count == requests)
    await wait("old display click cancelled") { owner.menuAction == nil && !owner.busy }
    precondition(owner.status.isHidden)
    print("PASS: switching screens cancels the old click only, without resetting hiding")
  } else {
    owner.recovery.cancelInteraction()
    await wait("cancel first click") { owner.menuAction == nil }
  }
  owner.openOriginal(owner.buttons[0])
  let second = owner.menuAction!
  precondition(second.anchor == nil && second.isCurrent)
  owner.recovery.updateAccess(false)
  precondition(!second.isCurrent)
  await wait("cancel original click") { !owner.busy && owner.menuAction == nil }
  precondition(policy.hidden.isEmpty && owner.status.stringValue == "收纳已暂停，请在辅助功能中允许 iLand")
  print("PASS: same-screen selection, single click tracking and cancellation on revocation")
}
