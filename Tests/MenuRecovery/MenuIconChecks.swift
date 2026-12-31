import AppKit

@MainActor func checkMenuIcons(_ owner: Launcher) {
  let item = Extra(bundle: "test.dynamic", name: "Example", key: nil, value: "", builtin: nil)
  func slot(_ x: CGFloat, _ id: pid_t) -> MenuSnapshot.Item {
    MenuSnapshot.Item(pid: id, index: 0, frame: CGRect(x: x, y: 8, width: 40, height: 24),
      entry: item, number: nil)
  }
  let row = [slot(0, 10), slot(38, 11), slot(76, 12)]
  precondition(MenuSnapshot.crop(at: 1, in: row) == CGRect(x: 40, y: 8, width: 36, height: 24))
  precondition(MenuSnapshot.crop(at: 1, in: [slot(5, 10), row[1]]) == nil)
  precondition(MenuSnapshot.crop(at: 0, in: [row[0], slot(0, 11)]) == nil)
  precondition(row != [row[0], slot(39, 11), row[2]])
  precondition(row != [row[0], slot(38, 13), row[2]])
  print("PASS: shared padding excluded, overlapping slots rejected, moved or replaced neighbours detected")

  precondition(MenuReading.value(title: " 1", dock: "12") == "1")
  precondition(MenuReading.value(title: "", dock: "99+") == "99+")
  precondition(MenuReading.value(title: "0", dock: "1") == nil)
  precondition(MenuReading.value(title: nil, dock: "•") == nil)
  precondition(MenuReading.value(title: nil, dock: "42%") == nil)
  precondition(MenuReading.value(title: " 0%") == "0%")
  precondition(MenuReading.value(title: "↑ 12.3 MB/s") == "↑ 12.3 MB/s")
  precondition(MenuReading.value(title: "42°C") == "42°C")
  for other in ["12345678", "Inbox 5", "Meeting\n1", "file.txt", "1 of 3"] {
    precondition(MenuReading.value(title: other) == nil)
  }
  let helper = URL(filePath: "/Applications/Test.app/Contents/Frameworks/Test Helper.app")
  precondition(MenuReading.applicationPath(helper) == "/Applications/Test.app")
  print("PASS: numeric AX titles, Dock fallback, clear, percentages, speeds and nested app ownership")

  let ctx = IconResources.bitmap(112, 48)!
  ctx.setFillColor(gray: 1, alpha: 1)
  ctx.fillEllipse(in: CGRect(x: 18, y: 6, width: 40, height: 36))
  let icon = MenuSnapshot.isolate(ctx.makeImage()!, scale: 2, number: nil)!
  ctx.fill(CGRect(x: 74, y: 10, width: 10, height: 26))
  let trimmed = MenuSnapshot.isolate(ctx.makeImage()!, scale: 2, number: "1")!
  precondition(icon.width == 40 && MenuSnapshot.encode(icon, scale: 2) == MenuSnapshot.encode(trimmed, scale: 2))
  ctx.clear(CGRect(x: 0, y: 0, width: 60, height: 48))
  precondition(MenuSnapshot.isolate(ctx.makeImage()!, scale: 2, number: "1") == nil)
  let wide = IconResources.bitmap(220, 48)!
  wide.setFillColor(gray: 1, alpha: 1)
  wide.fill(CGRect(x: 0, y: 12, width: 220, height: 24))
  let png = MenuSnapshot.encode(wide.makeImage()!, scale: 2)!
  precondition(MenuSnapshot.image(png)?.size == CGSize(width: 110, height: 24))
  print("PASS: changing suffix separated, ambiguous tile skipped, wide snapshot keeps its height")

  owner.attach(to: NSScreen.main!)
  let entries = (0..<10).map { index in
    Extra(bundle: "test.row.\(index)", name: "Row", key: nil, value: "", builtin: nil,
          snapshotPNG: MenuSnapshot.encode(icon, scale: 2))
  }
  owner.runningBundles = { Set(entries.map(\.bundle)) }
  precondition(owner.save(entries))
  let button = owner.buttons[0]
  precondition(button.frame.width == 40 && owner.icons.height == 50)
  button.reading = "1"
  owner.syncRunningApps()
  let one = button.frame.width
  precondition(one > 40 && button.accessibilityLabel() == "Row · 1")
  owner.beginInteraction(.reorder)
  button.reading = "999+"
  owner.syncRunningApps()
  precondition(button.frame.width == one)
  owner.endInteraction(.reorder)
  precondition(button.frame.width > one && owner.icons.height > 50)
  for (index, frame) in owner.icons.frames.enumerated() {
    precondition(owner.icons.destination(at: CGPoint(x: frame.midX, y: frame.midY)) == index)
    precondition(owner.icons.frames.prefix(index).allSatisfy { !$0.intersects(frame) })
  }
  let moved = owner.icons.moving(entries, from: 0, to: 9)!
  let preview = owner.icons.preview(moving: 0, to: 9)
  precondition(owner.save(moved))
  precondition(owner.buttons[9].reading == "999+" && owner.buttons[9].frame == preview[0])
  owner.buttons[9].reading = nil
  owner.syncRunningApps()
  precondition(owner.icons.height == 50 && owner.buttons[9].frame.width == 40)
  let speed = IslandButton(entry: Extra(bundle: Target.network.id, name: "Network", key: nil, value: "",
    builtin: Target.network.rawValue))
  let initial = speed.preferredWidth
  speed.lower = "12345.6 MB/s"
  precondition(speed.preferredWidth > initial)
  print("PASS: dynamic widths reflow, stay fixed during drag, follow reordered icons and shrink on clear")
}
