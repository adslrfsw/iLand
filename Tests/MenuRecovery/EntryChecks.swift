import AppKit

@MainActor private func checkSnapshotColors() {
  func render(_ gray: CGFloat, alpha: CGFloat = 1, badge: Bool = false) -> [UInt8] {
    let source = IconResources.bitmap(32, 32)!
    source.setFillColor(red: gray, green: gray, blue: gray, alpha: alpha)
    source.fill(CGRect(x: 8, y: 8, width: 16, height: 16))
    if badge {
      source.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
      source.fill(CGRect(x: 8, y: 8, width: 2, height: 2))
    }
    let png = MenuSnapshot.encode(source.makeImage()!, scale: 2)!
    let image = MenuSnapshot.image(png)!
    let output = IconResources.bitmap(32, 32)!
    output.scaleBy(x: 2, y: 2)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: output, flipped: false)
    image.draw(in: CGRect(origin: .zero, size: image.size))
    NSGraphicsContext.restoreGraphicsState()
    return Array(UnsafeBufferPointer(start: output.data!.assumingMemoryBound(to: UInt8.self), count: 4096))
  }

  let center = (16 * 32 + 16) * 4
  let white = render(1)
  precondition(white[center] == 255 && white[3] == 0)
  precondition(render(0) == white && render(0.15) == white)
  precondition(render(0.1, alpha: 0.6) == render(1, alpha: 0.6))
  precondition((120...136).contains(render(0.5)[center]))
  let marked = render(0, badge: true)
  precondition(marked[center] == 0 && marked[center + 3] == 255)
  precondition(stride(from: 0, to: marked.count, by: 4).contains {
    marked[$0] > 240 && marked[$0 + 1] < 16 && marked[$0 + 2] < 16
  })
  print("PASS: snapshot colors, small badges, dark glyph contrast and transparency")
}

