import AppKit

@main
@MainActor final class Fixture: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate {
  private let sample: Sample
  private var items = [NSStatusItem]()
  private let popover = NSPopover()
  private var meter: Task<Void, Never>?
  private var index = 0
  private var paused = false
  private var checked = false

  private init(_ sample: Sample) { self.sample = sample }

  static func main() {
    guard CommandLine.arguments.dropFirst().first == "--sample",
      let sample = Sample.allCases.first(where: { $0.bundleID == Bundle.main.bundleIdentifier })
    else { exit(2) }
    let app = NSApplication.shared
    if #unavailable(macOS 27) { app.setActivationPolicy(.accessory) }
    let delegate = Fixture(sample)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    // Register as a regular launch on 27 so existing menu-bar policies
    // receive a workspace launch notification before we leave the Dock.
    if #available(macOS 27, *) {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
        NSApp.setActivationPolicy(.accessory)
        self.createItems()
      }
    } else {
      createItems()
    }
    // EOF also cleans up the status items if the controller exits unexpectedly.
    DispatchQueue.global().async {
      while let command = readLine() {
        if command == "cycle" {
          DispatchQueue.main.async { self.cycle() }
        }
      }
      DispatchQueue.main.async { NSApp.terminate(nil) }
    }
  }

  private func emit(_ event: SampleEvent) {
    guard var data = try? JSONEncoder().encode(event) else { return }
    data.append(10)
    try? FileHandle.standardOutput.write(contentsOf: data)
  }

  private func createItems() {
    for name in sample.entries {
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
      let id = sample.rawValue + (sample == .pair ? "-" + name : "")
      item.autosaveName = NSStatusItem.AutosaveName(id)
      guard let button = item.button else { exit(3) }
      button.setAccessibilityIdentifier(id)
      button.setAccessibilityLabel(name)
      button.toolTip = "Menu Lab · " + name
      if sample == .pair {
        button.title = name
        button.font = .monospacedSystemFont(ofSize: 13, weight: .bold)
      } else {
        guard let url = Bundle.main.url(forResource: "StatusIconTemplate@2x", withExtension: "png"),
          let image = NSImage(contentsOf: url) else { exit(4) }
        image.size = NSSize(width: 16, height: 16)
        image.isTemplate = true
        button.image = image
      }
      if sample == .menu && CommandLine.arguments.contains("--on-demand") {
        button.target = self
        button.action = #selector(openOnDemand(_:))
      } else if sample == .popover {
        button.target = self
        button.action = #selector(togglePopover)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
      } else {
        item.menu = makeMenu(name)
      }
      items.append(item)
    }
    emit(.created)
    if sample == .meter {
      updateMeter()
      meter = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(2)) } catch { break }
          self?.advance()
        }
      }
    }
  }

  // Create new rows for each tracking session. None survive dismissal.
  @objc private func openOnDemand(_ button: NSStatusBarButton) {
    guard let item = items.first, item.menu == nil else { return }
    let menu = NSMenu(title: "按需菜单")
    menu.delegate = self
    menu.autoenablesItems = false
    let record = menu.addItem(withTitle: "记录一次", action: #selector(record(_:)), keyEquivalent: "")
    record.target = self
    menu.addItem(.separator())
    menu.addItem(withTitle: "不可用", action: nil, keyEquivalent: "").isEnabled = false
    item.menu = menu
    defer { item.menu = nil }
    button.performClick(nil)
  }

  private func cycle() {
    guard !items.isEmpty else { return }
    meter?.cancel()
    popover.close()
    for item in items {
      item.menu?.cancelTracking()
      NSStatusBar.system.removeStatusItem(item)
    }
    items.removeAll()
    emit(.removed)
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.createItems() }
  }

  private func updateMeter() {
    let value = Sample.readings[index]
    let button = items.first?.button
    button?.title = " \(value)%"
    button?.imagePosition = .imageLeading
    button?.toolTip = "Menu Lab\n已用 \(value)%"
    emit(.reading(value))
  }

  private func advance() {
    guard !paused else { return }
    index = (index + 1) % Sample.readings.count
    updateMeter()
  }

  private func makeMenu(_ name: String) -> NSMenu {
    let menu = NSMenu(title: name)
    menu.autoenablesItems = false
    menu.delegate = self
    func add(_ title: String, _ action: Selector, to target: NSMenu) -> NSMenuItem {
      let item = target.addItem(withTitle: title, action: action, keyEquivalent: "")
      item.target = self
      return item
    }
    let prefix = sample == .pair ? name + " · " : ""
    _ = add(prefix + "记录一次", #selector(record(_:)), to: menu)
    if sample == .menu {
      add("切换勾选", #selector(toggleCheck(_:)), to: menu).state = checked ? .on : .off
      let sub = NSMenu(title: "子菜单")
      _ = add("子菜单操作", #selector(record(_:)), to: sub)
      menu.addItem(withTitle: sub.title, action: nil, keyEquivalent: "").submenu = sub
      menu.addItem(withTitle: "不可用", action: nil, keyEquivalent: "").isEnabled = false
    } else if sample == .meter {
      add("暂停变化", #selector(toggleMeter(_:)), to: menu).state = paused ? .on : .off
    }
    menu.addItem(.separator())
    _ = add("退出此样本", #selector(quit), to: menu)
    return menu
  }

  func menuWillOpen(_ menu: NSMenu) { emit(.info(menu.title + " · 原生菜单打开")) }
  @objc private func record(_ item: NSMenuItem) { emit(.action(item.title)) }

  @objc private func toggleCheck(_ item: NSMenuItem) {
    checked.toggle()
    item.state = checked ? .on : .off
    emit(.action(checked ? "已勾选" : "已取消勾选"))
  }

  @objc private func toggleMeter(_ item: NSMenuItem) {
    paused.toggle()
    item.state = paused ? .on : .off
    emit(.action(paused ? "已暂停变化" : "已恢复变化"))
  }

  @objc private func quit() { NSApp.terminate(nil) }

  @objc private func togglePopover(_ sender: NSStatusBarButton) {
    if popover.isShown { popover.close(); return }
    let heading = NSTextField(labelWithString: "自定义弹窗")
    heading.font = .systemFont(ofSize: 16, weight: .semibold)
    let detail = NSTextField(labelWithString: "检查尖角位置和按钮回调次数。")
    detail.textColor = .secondaryLabelColor
    let record = NSButton(title: "记录一次", target: self, action: #selector(recordPopover))
    let close = NSButton(title: "关闭", target: self, action: #selector(closePopover))
    let buttons = NSStackView(views: [record, close])
    buttons.orientation = .horizontal
    let stack = NSStackView(views: [heading, detail, buttons])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
    stack.frame.size = stack.fittingSize
    let controller = NSViewController()
    controller.view = stack
    popover.contentViewController = controller
    popover.contentSize = stack.frame.size
    popover.behavior = .transient
    popover.delegate = self
    popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
  }

  func popoverDidShow(_ notification: Notification) { emit(.info("弹窗打开")) }
  func popoverDidClose(_ notification: Notification) { emit(.info("弹窗关闭")) }
  @objc private func recordPopover() { emit(.action("弹窗 · 记录一次")) }
  @objc private func closePopover() { popover.close() }
}
