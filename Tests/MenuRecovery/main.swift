import AppKit

// This child only writes the temporary marker. It never starts AppKit or
// activates a system policy. SIGKILL prevents a graceful cleanup path.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--interrupt" {
  let safety = MenuSafety()
  safety.load(beside: URL(filePath: CommandLine.arguments[2]))
  guard safety.arm() else { exit(2) }
  kill(getpid(), SIGKILL)
  exit(3)
}

@MainActor func wait(_ detail: String, for condition: () -> Bool) async {
  let deadline = ContinuousClock.now + .seconds(3)
  while !condition() {
    precondition(ContinuousClock.now < deadline, detail)
    try? await Task.sleep(for: .milliseconds(15))
  }
}

@MainActor func checkTemporaryPin(_ prefs: UserDefaults) async throws {
  let owner = Launcher(defaults: prefs, hiding: .system(RecordingPolicy()))
  owner.panel.contentView = owner.root
  owner.root.addSubview(owner.content)
  owner.expanded = true
  owner.status.isHidden = true
  owner.attach(to: NSScreen.main!)
  owner.layout(1)
  // Keep the pointer outside the test window without moving the user's cursor.
  owner.panel.setFrameOrigin(CGPoint(x: -100_000, y: -100_000))
  let pin = owner.header.pinButton
  owner.hover(false)
  pin.performClick(nil)
  precondition(owner.pinned && pin.state == .on && pin.toolTip == "取消固定")
  precondition(Launcher(defaults: prefs).header.pinButton.state == .off)
  try await Task.sleep(for: .milliseconds(360))
  precondition(owner.expanded)
  pin.performClick(nil)
  precondition(!owner.pinned && pin.state == .off && pin.toolTip == "固定展开")
  await wait("unpin restores auto-hide") { !owner.expanded }
  owner.finishAnimation()
  owner.pinned = true
  owner.finishAnimation()
  precondition(owner.expanded && pin.state == .on)
  print("PASS: temporary pin cancels pending collapse, follows settings and restores auto-hide")
}

