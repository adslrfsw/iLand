import AppKit

// Queue local AppKit events only. Never change the user's saved entries or hide a real app.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
let suite = "iLand.LayoutTest." + UUID().uuidString
let prefs = UserDefaults(suiteName: suite)!
defer { prefs.removePersistentDomain(forName: suite) }
Localization.select(.simplified, in: prefs)
for connection in [LiveItems.State.on, .off, .unknown] {
  let paused = connection.applyingBLEToggle(title: "临时停用", expected: ["Temporarily Disable", "临时停用"], mark: "✓")
  precondition(paused.iconFraction == 0.4 && paused.title == "临时停用")
  precondition(paused.usesOffIcon == (connection == .off))
  precondition(connection.applyingBLEToggle(title: "临时停用", expected: ["Temporarily Disable", "临时停用"], mark: nil) == connection)
  precondition(connection.applyingBLEToggle(title: "其他", expected: ["Temporarily Disable", "临时停用"], mark: "✓") == connection)
}
print("PASS: BLEUnlock temporary disable preserves connection artwork")
let owner = Launcher(defaults: prefs)
let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
defer { try? FileManager.default.removeItem(at: directory) }
owner.store = directory.appending(path: "items.json")
owner.panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 3)
owner.panel.contentView = owner.root
owner.root.addSubview(owner.indicators)
owner.root.addSubview(owner.pet)
owner.root.addSubview(owner.content)
owner.status.isHidden = true
let laptop = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
owner.attach(to: laptop ?? NSScreen.main!)
let expectedWidth = laptop == nil ? 220 : owner.geometry.compact.width
precondition(PanelGeometry.compactHeight(safeTop: 38, reservedTop: 39) == 38)
for margin: CGFloat in [22, 24, 30, 32] {
  precondition(PanelGeometry.compactHeight(safeTop: 0, reservedTop: margin) == margin)
}
for margin: CGFloat in [0, 1] {
  precondition(PanelGeometry.compactHeight(safeTop: 0, reservedTop: margin) == NSStatusBar.system.thickness)
}
for screen in NSScreen.screens {
  owner.recovery.selectDisplay(screen)
  let size = owner.geometry.compact
  if screen.safeAreaInsets.top == 0 {
    let margin = screen.frame.maxY - screen.visibleFrame.maxY
    precondition(size.width == expectedWidth && owner.geometry.petInset == 6)
    if margin >= 20 { precondition(size.height == margin && owner.panel.frame.minY == screen.visibleFrame.maxY) }
  } else {
    precondition(size.height == screen.safeAreaInsets.top)
  }
  precondition(owner.geometry.anchor == CGPoint(x: screen.frame.midX, y: screen.frame.maxY))
  for side in [PetSide.left, .hidden, .right] {
    owner.pet.select(side: side)
    owner.sizeWindow()
    precondition(owner.pet.isHidden == (side == .hidden))
    let island = owner.root.backdrop.frame
    precondition(island.size == size && island.midX + owner.panel.frame.minX == screen.frame.midX)
    if side != .hidden {
      precondition(owner.root.bounds.contains(owner.pet.frame) && island.intersects(owner.pet.frame))
      precondition(owner.pet.frame.height == size.height)
      precondition((owner.pet.frame.midX < island.midX) == (side == .left))
    }
  }
}
print("PASS: local menu bar height, centered background and pet placement across \(NSScreen.screens.count) displays")
// Start fully expanded before pinning so the test neither animates open
// nor collapses when the real pointer happens to be outside the panel.
owner.expanded = true
owner.pinned = true
owner.attach(to: NSScreen.main!)
owner.layout(1)
let pin = owner.header.pinButton
precondition(pin.frame.minX > owner.header.settingsButton.frame.maxX && pin.frame.midY == owner.header.settingsButton.frame.midY)
precondition(pin.image != nil && pin.alternateImage != nil)
for side in [PetSide.left, .right] {
  owner.pet.select(side: side)
  owner.sizeWindow()
  let cat = owner.pet.frame
  precondition(!owner.pet.isHidden && owner.pet.alphaValue == 1 && owner.pet.resting == 1)
  precondition(!cat.intersects(owner.header.settingsButton.frame))
  precondition(!cat.intersects(pin.frame))
  precondition(cat.minY == 50 && cat.maxY == owner.root.bounds.maxY)
}
owner.panel.alphaValue = 0
owner.panel.orderFrontRegardless()
let items = ["one", "two"].map {
  Extra(bundle: "test.iland." + $0, name: $0, key: nil, value: "", builtin: nil, managed: true)
}
var running = Set(items.map(\.bundle))
owner.runningBundles = { running }
precondition(owner.save(items))
precondition(owner.lastSample == nil)
let restored = Launcher()
restored.store = owner.store
restored.loadEntries()
precondition(restored.entries.map(\.bundle) == items.map(\.bundle))
precondition(restored.entries.allSatisfy { $0.managed == true })
print("PASS: saved order and hidden preferences survive reload")
// Keep the same grab point for a wide item, including after leaving the island.
let wide = CGRect(x: 80, y: 9, width: 112, height: 34)
let grab = DragAnchor(frame: wide, grab: CGPoint(x: 95, y: 18))
precondition(grab.center(at: CGPoint(x: 95, y: 18)) == CGPoint(x: 136, y: 26))
precondition(grab.center(at: CGPoint(x: 120.5, y: 6)) == CGPoint(x: 161.5, y: 14))
precondition(grab.center(at: CGPoint(x: 1200, y: 1120)) == CGPoint(x: 1241, y: 1128))
let ghost = ReorderGhost(source: owner.buttons[0])
precondition(ghost.frame == owner.buttons[0].frame && ghost.alphaValue > 0 && ghost.alphaValue < 0.5)
do {
  let top = NSScreen.screens.first!.frame.maxY
  let preview = ReorderPreview(owner.buttons[0]) {
    [CGRect(x: 300, y: top - 270, width: 40, height: 80)]
  }
  let overlay = preview.floating
  let glyph = overlay.contentView!
  let size = owner.buttons[0].bounds.size
  for center in [CGPoint(x: 200, y: 200), CGPoint(x: 320, y: 230)] {
    preview.move(to: center, native: false)
    precondition(overlay.isVisible && overlay.ignoresMouseEvents && overlay.contentView === glyph)
    precondition(glyph.bounds.size == size && overlay.frame.size == size)
    precondition(abs(overlay.frame.midX - center.x) <= 1 && abs(overlay.frame.midY - center.y) <= 1)
  }
  let point = CGPoint(x: 320, y: 230)
  preview.move(to: CGPoint(x: 200, y: 200), native: true)
  RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
  precondition(overlay.isVisible)
  preview.move(to: point, native: true)
  RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
  precondition(!overlay.isVisible)
  preview.move(to: point, native: true)
  precondition(!overlay.isVisible)
  preview.move(to: point, native: false)
  precondition(overlay.isVisible)
  preview.move(to: point, native: true)
  preview.move(to: point, native: false)
  RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
  precondition(overlay.isVisible)
  preview.end()
  precondition(!overlay.isVisible)
}
print("PASS: original-size drag preview across island edge and reversible native handoff")
let frame = owner.panel.frame
let right = CGPoint(x: frame.width + 40, y: frame.height - 8)
let left = CGPoint(x: -40, y: frame.height - 8)
let below = CGPoint(x: right.x, y: -50)