@MainActor func checkEntryStorage(_ prefs: UserDefaults) async throws {
  checkSnapshotColors()
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let previous = Extra(bundle: "test.previous", name: "Previous", key: nil, value: "", builtin: nil)
  let next = Extra(bundle: "test.next", name: "Next", key: nil, value: "", builtin: nil)
  func makeOwner(_ name: String, policy: RecordingPolicy) -> Launcher {
    let owner = Launcher(defaults: prefs, hiding: .system(policy))
    owner.store = root.appending(path: name).appending(path: "items.json")
    owner.safety.load(beside: owner.store)
    owner.expanded = true
    owner.status.isHidden = true
    owner.runningBundles = { [] }
    owner.recovery.updateAccess(true)
    return owner
  }

  let ctx = IconResources.bitmap(60, 48)!
  ctx.setFillColor(gray: 0, alpha: 1)
  ctx.fillEllipse(in: CGRect(x: 12, y: 6, width: 36, height: 36))
  var captured = previous
  captured.snapshotPNG = MenuSnapshot.encode(ctx.makeImage()!, scale: 2)
  precondition(captured.snapshotPNG != nil && captured.sameItem(as: previous))
  let sample = makeOwner("snapshot", policy: RecordingPolicy())
  sample.loadEntries()
  sample.completeDrop(captured)
  sample.loadEntries()
  sample.rebuild()
  precondition(sample.entries.onlyElement?.snapshotPNG == captured.snapshotPNG)
  precondition(sample.buttons.onlyElement?.image?.size == NSSize(width: 30, height: 24))
  sample.manage(captured, remove: true)
  sample.loadEntries()
  precondition(sample.entries.isEmpty)
  sample.recovery.stop()
  ctx.fill(CGRect(x: 0, y: 0, width: 60, height: 48))
  precondition(MenuSnapshot.encode(ctx.makeImage()!, scale: 2) == nil)
  precondition(MenuSnapshot.image("bad image") == nil)
  print("PASS: selected transparent glyph survives reload and leaves with its entry")

  let policy = RecordingPolicy()
  let owner = makeOwner("corrupt", policy: policy)
  try FileManager.default.createDirectory(at: owner.store.deletingLastPathComponent(),
                                          withIntermediateDirectories: true)
  let valid = try JSONEncoder().encode([previous])
  let damaged = valid.dropLast() + Data(#",{"bundle":"incomplete"}]"#.utf8)
  try damaged.write(to: owner.store)
  owner.loadEntries()
  owner.completeDrop(next)
  let retained = try Data(contentsOf: owner.store)
  precondition(retained == damaged && owner.entries.isEmpty && owner.buttons.isEmpty)
  precondition(policy.requests.isEmpty && owner.hidingIssue != nil)
  try valid.write(to: owner.store, options: .atomic)
  owner.loadEntries()
  owner.rebuild()
  precondition(owner.hidingIssue == nil && owner.entries.map(\.name) == ["Previous"])
  owner.completeDrop(next)
  await wait("apply after recovery") { policy.hidden == [next.bundle] }
  let restored = try JSONDecoder().decode([Extra].self, from: Data(contentsOf: owner.store))
  precondition(restored.map(\.name) == ["Previous", "Next"] && restored.map(\.managed) == [nil, true])
  owner.recovery.stop()
  print("PASS: unreadable records survive a drop and a repaired file preserves previous order")

  let changed = makeOwner("restored", policy: RecordingPolicy())
  changed.loadEntries()
  precondition(changed.save([next]))
  try valid.write(to: changed.store, options: .atomic)
  changed.completeDrop(previous)
  let external = try Data(contentsOf: changed.store)
  precondition(external == valid && changed.hidingIssue != nil)
  changed.loadEntries()
  precondition(changed.entries.map(\.name) == ["Previous"])
  print("PASS: a file restored during the session is protected until it has been read")

  for mode in ["supported", "shortcut", "paused"] {
    let policy = RecordingPolicy()
    policy.supports = { _ in mode != "shortcut" }
    let owner = makeOwner(mode, policy: policy)
    owner.loadEntries()
    if mode == "paused" { owner.setHidingPaused(true) }
    let guide = FirstRunGuide(owner, defaults: prefs)
    owner.guide = guide
    guide.go(to: .collect)
    // Observe the actual file when the first button for each new row is presented.
    let url = owner.store
    var rows = [IslandButton]()
    var stored = [Bool?]()
    owner.runningBundles = { [weak owner] in
      if let button = owner?.buttons.first, rows.last !== button {
        rows.append(button)
        let data = try! Data(contentsOf: url)
        stored.append(try! JSONDecoder().decode([Extra].self, from: data)[0].managed)
      }
      return [next.bundle]
    }
    owner.completeDrop(next)
    await wait("finish adding") { !owner.updatingPolicy }
    let expected: Bool? = mode == "supported" ? true : nil
    precondition(stored == [expected] && rows.count == 1 && guide.collected)
    precondition(policy.hidden == (expected == true ? [next.bundle] : []))
    if mode == "paused" { precondition(owner.safety.pauseReason == .manual) }
    owner.recovery.stop()
  }
  print("PASS: one final saved row on first drop, including shortcuts and manual pause")

  for state in ["active", "paused", "active?"] {
    let policy = RecordingPolicy()
    let owner = makeOwner("session-" + state, policy: policy)
    owner.loadEntries()
    var saved = previous
    saved.managed = true
    precondition(owner.save([saved]))
    let marker = owner.store.deletingLastPathComponent().appending(path: "menu-session")
    try Data(state.utf8).writeMenuFile(to: marker)
    owner.safety.load(beside: owner.store)
    owner.refreshPolicy()
    owner.recovery.updateAccess(false)
    precondition(!owner.canRetryDrop)
    owner.recovery.updateAccess(true)
    owner.completeDrop(nil)
    policy.supports = { _ in false }
    owner.completeDrop(previous)
    let retained = try String(contentsOf: marker, encoding: .utf8)
    precondition(retained == state && policy.requests.isEmpty)
    policy.supports = { _ in true }
    owner.completeDrop(previous)
    if state == "active" {
      await wait("explicit drop after interruption") { policy.hidden == [previous.bundle] }
      precondition(owner.entries.count == 1 && owner.safety.reason == nil)
    } else {
      let after = try String(contentsOf: marker, encoding: .utf8)
      precondition(after == state && owner.safety.reason != nil && policy.requests.isEmpty)
    }
    owner.recovery.stop()
  }
  print("PASS: only a valid explicit drop resumes interrupted hiding, preserving manual and unknown markers")

  let restartedPolicy = RecordingPolicy()
  let restarted = makeOwner("empty-interruption", policy: restartedPolicy)
  restarted.loadEntries()
  let marker = restarted.store.deletingLastPathComponent().appending(path: "menu-session")
  try Data("active".utf8).writeMenuFile(to: marker)
  restarted.safety.load(beside: restarted.store)
  restarted.completeDrop(next)
  await wait("new drop after interruption") { restartedPolicy.hidden == [next.bundle] }
  precondition(restarted.entries.onlyElement?.managed == true)
  restarted.recovery.stop()
  print("PASS: first drop after an interruption can start an empty collection")

  let failedPolicy = RecordingPolicy()
  let failed = makeOwner("blocked", policy: failedPolicy)
  let guide = FirstRunGuide(failed, defaults: prefs)
  failed.guide = guide
  guide.go(to: .collect)
  try Data().write(to: failed.store.deletingLastPathComponent())
  failed.completeDrop(next)
  precondition(failed.entries.isEmpty && failed.buttons.isEmpty && !guide.collected)
  precondition(failedPolicy.requests.isEmpty && !failed.updatingPolicy)
  print("PASS: a failed write cannot collect, rebuild or request hiding")
}
