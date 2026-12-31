import AppKit

// A separate, opt-in driver. Only this binary links iLand's AX code.
@main @MainActor struct Check {
  struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
  }

  static let lab = Lab(app: URL(filePath: CommandLine.arguments[1]))

  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    signal(SIGPIPE, SIG_IGN)
    Task {
      do {
        guard AXIsProcessTrusted() else { throw Failure("集成测试需要终端已有辅助功能权限") }
        if CommandLine.arguments.contains("--on-demand") {
          try await withTestLauncher { owner, _ in try await checkOnDemand(owner) }
          lab.stop(.menu)
          try await wait("停止样本") { lab[.menu].phase == .idle }
          exit(0)
        }
        for sample in Sample.allCases {
          try await check(sample)
          lab.stop(sample)
          try await wait("停止样本") { lab[sample].phase == .idle }
        }
        try await checkTogether()
        print("PASS: independent event streams, simultaneous launches and clean shutdown")
        exit(0)
      } catch {
        print(lab.report)
        print("FAIL", error)
        lab.stopAll()
        try? await wait("退出") { Sample.allCases.allSatisfy { lab[$0].phase == .idle } }
        exit(1)
      }
    }
    app.run()
  }

  static func checkOnDemand(_ owner: Launcher) async throws {
    lab.start(.menu, onDemand: true)
    var previous: CGRect?
    try await wait("按需菜单未就绪") {
      guard let pid = lab[.menu].pid, let node = Extra.items(pid).onlyElement,
        let frame = MenuBridge.frame(node) else { return false }
      defer { previous = frame }
      return previous == frame && NSScreen.screens.contains { $0.displayBounds?.contains(frame) == true }
    }
    guard let pid = lab[.menu].pid, let node = Extra.items(pid).onlyElement,
      MenuBridge.menu(of: node) == nil, let rect = MenuBridge.frame(node),
      let screen = NSScreen.screens.first(where: { $0.displayBounds?.contains(rect) == true })
    else { throw Failure("需要仅在按下后提供菜单的样本") }
    owner.status.isHidden = true
    owner.expanded = true
    owner.pinned = true
    owner.attach(to: screen)
    let entry = Extra(bundle: Sample.menu.bundleID, name: "Menu", key: nil, value: "", builtin: nil)
    guard owner.save([entry]), let button = owner.buttons.first else { throw Failure("样本未加入") }

    // A menu created by the press must stay with the source until the
    // user dismisses it or selects an item. No second activation is needed.
    let other = NSScreen.screens.first { $0.displayID != screen.displayID }
    for select in [false, true] {
      if select, let other {
        owner.attach(to: other)
        guard owner.panel.screen?.displayID == other.displayID else { throw Failure("样本面板未换屏") }
      }
      owner.open(button)
      try await wait("来源菜单未弹出") {
        guard let menu = MenuBridge.menu(of: node), let frame = MenuBridge.frame(menu) else { return false }
        return screen.displayBounds?.intersects(frame) == true
          && MenuBridge.visibleWindows(pid).values.contains { $0.contains(frame) }
      }
      guard let source = MenuBridge.menu(of: node) else { throw Failure("来源菜单过早关闭") }
      if select {
        try await Task.sleep(for: .milliseconds(350))
        guard let current = MenuBridge.menu(of: node) else { throw Failure("原菜单已关闭") }
        guard CFEqual(current, source) else { throw Failure("来源菜单被替换") }
        guard let row = MenuBridge.children(current).first,
          MenuBridge.attr(row, "AXTitle") as? String == "记录一次"
        else { throw Failure("未找到样本操作") }
        MenuBridge.press(row)
      } else {
        guard AXUIElementPerformAction(source, "AXCancel" as CFString) == .success
        else { throw Failure("未能快速取消来源菜单") }
      }
      try await wait("来源菜单未收起或回调未到达") {
        !owner.busy && MenuBridge.menu(of: node) == nil && (!select || lab[.menu].actions == 1)
          && lab.events.filter { $0.message.contains("原生菜单打开") }.count >= (select ? 2 : 1)
      }
      try await Task.sleep(for: .milliseconds(150))
      guard owner.status.isHidden, lab[.menu].actions == (select ? 1 : 0),
        lab.events.filter({ $0.message.contains("原生菜单打开") }).count == (select ? 2 : 1)
      else { throw Failure("快速关闭误报或重复打开来源菜单") }
    }
    print("PASS: one native menu per click, quick dismissal and one source callback")
    if other != nil { print("PASS: native menu on the source display with the island on another display") }
  }

  static func wait(_ detail: String, until ready: () -> Bool) async throws {
    let limit = ContinuousClock.now + .seconds(6)
    repeat {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(60))
    } while ContinuousClock.now < limit
    throw Failure(detail)
  }

  static func check(_ sample: Sample) async throws {
    lab.start(sample)
    try await wait("启动 \(sample.title)") { lab[sample].phase == .active }
    guard let pid = lab[sample].pid, let app = NSRunningApplication(processIdentifier: pid),
      app.bundleIdentifier == sample.bundleID, let url = app.bundleURL
    else { throw Failure("样本进程身份不匹配") }
    let icons = await IconResources.shared.candidates(in: url)
    guard icons.first?.load() != nil else { throw Failure("缺少可识别的菜单栏图形") }
    var nodes = [AXUIElement]()
    // A newly inserted item can already expose AXFrame while sliding into
    // place. Wait for stable geometry before hit-testing. Never retry actions.
    var previous = [CGRect]()
    try await wait("\(sample.title) 入口未稳定，请检查菜单栏剩余空间") {
      nodes = Extra.items(pid)
      let frames = nodes.compactMap(MenuBridge.frame)
      defer { previous = frames }
      return nodes.count == sample.entries.count && frames.count == nodes.count && frames == previous
    }
    var selections = [Extra]()
    for node in nodes {
      guard let rect = MenuBridge.frame(node),
        let (entry, width) = Extra.pick(.init(x: rect.midX, y: rect.midY), in: app), width == rect.width,
        let resolved = entry.resolve(pid: pid, in: rect.insetBy(dx: -2, dy: -2)),
        CFEqual(node, resolved), !selections.contains(where: { $0.sameItem(as: entry) })
      else { throw Failure("无法独立定位 \(sample.title) 入口") }
      selections.append(entry)
      if #available(macOS 27, *), sample != .pair, !MenuPolicy().supported(entry) {
        print("提示", sample.title, "当前不满足 iLand 的隐藏条件，请单独核对菜单栏布局。")
      }
      if sample == .popover {
        // Drive the same click and cleanup as a user, with a temporary row and
        // no second system-wide hiding policy. Only the sample gets a press.
        guard let screen = NSScreen.screens.first(where: { $0.displayBounds?.contains(rect) == true })
        else { throw Failure("未找到弹窗样本所在的屏幕") }
        try await withTestLauncher { owner, _ in
          try await checkPopover(entry, node: node, on: screen, owner: owner)
        }
      } else {
        let presenter = AnchoredMenu()
        guard let source = MenuBridge.menu(of: node), let menu = presenter.build(source),
          let first = menu.items.first, first.isEnabled else { throw Failure("无法读取 \(sample.title) 菜单") }
        if sample == .menu {
          guard let sub = menu.item(withTitle: "子菜单")?.submenu,
            menu.item(withTitle: "不可用")?.isEnabled == false else { throw Failure("菜单结构不符") }
          presenter.menuNeedsUpdate(sub)
          try await execute(sub, "子菜单操作", sample)
          try await execute(menu, "切换勾选", sample, expected: "已勾选")
          guard presenter.build(source)?.item(withTitle: "切换勾选")?.state == .on else {
            throw Failure("勾选状态未更新")
          }
        }
        if sample == .pair {
          guard let name = MenuBridge.attr(node, "AXTitle") as? String,
            first.title == name + " · 记录一次" else { throw Failure("双图标映射错误") }
        }
        try await execute(menu, first.title, sample)
      }
    }
    if sample == .meter {
      try await withTestLauncher { owner, _ in try await checkReadings(selections[0], owner: owner) }
      let value = lab[sample].value
      try await wait("动态数值未刷新") {
        guard let n = lab[sample].value, n != value, let item = Extra.items(pid).first,
          let text = MenuBridge.attr(item, "AXTitle") as? String else { return false }
        return text.contains("\(n)%")
      }
    }
    if sample == .menu {
      try await withTestLauncher { owner, policy in
        try await checkRestart(selections[0], app: app, owner: owner, policy: policy)
      }
    }
    print("PASS", sample.title, "· 识别", selections.count, "· 操作回调", lab[sample].actions)
  }

  static func checkPopover(_ entry: Extra, node: AXUIElement, on screen: NSScreen, owner: Launcher) async throws {
    owner.status.isHidden = true
    owner.expanded = true
    owner.pinned = true
    owner.attach(to: screen)
    guard owner.save([entry]), let button = owner.buttons.first else { throw Failure("未能创建临时图标") }
    owner.open(button)
    try await wait("弹窗未打开或点击未结束") {
      !owner.busy && owner.menuAction == nil && lab.events.contains { $0.message == "弹窗打开" }
    }
    guard lab.events.filter({ $0.message == "弹窗打开" }).count == 1 else { throw Failure("重复打开了弹窗") }
    guard let popup = MenuBridge.children(node).first(where: {
      MenuBridge.attr($0, "AXRole") as? String == "AXPopover"
    }) else { throw Failure("未找到原生弹窗") }
    func pressButton(_ title: String) throws {
      guard let button = MenuBridge.children(popup).first(where: {
        MenuBridge.attr($0, "AXRole") as? String == "AXButton"
          && MenuBridge.attr($0, "AXTitle") as? String == title
      }) else { throw Failure("未找到弹窗按钮 · " + title) }
      MenuBridge.press(button)
    }
    try pressButton("记录一次")
    try await wait("弹窗操作未到达样本") { lab[.popover].actions == 1 }
    try pressButton("关闭")
    try await wait("弹窗未关闭") { lab.events.contains { $0.message == "弹窗关闭" } }
    guard lab[.popover].actions == 1 else { throw Failure("弹窗按钮回调重复") }
  }

  // The meter changes both its native image width and its AX title. Exercise
  // the island's actual rendering path with the original still on screen.
  static func checkReadings(_ entry: Extra, owner: Launcher) async throws {
    owner.status.isHidden = true
    owner.expanded = true
    owner.attach(to: NSScreen.main!)
    guard owner.save([entry]) else { throw Failure("动态样本写入失败") }
    if #available(macOS 27, *), CGPreflightScreenCaptureAccess() {
      owner.snapshots.checkAccess()
      await owner.snapshots.refresh(settle: true)
      guard let png = owner.entries.first?.snapshotPNG, let glyph = MenuSnapshot.image(png),
        glyph.size.width <= 17 else { throw Failure("未能独立缓存动态样本的图形") }
    }
    guard let button = owner.buttons.first else { throw Failure("读数按钮缺失") }
    var widths = [Int: CGFloat]()
    for _ in 0..<3 {
      guard let current = lab[.meter].value else { throw Failure("读数缺失") }
      owner.refresh()
      try await wait("收纳区读数或宽度未更新") {
        button.reading == "\(current)%" && button.frame.width == button.preferredWidth
      }
      widths[current] = button.frame.width
      if widths.count >= 2, Set(widths.values).count >= 2 { break }
      try await wait("未收到样本的下一次数值") { lab[.meter].value != current }
    }
    guard Set(widths.values).count >= 2 else { throw Failure("数值变化时按钮未变宽") }
    print("PASS: live AX reading, isolated glyph and variable status width")
  }

  // Hit-test the real sample, but route all mouse events in-process. Neither
  // the test nor its simulated macOS recipient moves the user's pointer.
  static func checkDrag(_ owner: Launcher, app: NSRunningApplication) async throws {
    guard let node = Extra.items(app.processIdentifier).first, let rect = MenuBridge.frame(node),
      let screen = NSScreen.screens.first(where: { $0.displayBounds?.contains(rect) == true })
    else { throw Failure("未找到拖动样本") }
    owner.status.isHidden = true
    owner.attach(to: screen)
    owner.commandDrag.owner = owner
    let start = CGPoint(x: rect.midX, y: rect.midY)
    let side = CGPoint(x: start.x + (start.x > screen.frame.midX ? 40 : -40), y: start.y)
    let top = CGPoint(x: screen.frame.midX, y: start.y)
    let below = CGPoint(x: side.x, y: start.y + screen.islandHeight + 16)
    let follows = owner.commandDrag.nativePreview
    let outside = CGPoint(x: side.x, y: below.y + 200)
    var native = [CGEvent]()
    func send(_ type: CGEventType, _ point: CGPoint) -> Bool {
      let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
      event.flags = .maskCommand
      return owner.commandDrag.handle(event, post: { native.append($0) }) { native.append($0) }
    }
    func beginSorting() throws {
      native.removeAll()
      guard !send(.leftMouseDown, start), !send(.leftMouseDragged, side),
        native.isEmpty, !owner.busy
      else { throw Failure("未进入菜单栏排序") }
    }
    for direction: CGFloat in [-1, 1] {
      for drift: CGFloat in [0, 3, 6] {
        guard !send(.leftMouseDown, start) else { throw Failure("原生按下被拦截") }
        var point = start
        for distance in 1...80 {
          point = CGPoint(x: start.x + direction * CGFloat(distance), y: start.y + min(drift, CGFloat(distance)))
          if owner.panel.frame.contains(CGPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y)) {
            point = start
            break
          }
          guard !send(.leftMouseDragged, point), !owner.adding else { throw Failure("横向拖动触发收纳") }
        }
        guard !send(.leftMouseUp, point), native.isEmpty, !owner.busy, owner.entries.isEmpty
        else { throw Failure("横向排序应原样交给系统") }
      }
    }
    print("PASS: native press, horizontal drags with vertical jitter and release pass through unchanged")
    for turn in [false, true] {
      if turn {
        try beginSorting()
      } else {
        guard !send(.leftMouseDown, start) else { throw Failure("起点未交给系统") }
      }
      let descent = CGPoint(x: turn ? side.x : start.x, y: below.y)
      guard send(.leftMouseDragged, descent) == !follows, owner.adding,
        !follows || native.isEmpty, send(.leftMouseUp, outside),
        !owner.busy, owner.entries.isEmpty
      else { throw Failure("直接下拖或横拖转为收纳后未能在岛外取消") }
      try await wait("取消收纳时未结束原生排序") {
        native.filter { $0.type == .leftMouseUp }.map(\.location) == [start]
      }
      owner.expand(false)
      owner.finishAnimation()
    }
    guard let entry = Extra.pick(start, in: app)?.entry else { throw Failure("无法确认拖动入口") }
    if #available(macOS 27, *), CGPreflightScreenCaptureAccess() {
      // An offscreen panel misses the synchronous AppKit accessibility hit
      // that occurs when probing the island's own pet over the menu bar.
      owner.root.addSubview(owner.pet)
      owner.panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 5)
      owner.panel.alphaValue = 0.1
      owner.panel.orderFrontRegardless()
      defer { owner.panel.orderOut(nil) }
      owner.snapshots.checkAccess()
      try await wait("拖动前未自动准备图标") { owner.snapshots.cached(entry) != nil }
      guard owner.entries.isEmpty,
        !FileManager.default.fileExists(atPath: owner.store.path) else { throw Failure("拖动前未在内存准备图标") }
    }
    try beginSorting()
    guard owner.commandDrag.dragging, owner.entries.isEmpty else { throw Failure("松手前已保存收纳记录") }
    guard send(.leftMouseDragged, top) == !follows, owner.adding, owner.showsIcons, owner.expanded,
      !follows || native.isEmpty,
      send(.leftMouseUp, top) else { throw Failure("横拖进入岛内时未接手") }
    try await wait("系统排序未回到起点或光标位置错误") {
      native.map(\.type) == [.leftMouseDragged, .mouseMoved, .leftMouseUp, .mouseMoved]
        && abs(native[0].location.x - start.x) == (follows ? 1 : 0)
        && native[0].location.y == start.y && native[1].location == top && native[2].location == start
    }
  }

  // Use the live workspace observer and a temporary collection. Never activate
  // a second system-wide hiding policy alongside the user's copy of iLand.
  static func checkRestart(_ entry: Extra, app: NSRunningApplication,
                           owner: Launcher, policy: RecordingPolicy) async throws {
    policy.supports = { entry in
      guard let pid = entry.app?.processIdentifier else { return false }
      return Extra.items(pid).count == 1
    }
    owner.safety.load(beside: owner.store)
    owner.recovery.observeApplications()
    let template = await owner.glyphs.dragTemplate(entry, scale: 2)
    let again = await owner.glyphs.dragTemplate(entry, scale: 2)
    let other = await owner.glyphs.dragTemplate(entry, scale: 1)
    guard let template, template === again, template.size == CGSize(width: 16, height: 16),
      template.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width == 32,
      other?.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width == 16
    else { throw Failure("拖动模板缓存或尺寸错误") }
    try await checkDrag(owner, app: app)
    try await wait("横拖后未收纳起点图标") {
      !owner.busy && owner.entries.count == 1 && owner.entries[0].sameItem(as: entry)
        && policy.hidden == [entry.bundle] && owner.icons.active == [0]
    }
    if #available(macOS 27, *), CGPreflightScreenCaptureAccess() {
      guard let png = owner.entries.first?.snapshotPNG, png == owner.snapshots.cached(entry), MenuSnapshot.image(png) != nil else {
        throw Failure("拖入后未保存可解码的图标快照")
      }
      print("PASS: confirmed drop stores the prepared menu icon")
    }
    // Offscreen panels do not receive the display-link ticks that would
    // finish expansion and flush subsequent changes to running apps.
    owner.pinned = true
    owner.finishAnimation()
    print("PASS: native sorting, turn and cancel, horizontal drop and original selection")
    // This fake policy deliberately leaves a real status item visible. A
    // successful policy reply alone must never produce a verified hidden row.
    func expect(_ status: MenuStatus) async throws {
      for _ in 0..<15 {
        if let snapshot = await MenuInspection(owner).read(), snapshot.rows.first?.status == status {
          return
        }
        try await Task.sleep(for: .milliseconds(40))
      }
      throw Failure("未观察到收纳状态「\(status.title)」，请检查样本是否被系统折叠")
    }
    let actions = lab[.menu].actions
    if #available(macOS 27, *) {
      try await expect(.stillVisible)
      let sample = MenuInspection(owner)
      let away = MenuInspection(items: sample.items, menuBars: [.zero], trusted: true,
                                block: nil, pause: nil, mode: .system)
      guard let result = await away.read(), result.rows.first?.status == .accepted else {
        throw Failure("无法命中时应只报告系统接受请求")
      }
    }
    lab.cycle(.menu)
    try await wait("未撤下图标") { Extra.items(app.processIdentifier).isEmpty }
    try await expect(.missingItem)
    try await wait("同进程重建失败") {
      lab[.menu].pid == app.processIdentifier && Extra.items(app.processIdentifier).count == 1
    }
    if #available(macOS 27, *) { try await expect(.stillVisible) }
    lab.stop(.menu, restart: true)
    try await wait("退出后仍保留旧进程") {
      app.isTerminated && policy.hidden.isEmpty && owner.icons.active.isEmpty
    }
    try await expect(.offline)
    try await wait("新进程未恢复原位置或隐藏请求") {
      guard let next = lab[.menu].pid, next != app.processIdentifier else { return false }
      return entry.app?.processIdentifier == next && owner.icons.active == [0]
        && policy.hidden == [entry.bundle] && Extra.items(next).count == 1
    }
    if #available(macOS 27, *) { try await expect(.stillVisible) }
    let restarted = await owner.glyphs.dragTemplate(entry, scale: 1)
    guard let restarted, restarted !== other else { throw Failure("重启后拖动模板未刷新") }
    print("PASS: drag template reuse, display scale and restart invalidation")
    guard lab[.menu].actions == actions else { throw Failure("诊断意外触发菜单操作") }
    print("PASS: read-only diagnostics across status item removal, recreation, exit and restart")
    let presenter = AnchoredMenu()
    guard let pid = lab[.menu].pid, let node = Extra.items(pid).first,
      let source = MenuBridge.menu(of: node), let menu = presenter.build(source),
      let title = menu.items.first?.title else { throw Failure("无法读取新进程菜单") }
    try await execute(menu, title, .menu)
    guard lab.events.first?.pid == pid else { throw Failure("操作未送达新进程") }
    print("PASS: real process exit, icon removal, relaunch, hiding request and one callback from new PID")
  }

  static func checkTogether() async throws {
    lab.clear()
    for sample in Sample.allCases { lab.start(sample) }
    try await wait("并发启动") { Sample.allCases.allSatisfy { lab[$0].phase == .active } }
    let pids = Set(Sample.allCases.compactMap { lab[$0].pid })
    guard pids.count == Sample.allCases.count else { throw Failure("进程未隔离") }
    try await wait("并发读取动态值") { lab[.meter].value != nil }
    let reading = lab[.meter].value
    lab.stop(.pair, restart: true)
    try await wait("其他样本静默时未收到重启事件") {
      lab[.pair].phase == .active && lab[.pair].pid.map { !pids.contains($0) } == true
    }
    try await wait("其他样本静默时未收到动态值") { lab[.meter].value != reading }
    lab.stopAll()
    try await wait("部分样本仍在运行") { Sample.allCases.allSatisfy { lab[$0].phase == .idle } }
  }

  static func execute(_ menu: NSMenu, _ title: String, _ sample: Sample, expected: String? = nil) async throws {
    guard let item = menu.item(withTitle: title), item.isEnabled else { throw Failure("未找到 \(title)") }
    let count = lab[sample].actions
    menu.performActionForItem(at: menu.index(of: item))
    try await wait("未收到 \(title) 回调") { lab[sample].actions > count }
    try await Task.sleep(for: .milliseconds(150))
    guard lab[sample].actions == count + 1, lab.events.first?.message.hasPrefix(expected ?? title) == true
    else { throw Failure("回调重复或来源错误 · \(title)") }
  }
}