@MainActor func drag(_ path: [CGPoint]) {
  let button = owner.buttons[0]
  func event(_ kind: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
    NSEvent.mouseEvent(with: kind, location: point, modifierFlags: .command,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: owner.panel.windowNumber,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
  }
  app.postEvent(event(.leftMouseUp, path.last!), atStart: true)
  for point in path.reversed() { app.postEvent(event(.leftMouseDragged, point), atStart: true) }
  button.mouseDown(with: event(.leftMouseDown, CGPoint(x: button.frame.midX, y: button.frame.midY)))
  precondition(!owner.busy)
  precondition(!owner.content.subviews.contains { $0 is ReorderGhost })
}

drag([right, below])
precondition(owner.entries.map(\.name) == ["one", "two"])
drag([below, CGPoint(x: frame.width / 2 + 70, y: 25)])
precondition(owner.entries.map(\.name) == ["two", "one"])
drag([right])
precondition(owner.entries.map(\.name) == ["one"])
drag([left])
let saved = try JSONDecoder().decode([Extra].self, from: Data(contentsOf: owner.store))
precondition(saved.isEmpty && owner.entries.isEmpty)
print("PASS: cancel, return to reorder, drop right and drop last item left")

let samples = [
  Extra(bundle: "test.app", name: "Sample With A Very Long Application Name", key: "AXHelp", value: "Detail", builtin: nil),
  Extra(bundle: "theboringteam.boringnotch", name: "TheBoringNotch", key: nil, value: "", builtin: nil),
] + Target.allCases.map { Extra(bundle: $0.id, name: $0.rawValue, key: nil, value: "", builtin: $0.rawValue) }
running = Set(samples.map(\.bundle))
precondition(owner.save(samples))
owner.refresh()
precondition(owner.panel.allowsToolTipsWhenApplicationIsInactive)
precondition(owner.buttons.map(\.appName) == [
  "Sample With A Very Long Application Name", "boringNotch", "Docker", "Tailscale", "BLEUnlock", "Stats", "Stats"
])
print("PASS: name-only tooltips after refresh")
let multiRow = samples + (0..<12).map {
  Extra(bundle: "test.rows.\($0)", name: "Application \($0)", key: nil, value: "", builtin: nil)
}
running = Set(multiRow.map(\.bundle))
precondition(owner.save(multiRow))
precondition(owner.icons.height > 50 && owner.panel.frame.height == owner.geometry.compact.height + owner.icons.height)
for (index, button) in owner.buttons.enumerated() {
  precondition(!button.isHidden && !button.appName.isEmpty)
  precondition(owner.content.bounds.contains(button.frame) && button.frame.maxY <= owner.icons.height)
  precondition(owner.icons.destination(at: CGPoint(x: button.frame.midX, y: button.frame.midY)) == index)
  precondition(owner.buttons.prefix(index).allSatisfy { !$0.frame.intersects(button.frame) })
}
if !owner.pet.isHidden, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
  let visible = owner.buttons.filter { !$0.isHidden }
  for (button, pose) in [(visible.first!, PetPose.glanceLeft), (visible.last!, .glanceRight)] {
    owner.updateButtonHover(at: owner.content.convert(CGPoint(x: button.frame.midX, y: button.frame.midY), to: nil))
    precondition(button.hover)
    let until = Date(timeIntervalSinceNow: 1)
    while owner.pet.pose != pose && Date() < until {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    precondition(owner.pet.pose == pose)
  }
  owner.clearIconHover()
  print("PASS: icon hover directs the resting kitten without blocking controls")
}
let firstItem = owner.entries[0]
let bottom = owner.buttons.last!.frame
let heightBeforeDrag = owner.icons.height
drag([CGPoint(x: bottom.midX, y: bottom.midY)])
precondition(owner.entries.last?.bundle == firstItem.bundle && owner.icons.height == heightBeforeDrag)
precondition(owner.save(multiRow))
print("PASS: all running icons visible together, hit-tested and reordered across rows")

let rowWidth: CGFloat = 56 + 40 + 48
let layout = IconLayout(owner.entries, active: [0, 2, 3, 4], width: rowWidth)
precondition(layout.frames[0].midY == layout.frames[2].midY && layout.frames[2].minY > layout.frames[3].maxY)
let preview = layout.preview(moving: 0, to: 4)
let moved = layout.moving(owner.entries, from: 0, to: 4)!
precondition(moved.prefix(5).map(\.bundle) == [2, 1, 3, 4, 0].map { owner.entries[$0].bundle })
let dropped = IconLayout(moved, active: layout.active, width: rowWidth)
precondition([2, 3, 4, 0].map { preview[$0] } == layout.active.map { dropped.frames[$0] })
precondition(layout.destination(at: CGPoint(x: layout.frames[0].maxX, y: layout.frames[0].midY)) == 2)
let singleRow = IconLayout(moved, active: layout.active, width: 480)
precondition(singleRow.height == 50 && layout.active.allSatisfy { singleRow.frames[$0].minY == 9 })
precondition(owner.lastSample != nil)
print("PASS: mixed widths, stable offline slots and single-row layout")

let savedOrder = owner.entries.map(\.bundle)
running = [savedOrder[0], savedOrder[2]]
owner.refresh()
precondition(owner.icons.active == [0, 2] && owner.icons.height == 50 && owner.buttons[1].isHidden)
precondition(owner.buttons[0].frame.maxX == owner.buttons[2].frame.minX)
drag([CGPoint(x: frame.width / 2 + 70, y: 25)])
running.insert(savedOrder[1])
owner.refresh()
precondition(owner.icons.active == [0, 1, 2])
precondition(owner.entries.prefix(3).map(\.bundle) == [savedOrder[2], savedOrder[1], savedOrder[0]])
owner.beginInteraction(.menu)
running.removeAll()
owner.syncRunningApps()
precondition(owner.icons.active == [0, 1, 2])
owner.endInteraction(.menu)
precondition(owner.icons.active.isEmpty && owner.icons.height == 50 && owner.buttons.allSatisfy(\.isHidden))
running = Set(savedOrder)
owner.syncRunningApps()
precondition(owner.icons.height == heightBeforeDrag && owner.buttons.allSatisfy { !$0.isHidden })
print("PASS: exit, relaunch, empty island and reorder around offline apps")

@MainActor final class ClickCounter: NSObject {
  var count = 0
  @objc func record(_ sender: IslandButton) { count += 1 }
}
let counter = ClickCounter()
let icon = owner.buttons[0]
icon.target = counter
icon.action = #selector(ClickCounter.record(_:))
@MainActor func rightClickEvent(_ kind: NSEvent.EventType) -> NSEvent {
  NSEvent.mouseEvent(with: kind, location: icon.convert(CGPoint(x: 8, y: 8), to: nil),
    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
    windowNumber: owner.panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
}
icon.rightMouseDown(with: rightClickEvent(.rightMouseDown))
icon.rightMouseUp(with: rightClickEvent(.rightMouseUp))
precondition(counter.count == 1)
print("PASS: right click sends the primary action once")

let player = owner.player
let petBeforePlayback = owner.pet.frame
owner.content.addSubview(player)
let demo = try JSONDecoder().decode(Track.self, from: Data(
  #"{"title":"Test","playing":true,"durationMicros":60000000}"#.utf8))
var jumps: [Double] = []
player.seek = { jumps.append($0) }
owner.media.update(demo)
precondition(owner.pet.activity == .music)
owner.pinned = false
pin.performClick(nil)
precondition(owner.pinned && !pin.isHidden)
let center = owner.geometry.anchor.x
let side = owner.geometry.compact.width / 2 - 25
precondition(!owner.combined && owner.hoverSection(at: center) == .icons)
precondition(owner.hoverSection(at: center - side) == .music)
precondition(owner.hoverSection(at: center + side) == .music)
precondition(owner.hoverSection(at: center + side + 40) == .icons)
precondition(player.isHidden && owner.panel.frame.height == owner.geometry.compact.height + owner.icons.height)
owner.switchSection()
owner.finishAnimation()
precondition(!player.isHidden && owner.buttons.allSatisfy(\.isHidden))
var commands: [Int] = []
player.send = { commands.append($0) }
let controls = player.subviews.compactMap { $0 as? NSButton }.filter { [5, 2, 4].contains($0.tag) }
for button in controls.sorted(by: { $0.frame.minX < $1.frame.minX }) { button.performClick(nil) }
precondition(commands == [5, 2, 4])
print("PASS: playback buttons send previous, play/pause and next in visual order")
precondition(owner.pet.frame.minX == petBeforePlayback.minX && owner.pet.resting == 1)
precondition(owner.pet.frame.minY == player.frame.maxY)
precondition(owner.panel.frame.height == owner.geometry.compact.height + player.frame.height)
precondition(owner.pinned && pin.state == .on && pin.frame.midY == owner.header.settingsButton.frame.midY)
pin.performClick(nil)
precondition(!owner.pinned)
owner.startCommandDrop()
precondition(owner.showsIcons && player.isHidden && !owner.hint.isHidden && !pin.isEnabled)
owner.cancelAdd()
precondition(pin.isEnabled)
owner.setCombined(true)
precondition(Launcher(defaults: prefs).combined)
precondition(owner.showsIcons && !player.isHidden && owner.hoverSection(at: center + side) == .icons)
precondition(owner.panel.frame.height == owner.geometry.compact.height + player.frame.height + owner.icons.height)
precondition(player.frame.minY == owner.icons.height)
owner.setCombined(false)
owner.switchSection()
owner.finishAnimation()
print("PASS: center, both wings, pet exclusion, drag override and combined setting")
for height: CGFloat in [24, 38] {
  let display = CGRect(x: -1440, y: 100, width: 1440, height: 900)
  let island = CGRect(x: display.midX - 120, y: display.maxY - height, width: 240, height: height)
  func accepts(_ x: CGFloat, _ y: CGFloat) -> Bool {
    CommandDrag.reachesDropZone(CGPoint(x: display.midX + x, y: display.maxY - y),
                                panel: island, screen: display, height: height)
  }
  for direction: CGFloat in [-1, 1] {
    for y: CGFloat in [0, 1, height / 2, height - 1, height] {
      precondition(!accepts(180 * direction, y))
      precondition(accepts(50 * direction, y))
    }
    precondition(!accepts(180 * direction, height + 1))
    precondition(!accepts(180 * direction, height + 12))
    precondition(accepts(180 * direction, height + 13))
    precondition(!accepts(740 * direction, height + 1))
  }
}
print("PASS: only the island or a descent below the menu bar enters the drop zone")
@MainActor func scrubEvent(_ kind: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
  NSEvent.mouseEvent(with: kind, location: player.convert(CGPoint(x: x, y: 41), to: nil),
    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
    windowNumber: owner.panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
}
player.mouseDown(with: scrubEvent(.leftMouseDown, 117))
player.mouseDragged(with: scrubEvent(.leftMouseDragged, 224))
precondition(jumps.isEmpty)
player.mouseUp(with: scrubEvent(.leftMouseUp, 224))
precondition(jumps == [30])
let volumeSlider = player.subviews.compactMap { $0 as? NSSlider }.first!
precondition(volumeSlider.isContinuous && volumeSlider.minValue == 0 && volumeSlider.maxValue == 1)
precondition(volumeSlider.frame.maxY < 31 && volumeSlider.frame.minX > 110)
precondition(player.hitTest(player.convert(CGPoint(x: 224, y: 17), to: player.superview)) === volumeSlider)
precondition(!AudioOutput.setVolume(.nan, device: 0))
print("PASS: separate continuous volume slider and seek hit areas")
owner.media.update(nil)
precondition(owner.pet.activity == .idle)
owner.media.update(demo)
precondition(!owner.showsIcons)
owner.showIcons()
owner.media.update(nil)
precondition(owner.hoverSection(at: center + side) == .icons)
print("PASS: media state drives kitten and preview seeks only on release")

let shrink = CompactTransition(from: 330, to: 220, startInset: 6, endInset: 0, start: 10)
for fps in [30, 60, 120] {
  let frames = (0...fps).map { shrink.sample(at: 10 + Double($0) / Double(fps)) }
  precondition(frames.first?.width == 330 && frames.last?.width == 220)
  precondition(frames.last?.finished == true && frames.last?.inset == 0)
  for (a, b) in zip(frames, frames.dropFirst()) {
    precondition(a.width >= b.width && a.inset >= b.inset && a.width - b.width < 15)
  }
}
let mid = shrink.sample(at: 10.2)
let resume = CompactTransition(from: mid.width, to: 330, startInset: mid.inset, endInset: 6, start: 10.2)
precondition(resume.sample(at: 10.2).width == mid.width && resume.sample(at: 11).width == 330)
print("PASS: smooth compact width, pet inset and mid-transition resume")

precondition(owner.eventsEnabled)
let charged = BatteryState(plugged: true, charging: false, percent: 80)
precondition(charged.event.title == "已接通电源" && charged.event.detail == "80%")
precondition(BatteryState(plugged: true, charging: true, percent: 68).event.title == "正在充电")
precondition(BatteryState(plugged: false, charging: false, percent: 68).event.title == "使用电池")
let report = """
{"SPBluetoothDataType":[{"device_connected":[
  {"AirPods":{"device_address":"A","device_batteryLevelLeft":"86%","device_batteryLevelRight":"92%"}},
  {"Mouse":{"device_address":"B"}}
]}]}
"""
let devices = ConnectedDevice.parse(Data(report.utf8))
precondition(devices?["A"]?.event.detail == "左 86%  右 92%")
precondition(devices?["B"]?.event.detail == "已连接")
let banner = EventBanner()
for title in ["正在充电", "AirPods", "大写锁定", "麦克风"] {
  let event = banner.preview()
  precondition(event.title == title)
  precondition(NSImage(systemSymbolName: event.symbol, accessibilityDescription: nil) != nil)
}
print("PASS: system event defaults, charging states, Bluetooth details and preview symbols")

let popupScreen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
let popupFrame = CGRect(x: 460, y: 31, width: 586, height: 786)
let opening = CGRect(x: 740, y: 31, width: 26, height: 35)
precondition(AnchoredMenu.matchesPopup(opening, frame: popupFrame, popover: true, bounds: popupScreen))
precondition(AnchoredMenu.matchesPopup(popupFrame, frame: popupFrame, popover: false, bounds: popupScreen))
precondition(!AnchoredMenu.matchesPopup(opening, frame: popupFrame, popover: false, bounds: popupScreen))
precondition(!AnchoredMenu.matchesPopup(opening.offsetBy(dx: 30, dy: 0), frame: popupFrame,
                                        popover: true, bounds: popupScreen))
print("PASS: animated popover anchor, exact window and unrelated window protection")

owner.safety.load(beside: owner.store)
precondition(owner.safety.arm())
owner.releaseMenu()
let clean = MenuSafety()
clean.load(beside: owner.store)
precondition(clean.reason == nil && clean.arm())
// Simulate an interrupted process by opening the same store without disarming.
let interrupted = MenuSafety()
interrupted.load(beside: owner.store)
precondition(interrupted.reason != nil && !interrupted.arm())
interrupted.resume()
precondition(interrupted.arm())
interrupted.disarm()
running = [items[0].bundle]
precondition(owner.save(items))
owner.setHidingPaused(true)
owner.refreshPolicy()
let pausedMenu = MenuSafety()
pausedMenu.load(beside: owner.store)
precondition(!pausedMenu.arm() && owner.entries.allSatisfy { $0.managed == true })
owner.restoreAllOriginals()
restored.loadEntries()
precondition(restored.entries.map(\.bundle) == items.map(\.bundle))
precondition(restored.entries.allSatisfy { $0.managed == nil })
precondition(owner.safety.reason != nil)
owner.setHidingPaused(false)
precondition(owner.safety.reason == nil)
precondition(owner.save(items))
precondition(owner.safety.arm())
let goodStore = owner.store
owner.store = goodStore.appending(path: "not-a-directory")
owner.restoreAllOriginals()
precondition(owner.safety.reason != nil && !owner.safety.arm())
let failedRestore = MenuSafety()
failedRestore.load(beside: goodStore)
precondition(failedRestore.reason != nil)
owner.store = goodStore
print("PASS: clean release, crash restart, persistent pause, offline restore, failed write protection")
print("Menu hiding interface available:", owner.hiding.policy?.available ?? true)

// Synthetic snapshots only. Match AX padding and verify exact membership
// before AND after expansion, even for a negative screen coordinate.
func statusItem(_ id: CGWindowID, _ x: CGFloat, width: CGFloat = 29) -> StatusRow.Item {
  .init(id: id, frame: CGRect(x: x, y: 0, width: width, height: 39), visible: x >= 0)
}
let strip = StatusRow(items: [statusItem(1, 100), statusItem(2, 129, width: 24), statusItem(3, 153)])
precondition(strip.item(at: CGRect(x: 99, y: 7.5, width: 31, height: 24))?.id == 1)
precondition(strip.item(at: CGRect(x: 136, y: 7.5, width: 10, height: 24))?.id == 2)
precondition(strip.left(of: 2) == [1])
precondition(!strip.folded([1], behind: 2))
let folded = StatusRow(items: [statusItem(1, -4892), statusItem(2, -4863, width: 5016), statusItem(3, 153)])
precondition(folded.folded([1], behind: 2))
let moving = StatusRow.Item(id: 1, frame: folded.items[0].frame, visible: true)
precondition(!StatusRow(items: [moving, folded.items[1]]).folded([1], behind: 2))
let inserted = StatusRow(items: folded.items + [statusItem(4, -4921)])
precondition(!inserted.folded([1], behind: 2))
precondition(inserted.folded([1, 4], behind: 2))
precondition(!inserted.folded([1, 4], behind: 5))
let ambiguous = StatusRow(items: strip.items + [statusItem(4, 100)])
precondition(ambiguous.item(at: strip.items[0].frame) == nil)
let overlapping = StatusRow(items: strip.items + [statusItem(5, 120)])
precondition(overlapping.left(of: 2) == nil)
print("PASS: status row identity, overlap, offscreen placement and unselected item protection")

var shortcut = items[0]
shortcut.managed = nil
precondition(owner.save([shortcut]))
owner.status.isHidden = true
owner.layoutIcons()
drag([right])
precondition(owner.entries.isEmpty)
print("PASS: returning a shortcut does not require a hiding backend")

func video(_ title: String, rate: Int = 1) throws -> Track {
  let json = #"{"bundleIdentifier":"com.bytedance.douyin.desktop","playing":true,"title":"\#(title)","playbackRate":\#(rate)}"#
  return try JSONDecoder().decode(Track.self, from: Data(json.utf8))
}
owner.media.update(demo)
owner.media.update(try video("A"))
precondition(owner.pet.activity == .shortVideo && owner.pet.pose == .phone(.watching))
let nextVideo = try video("B")
owner.media.update(nextVideo)
if !owner.pet.isHidden && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
  let deadline = Date(timeIntervalSinceNow: 1)
  while owner.pet.pose == .phone(.watching) && Date() < deadline {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
  }
  precondition(owner.pet.pose == .phone(.touch))
  owner.media.update(nextVideo)
  precondition(owner.pet.pose == .phone(.touch))
} else {
  precondition(owner.pet.pose == .phone(.watching))
}
owner.media.update(try video("B", rate: 0))
precondition(owner.pet.activity == .idle && owner.pet.pose == .idle)
owner.media.update(nextVideo)
owner.media.update(demo)
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
precondition(owner.pet.activity == .music && [.listening, .nod, .deepNod].contains(owner.pet.pose))
print("PASS: kitten switches between music, phone, clip change and pause without a stale swipe")

let thumbnail = player.compact.subviews.compactMap { $0 as? NSImageView }.first!
let cover = player.subviews.compactMap { $0 as? NSImageView }.first { $0.frame.width == 88 }!
let note = thumbnail.image!
precondition(note.isTemplate && cover.image === note)
player.display(nextVideo)
let logo = thumbnail.image!
precondition(logo !== note && cover.image === logo)
player.refreshLanguage()
precondition(thumbnail.image === logo && cover.image === logo)
let poster = Kitten.bundled[0].thumbnail.tiffRepresentation!.base64EncodedString()
func withPoster(_ bundle: String) throws -> Track {
  let json = #"{"bundleIdentifier":"\#(bundle)","playing":true,"artworkData":"\#(poster)"}"#
  return try JSONDecoder().decode(Track.self, from: Data(json.utf8))
}
player.display(try withPoster("com.bytedance.douyin.desktop.helper.Renderer"))
precondition(thumbnail.image === logo && cover.image != nil && cover.image !== logo)
player.display(try withPoster("com.apple.Music"))
precondition(thumbnail.image !== logo && thumbnail.image === cover.image)
player.display(nextVideo)
player.display(demo)
precondition(thumbnail.image?.isTemplate == true && thumbnail.image === cover.image)
player.display(nextVideo)
player.display(nil)
player.display(demo)
precondition(thumbnail.image?.isTemplate == true && thumbnail.image === cover.image)
print("PASS: compact Douyin logo, expanded poster, language refresh and music artwork restoration")

// Use a padded test icon so this also runs on Macs without Douyin.
let paddedIcon = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
  NSColor.red.setFill()
  rect.insetBy(dx: 3, dy: 3).fill()
  NSColor.white.setFill()
  rect.insetBy(dx: 5, dy: 5).fill()
  return true
}
let fittedIcon = Artwork.coverSizedIcon(paddedIcon)
for side in [24, 48, 88, 176] {
  let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  fittedIcon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
  NSGraphicsContext.restoreGraphicsState()
  // Edge pixels can be antialiased, but the red rim must still reach all four sides.
  let mid = side / 2
  for (x, y) in [(0, mid), (mid, 0), (side - 1, mid), (mid, side - 1)] {
    let edge = bitmap.colorAt(x: x, y: y)!
    precondition(edge.alphaComponent > 0 && edge.redComponent > edge.greenComponent)
  }
}
print("PASS: app icon fills the compact and expanded album slots at 1x and 2x")