@MainActor func checkPanelPlayback(_ prefs: UserDefaults) async throws {
  let owner = Launcher(defaults: prefs, hiding: .system(RecordingPolicy()))
  owner.panel.contentView = owner.root
  owner.root.addSubview(owner.content)
  owner.content.addSubview(owner.player)
  owner.status.isHidden = true
  owner.expanded = true
  owner.attach(to: NSScreen.main!)
  let idleWidth = owner.geometry.compact.width
  let first = try JSONDecoder().decode(Track.self, from: Data(#"{"title":"One","playing":true}"#.utf8))
  let paused = try JSONDecoder().decode(Track.self, from: Data(
    #"{"title":"One","playing":false,"playbackRate":0,"supportedCommands":[{"id":0}]}"#.utf8))
  let next = try JSONDecoder().decode(Track.self, from: Data(#"{"title":"Two","playing":true}"#.utf8))
  let compact = PlayerView()
  compact.positionCompact(in: CGRect(x: 0, y: 0, width: 330, height: 36))
  compact.display(first)
  let wave = compact.pulse.layer!.sublayers!.first as! CAShapeLayer
  // Core Animation discards a detached layer's animations at the next commit.
  let original = wave.animation(forKey: "pulse")!
  compact.display(first)
  precondition(wave.animation(forKey: "pulse") === original, "duplicate event restarted the waveform")
  compact.display(next)
  precondition(wave.animation(forKey: "pulse")! !== original)
  compact.display(nil)
  print("PASS: duplicate playback events preserve the waveform timeline and track changes restart it")
  owner.media.update(first)
  owner.switchSection()
  owner.finishAnimation()
  let playingWidth = owner.geometry.compact.width
  precondition(playingWidth > idleWidth && owner.showsPlayer)
  owner.media.update(paused)
  try await Task.sleep(for: .milliseconds(600))
  let player = owner.player
  let wing = owner.geometry.anchor.x + playingWidth / 2 - 18
  precondition(owner.media.showsCompactPlayer && owner.geometry.compact.width == playingWidth)
  precondition(owner.showsPlayer && player.compact.alphaValue == 1 && owner.hoverSection(at: wing) == .music)
  precondition(!player.pulse.isHidden && player.pulse.frame.width > 0)
  precondition(owner.pet.activity == .idle)
  var sent: Int?
  player.send = { sent = $0 }
  let play = player.subviews.compactMap { $0 as? NSButton }.first { $0.tag == 2 }!
  play.performClick(nil)
  precondition(sent == 0)
  owner.media.update(first)
  precondition(!player.pulse.isHidden && owner.pet.activity == .music)
  print("PASS: pause keeps both wings, the waveform and a working resume action")
  owner.media.update(nil)
  if owner.playback.enabled { precondition(owner.player.track?.title == first.title && owner.showsPlayer) }
  owner.media.update(next)
  try await Task.sleep(for: .milliseconds(600))
  precondition(owner.player.track?.title == next.title && owner.geometry.compact.width == playingWidth)
  print("PASS: a new track cancels the pending clear and compact fade")

  owner.beginInteraction(.player)
  owner.media.update(nil)
  await wait("track and compact grace periods") { owner.player.track == nil && !owner.media.showsCompactPlayer }
  precondition(owner.geometry.compact.width == playingWidth)
  owner.endInteraction(.player)
  precondition(owner.geometry.compact.width == idleWidth && owner.showsIcons)
  print("PASS: defer playback resizing during interaction and restore the icon section")

  owner.pinned = true
  owner.startCommandDrop()
  owner.media.update(first)
  precondition(owner.geometry.compact.width == idleWidth)
  owner.cancelAdd()
  precondition(owner.geometry.compact.width == playingWidth && owner.pinned && !owner.busy)
  owner.beginInteraction(.reorder)
  owner.beginInteraction(.player)
  owner.media.update(nil)
  await wait("deferred while overlapping") { !owner.media.showsCompactPlayer }
  owner.endInteraction(.player)
  precondition(owner.busy && owner.geometry.compact.width == playingWidth)
  owner.endInteraction(.reorder)
  precondition(!owner.busy && owner.geometry.compact.width == idleWidth && owner.expanded)
  print("PASS: cancel a drop and finish overlapping interactions without waiting for a timer")

  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  owner.store = root.appending(path: "items.json")
  let item = Extra(bundle: "test.playback.drag", name: "Sample", key: nil, value: "", builtin: nil)
  var running = true
  var reads = 0
  owner.runningBundles = { reads += 1; return running ? [item.bundle] : [] }
  precondition(owner.save([item]) && owner.icons.active == [0])
  let before = reads
  owner.startCommandDrop()
  owner.media.update(first)
  running = false
  owner.syncRunningApps()
  owner.beginInteraction(.resolving)
  owner.cancelAdd()
  owner.media.update(next)
  precondition(owner.icons.active == [0] && owner.geometry.compact.width == idleWidth)
  owner.endInteraction(.resolving)
  precondition(owner.icons.active.isEmpty && owner.geometry.compact.width == playingWidth)
  precondition(owner.player.track?.title == next.title && reads == before + 1)
  print("PASS: switching tracks and losing a source during a drag settle together after resolution")
}

@MainActor func checkDragPreview(_ prefs: UserDefaults) async throws {
  let owner = Launcher(defaults: prefs, hiding: .system(RecordingPolicy()))
  let preview = owner.preview
  let entry = Extra(bundle: "theboringteam.boringnotch", name: "Test", key: nil, value: "", builtin: nil)
  let expected = owner.glyphs.image(entry, live: owner.live).tiffRepresentation!
  func delayedPick() -> Task<Extra.Hit?, Never> {
    Task {
      try? await Task.sleep(for: .milliseconds(35))
      return (entry, 32)
    }
  }
  var seen = [Data]()
  preview.begin(delayedPick(), owner: owner)
  await wait("drag preview resolved") {
    if let data = preview.image?.tiffRepresentation, data != seen.last { seen.append(data) }
    return seen.last == expected
  }
  precondition(seen == [expected])
  let late = delayedPick()
  preview.begin(late, owner: owner)
  await Task.yield()
  let next = MenuGlyphs.symbol("menubar.rectangle").tiffRepresentation!
  precondition(next != expected)
  preview.begin(Task { nil }, owner: owner)
  await wait("second drag resolved") { preview.image?.tiffRepresentation == next }
  _ = await late.value
  try await Task.sleep(for: .milliseconds(150))
  precondition(preview.image?.tiffRepresentation == next)
  preview.end()
  print("PASS: a drag shows one resolved glyph and a late response cannot replace the next drag")
}

@MainActor func checkSettingsPlacement() {
  let main = CGRect(x: 0, y: 64, width: 1440, height: 800)
  let left = CGRect(x: -1920, y: 0, width: 1920, height: 1050)
  let original = CGRect(x: -1800, y: 200, width: 820, height: 630)
  let mouse = CGPoint(x: 400, y: 250)
  let fit = IslandSettings.fittedFrame
  precondition(fit(original, [main, left], mouse) == original)
  precondition(fit(original, [], mouse) == original)
  let moved = fit(original, [main], mouse)
  precondition(moved.size == original.size && moved.midX == main.midX && moved.midY == main.midY)
  let offscreen = original.offsetBy(dx: 4000, dy: 0)
  let onLeft = fit(offscreen, [main, left], CGPoint(x: -900, y: 90))
  precondition(left.contains(onLeft) && onLeft.size == original.size)
  precondition(fit(left, [main], .zero) == main)
  print("PASS: settings keep valid positions and fit on a remaining display after unplug")
}

// Opt in because this gives the test process focus and shows a settings window.
@MainActor func checkSettingsReopen(_ owner: Launcher) async {
  let settings = owner.settings
  let active = owner.hiding.policy?.hidden
  owner.beginInteraction(.menu)
  defer { owner.endInteraction(.menu); settings.close() }
  precondition(settings.tab == .general)
  _ = owner.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
  let window = NSApp.windows.first { $0.title == "iLand 设置" }!
  precondition(window.isVisible && settings.tab == .icons)
  owner.selectLanguage(.english)
  precondition(window.title == "iLand Settings" && settings.tab == .icons && owner.hiding.policy?.hidden == active)
  owner.selectLanguage(.simplified)
  precondition(window.title == "iLand 设置")
  settings.tab = .music
  window.setFrameOrigin(CGPoint(x: -100_000, y: -100_000))
  _ = owner.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
  precondition(settings.tab == .icons && NSScreen.screens.contains { $0.visibleFrame.contains(window.frame) })
  settings.close()
  _ = owner.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
  precondition(window.isVisible && NSApp.windows.filter { $0.title == window.title }.count == 1)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let revision = board.changeCount
  precondition(settings.reportState == .idle)
  settings.copyReport(to: board)
  settings.tab = .general
  precondition(settings.reportState == .idle)
  settings.tab = .icons
  settings.copyReport(to: board)
  settings.close()
  try? await Task.sleep(for: .milliseconds(80))
  precondition(settings.reportState == .idle && board.changeCount == revision)
  precondition(owner.hiding.policy?.hidden == active && owner.safety.reason == nil)
  print("PASS: reopen while busy, return to menu tab, recover window, preserve hiding")
  print("PASS: switching tabs or closing settings cancels a pending copy without touching the clipboard")
}

@MainActor func checkDiagnostics() async throws {
  let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let policy = RecordingPolicy()
  let owner = Launcher(hiding: .system(policy))
  owner.store = directory.appending(path: "items.json")
  owner.safety.load(beside: owner.store)
  owner.recovery.updateAccess(true)
  owner.runningBundles = { [] }
  defer { owner.recovery.stop() }
  let samples = ["alpha", "beta", "gamma"].map {
    Extra(bundle: "private.test.\($0)", name: "Private Name \($0)", key: nil,
          value: "/private/ax/\($0)", builtin: nil, managed: true)
  }
  precondition(owner.save(samples))
  let original = try Data(contentsOf: owner.store)
  let diagnostic = await MenuInspection(owner).read()!
  precondition(diagnostic.rows.map(\.status) == [.offline, .offline, .offline])
  precondition(policy.requests.isEmpty)
  let pasteboard = NSPasteboard.withUniqueName()
  defer { pasteboard.releaseGlobally() }
  let settings = owner.settings
  settings.tab = .icons
  settings.copyReport(to: pasteboard)
  precondition(settings.reportState == .preparing)
  await wait("requested copy") { settings.reportState == .copied }
  let report = pasteboard.string(forType: .string)
  precondition(report == diagnostic.report && diagnostic.report.contains("#3 选择隐藏 · 应用未运行"))
  for sample in samples {
    for sensitive in [sample.name, sample.bundle, sample.value, directory.path] {
      precondition(!diagnostic.report.contains(sensitive))
    }
  }
  print("PASS: read-only inspection and numbered report on an isolated pasteboard without source metadata")

  settings.copyReport(to: pasteboard)
  pasteboard.clearContents()
  precondition(pasteboard.setString("newer clipboard content", forType: .string))
  await wait("preserve newer clipboard content") { settings.reportState == .failed }
  precondition(pasteboard.string(forType: .string) == "newer clipboard content")
  print("PASS: a delayed report respects a newer clipboard change")

  let a = samples[0], b = samples[1]
  func source(_ ids: [pid_t] = [11], multiple: Bool = false, waiting: Bool = false) -> MenuInspection.Item {
    .init(bundle: a.bundle, managed: true, pids: ids, multiple: multiple, waiting: waiting, accepted: true)
  }
  let helpers = [11, 12, 13]
  precondition(Extra.uniqueOwner(in: [11]) { _ in fatalError("folded single app") } == 11)
  precondition(Extra.uniqueOwner(in: helpers) { $0 == 12 } == 12)
  precondition(Extra.uniqueOwner(in: helpers) { $0 != 11 } == nil)
  precondition(Extra.uniqueOwner(in: helpers) { _ in false } == nil)
  precondition(Extra.uniqueOwner(in: helpers) { $0 == 13 ? nil : $0 == 11 } == nil)
  print("PASS: shared bundle requires exactly one menu owner and conclusive sibling probes")
  func restriction(_ count: Int, live: Bool = true, _ saved: () throws -> [String: Any]?) -> MenuStatus? {
    MenuPolicy.restriction("test", itemCount: count, layout: saved, verifyLive: { live })
  }
  func protected() throws -> [String: Any]? { throw CocoaError(.fileReadNoPermission) }
  precondition(restriction(1, protected) == nil)
  precondition(restriction(0, protected) == .unreadablePositions)
  precondition(restriction(1, live: false, protected) == .unreadablePositions)
  precondition(restriction(2, protected) == .multipleItems)
  precondition(restriction(1) { throw CocoaError(.fileReadCorruptFile) } == .unreadablePositions)
  precondition(restriction(1) { nil } == .unreadablePositions)
  precondition(restriction(1) { ["status:test.other::x": 1] } == .missingPosition)
  precondition(restriction(1) { ["status:test::x": 1, "status:test::y": 2] } == .multipleItems)
  precondition(restriction(0) { ["status:test::x": 1] } == nil)
  print("PASS: protected menu layout needs a unique live source, ambiguous and broken layouts stay blocked")
  let check = MenuInspection(owner)
  precondition(check.status(source([11, 12])) == .multipleApps)
  precondition(check.status(source(multiple: true)) == .multipleItems)
  precondition(check.status(source(waiting: true)) == .waiting)
  for verified in [true, false] {
    let legacy = MenuInspection(items: [source()], menuBars: [.zero], trusted: true, block: nil,
                                pause: nil, mode: .legacy(verified: verified))
    let result = await legacy.read()!
    let status = result.rows[0].status
    precondition(result.legacy && status == (verified ? .hidden : .unverified))
  }
  print("PASS: legacy report distinguishes verified geometry from an inconclusive check")
  owner.recovery.updateAccess(false)
  precondition(MenuInspection(owner).status(source()) == .access)
  owner.setHidingPaused(true)
  owner.recovery.updateAccess(true)
  precondition(MenuInspection(owner).status(source()) == .paused)
  precondition(policy.requests.isEmpty)
  settings.copyReport(to: pasteboard)
  await wait("new report after pause") { settings.reportState == .copied }
  precondition(pasteboard.string(forType: .string)?.contains("已暂停隐藏") == true)
  settings.tab = .general
  let unchanged = try Data(contentsOf: owner.store)
  precondition(original == unchanged && policy.requests.isEmpty)
  print("PASS: distinguish ambiguous sources, warmup, revoked access and pause without bypassing recovery")

  policy.supports = { $0.bundle == a.bundle || $0.bundle == b.bundle }
  owner.setHidingPaused(false)
  await wait("seed working restrictions") { !owner.updatingPolicy && policy.hidden == [a.bundle, b.bundle] }
  owner.manage(a, remove: false)
  await wait("restore one") { policy.hidden == [b.bundle] && !owner.updatingPolicy }
  precondition(owner.entries.map(\.bundle) == samples.map(\.bundle))
  precondition(owner.entries.map(\.managed) == [nil, true, true])
  owner.setHidingPaused(true)
  owner.manage(b, remove: false)
  precondition(owner.entries.map(\.managed) == [nil, nil, true] && owner.safety.pauseReason == .manual)
  precondition(policy.hidden.isEmpty)
  print("PASS: individual restore keeps order and works while paused")
}

@MainActor func checkFirstRunGuide(_ prefs: UserDefaults) {
  let owner = Launcher(defaults: prefs, hiding: .system(RecordingPolicy()))
  owner.runningBundles = { [] }
  let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  owner.store = directory.appending(path: "items.json")
  owner.safety.load(beside: owner.store)
  let entries = ["one", "two"].map { Extra(bundle: "guide." + $0, name: $0, key: nil, value: "", builtin: nil) }
  let guide = FirstRunGuide(owner, defaults: prefs)
  owner.guide = guide
  precondition(FirstRunGuide.shouldPresent(in: prefs) && guide.step == .welcome)
  guide.advance()
  guide.select(.music)
  precondition(guide.step == .tour && guide.zone == .music && owner.player.track == nil)
  guide.dismiss()
  precondition(FirstRunGuide.shouldPresent(in: prefs) && owner.guide == nil)
  print("PASS: interrupted onboarding stays eligible and the tour leaves playback alone")

  let retry = FirstRunGuide(owner, defaults: prefs)
  retry.snapshotAuthorized = { false }
  owner.guide = retry
  precondition(owner.save(entries) && !retry.collected)
  retry.advance()
  retry.advance()
  owner.recovery.updateAccess(false)
  precondition(retry.step == .collect && !retry.trusted)
  owner.recovery.updateAccess(true)
  precondition(retry.trusted && retry.issue != nil) // No drag tap in this test.
  if #available(macOS 27, *) {
    precondition(retry.needsSnapshotAccess)
    retry.snapshotAuthorized = { true }
    retry.syncAccess()
    precondition(!retry.needsSnapshotAccess && retry.step == .collect)
    retry.snapshotAuthorized = { false }
    retry.syncAccess()
    precondition(retry.needsSnapshotAccess)
  }
  retry.skipSnapshot()
  retry.syncAccess()
  precondition(retry.step == .collect && !retry.needsSnapshotAccess && retry.trusted)
  precondition(owner.save(entries.reversed()) && !retry.collected)
  precondition(owner.save([entries[0]]) && !retry.collected)
  owner.completeDrop(entries[1])
  precondition(retry.collected && owner.entries.count == 2)
  retry.advance()
  precondition(retry.step == .pet)
  retry.back()
  precondition(retry.step == .collect && retry.collected)
  retry.advance()
  retry.advance()
  precondition(!FirstRunGuide.shouldPresent(in: prefs) && owner.guide == nil)
  print("PASS: live access, saved addition, reordering, back navigation and completion")

  let replay = FirstRunGuide(owner, defaults: prefs)
  owner.guide = replay
  replay.go(to: .collect)
  owner.recovery.updateAccess(false)
  replay.advance()
  precondition(replay.step == .pet && !replay.collected)
  replay.finish()
  precondition(!FirstRunGuide.shouldPresent(in: prefs) && owner.guide == nil)
  precondition(owner.entries.map(\.bundle) == entries.map(\.bundle))
  precondition(prefs.string(forKey: "petSide") == nil && prefs.string(forKey: "petSkin") == nil)
  print("PASS: onboarding replay and skipping permissions preserve the collection and pet defaults")
}

@MainActor func checkObservedApps(_ prefs: UserDefaults) {
  let owner = Launcher(defaults: prefs, hiding: .system(RecordingPolicy()))
  let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { owner.recovery.stop(); try? FileManager.default.removeItem(at: folder) }
  owner.store = folder.appending(path: "items.json")
  owner.recovery.observeApplications()
  let item = Extra(bundle: "test.iland.observed", name: "Observed", key: nil, value: "", builtin: nil)
  precondition(owner.save([item]) && owner.icons.active.isEmpty)
  owner.recovery.applicationsChanged([item.bundle: [41, 42]])
  owner.refreshPanel()
  precondition(owner.icons.active == [0], "periodic refresh must use the observed process list")
  owner.beginInteraction(.reorder)
  owner.recovery.applicationsChanged([item.bundle: [42]])
  owner.recovery.applicationsChanged([:])
  precondition(owner.icons.active == [0])
  owner.endInteraction(.reorder)
  precondition(owner.icons.active.isEmpty)
  print("PASS: refresh uses observed processes and applies the latest change after a drag")
}

@MainActor func checkRecovery() async throws {
  let suite = "iLand.RecoveryLanguage." + UUID().uuidString
  let prefs = UserDefaults(suiteName: suite)!
  defer { prefs.removePersistentDomain(forName: suite) }
  checkDisplayLayouts()
  try checkLanguages(prefs)
  Localization.select(.simplified, in: prefs)
  try await checkEntryStorage(prefs)
  await withTestLauncher(defaults: prefs) { owner, _ in checkMenuIcons(owner) }
  try await withTestLauncher(defaults: prefs, checkOverflow)
  checkObservedApps(prefs)
  await withTestLauncher(defaults: prefs, checkMenuClicks)
  checkFirstRunGuide(prefs)
  try await checkTemporaryPin(prefs)
  try await checkPanelPlayback(prefs)
  try await checkNetEaseLaunch(prefs)
  try await checkNetEaseOrder(prefs)
  try await checkVideoTime()
  try await checkDragPreview(prefs)
  try await checkMenuDragSequence(prefs)
  await checkMenuReturn(prefs)
  checkSettingsPlacement()
  try await checkDiagnostics()
  let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let store = directory.appending(path: "items.json")
  let marker = directory.appending(path: "menu-session")
  let items = ["one", "two"].map {
    Extra(bundle: "test.iland.recovery." + $0, name: $0, key: nil, value: "", builtin: nil, managed: true)
  }
  let ids = Set(items.map(\.bundle))
  let one = items[0].bundle, two = items[1].bundle
  var running = ids
  let policy = RecordingPolicy()
  policy.supports = { running.contains($0.bundle) }
  let owner = Launcher(defaults: prefs, hiding: .system(policy))
  owner.runningBundles = { running }
  owner.store = store
  // The test window stays offscreen and cannot receive display-link ticks.
  owner.expanded = true
  owner.pinned = true
  owner.status.isHidden = true
  owner.panel.contentView = owner.root
  owner.root.addSubview(owner.content)
  precondition(owner.save(items))
  let original = try Data(contentsOf: store)
  let child = Process()
  child.executableURL = Bundle.main.executableURL
  child.arguments = ["--interrupt", store.path]
  try child.run()
  child.waitUntilExit()
  precondition(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL)
  owner.loadEntries()
  owner.safety.load(beside: store)
  let recovery = owner.recovery
  recovery.updateAccess(true)
  owner.refreshPolicy()
  precondition(owner.safety.reason != nil && policy.requests.isEmpty)
  recovery.updateAccess(false)
  recovery.updateAccess(true)
  precondition(owner.safety.reason != nil && policy.requests.isEmpty)
  owner.setHidingPaused(false)
  await wait("manual recovery") { policy.hidden == ids }
  precondition(FileManager.default.fileExists(atPath: marker.path))
  print("PASS: killed child leaves recovery marker, only explicit resume re-arms hiding")

  owner.startCommandDrop()
  let generation = recovery.generation
  recovery.updateAccess(false)
  precondition(!owner.adding && !owner.commandDrag.enabled && generation != recovery.generation)
  precondition(policy.hidden.isEmpty && !FileManager.default.fileExists(atPath: marker.path))
  precondition(owner.safety.reason == nil && owner.hidingIssue != nil)
  recovery.updateAccess(true)
  await wait("regrant") { policy.hidden == ids }
  policy.holdNext = true
  owner.refreshPolicy()
  await wait("pending activation") { policy.pending != nil }
  recovery.updateAccess(false)
  recovery.updateAccess(true)
  policy.rejectInterruptedRequest()
  await wait("stale reply") { !owner.updatingPolicy && policy.hidden == ids }
  precondition(owner.safety.reason == nil)
  print("PASS: revoke during drop and pending activation, regrant, ignore stale reply")

  let builtIn = MenuDisplay(id: 1234, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2)
  let external = MenuDisplay(id: 5678, frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), scale: 1)
  let count = policy.requests.count
  // Disconnect synchronously, before the offscreen panel can receive a frame.
  owner.expand(false)
  owner.expand(true)
  if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { precondition(owner.motion.isAnimating) }
  recovery.updateDisplays([])
  precondition(owner.expanded && !owner.motion.isAnimating && owner.root.progress == 1)
  precondition(policy.hidden.isEmpty && owner.hidingIssue != nil)
  owner.refreshPolicy()
  recovery.updateDisplays([builtIn])
  recovery.updateDisplays([builtIn, external])
  owner.refreshPolicy()
  precondition(policy.hidden.isEmpty)
  await wait("settled displays") { policy.hidden == ids }
  precondition(policy.requests.count == count + 1)
  recovery.updateDisplays([builtIn, external])
  precondition(policy.hidden == ids)
  print("PASS: transient no-display state and coalesced hotplug")
  let compat = Launcher(defaults: prefs, hiding: .spacer(LegacyMenu()))
  defer { compat.recovery.stop() }
  precondition(compat.hiding.spacer?.overlay === compat.panel && compat.panel.collectionBehavior.contains(.stationary))
  compat.store = directory.appending(path: "Spacer/items.json")
  compat.safety.load(beside: compat.store)
  compat.runningBundles = { [] }
  precondition(compat.save(items))
  let savedSpacer = try Data(contentsOf: compat.store)
  compat.recovery.updateAccess(true)
  compat.recovery.updateDisplays([builtIn, external])
  precondition(compat.recovery.block == .settling)
  await wait("Spacer external display") { compat.hidingIssue == nil }
  let beforeSpaceChange = compat.recovery.generation
  compat.beginInteraction(.drop)
  compat.recovery.spaceChanged()
  precondition(!compat.adding && compat.recovery.generation != beforeSpaceChange && compat.recovery.block == .settling)
  compat.recovery.updateDisplays([external])
  compat.recovery.updateDisplays([external, builtIn])
  await wait("Spacer primary change") { compat.hidingIssue == nil }
  let restoredSpacer = try Data(contentsOf: compat.store)
  precondition(compat.safety.reason == nil && restoredSpacer == savedSpacer)
  precondition(compat.entries.map(\.bundle) == [one, two])
  print("PASS: Spacer extended displays settle, Space change cancels a drop and replug preserves choices")
  print("PASS: detached display cannot leave the icon row waiting for another frame")

  recovery.applicationsChanged([one: [11], two: [22]])
  await wait("initial apps") { !recovery.isStarting(one) && !recovery.isStarting(two) && policy.hidden == ids }
  running.remove(one)
  recovery.applicationsChanged([two: [22]])
  await wait("release exiting bundle") { policy.hidden == [two] }
  await wait("remove offline icon") { owner.icons.active == [1] }
  running.insert(one)
  recovery.applicationsChanged([one: [33], two: [22]])
  await wait("source restart") { policy.hidden == ids && owner.icons.active == [0, 1] }
  recovery.applicationsChanged([one: [44], two: [22]])
  await wait("same-bundle PID change") { policy.hidden == [two] && recovery.isStarting(one) }
  await wait("new instance ready") { policy.hidden == ids }
  let previous = policy.requests.count
  var probes = 0
  policy.supports = { _ in probes += 1; return true }
  recovery.applicationsChanged([one: [44], two: [22], "test.iland.unselected": [55]])
  await wait("accessory allowlist") { policy.requests.count > previous }
  precondition(probes == 0 && policy.hidden == ids && owner.icons.active == [0, 1])
  print("PASS: offline slot, restart, PID replacement, unrelated accessory allowlist")

  recovery.applicationsChanged([one: [66], two: [22]])
  owner.setHidingPaused(true)
  recovery.updateDisplays([builtIn])
  recovery.updateAccess(false)
  recovery.updateAccess(true)
  await wait("screen reattached") { recovery.issue == nil }
  precondition(policy.hidden.isEmpty && owner.safety.reason != nil)
  precondition(!recovery.isStarting(one))
  let saved = try Data(contentsOf: store)
  precondition(original == saved)
  owner.setHidingPaused(false)
  await wait("final resume") { policy.hidden == ids }
  if ProcessInfo.processInfo.environment["ILAND_CHECK_REOPEN"] == "1" {
    await checkSettingsReopen(owner)
  }
  owner.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
  precondition(policy.hidden.isEmpty && !FileManager.default.fileExists(atPath: marker.path))
  print("PASS: user pause survives transient events, unchanged preferences and clean quit")

  let replacement = Launcher(defaults: prefs, hiding: .system(policy))
  replacement.store = store
  replacement.loadEntries()
  replacement.safety.load(beside: store)
  replacement.recovery.updateAccess(true)
  replacement.refreshPolicy()
  await wait("reapply after normal update") { policy.hidden == ids }
  precondition(replacement.entries.map(\.bundle) == [one, two])
  replacement.setHidingPaused(true)
  replacement.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
  let paused = MenuSafety()
  paused.load(beside: store)
  let after = try Data(contentsOf: store)
  precondition(paused.pauseReason == .manual && policy.hidden.isEmpty && after == original)
  print("PASS: update restart restores active items in order and preserves a manual pause")
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task {
  do { try await checkRecovery(); exit(0) }
  catch { print("FAIL", error); exit(1) }
}
app.run()
