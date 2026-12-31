import AppKit

enum NetEaseOrder: String, CaseIterable, Sendable {
  case sequential, repeatOne, repeatAll, shuffle

  // Restore only for the same running copy of NetEase, even if macOS reuses a PID.
  struct Session: Equatable {
    let pid: pid_t
    let launch: Date?
    private static let key = "netEasePlaybackOrder"

    static func running(_ pid: pid_t) -> Self {
      let app = NSRunningApplication(processIdentifier: pid)
      return Self(pid: pid, launch: app?.bundleIdentifier == Track.netEaseBundleID ? app?.launchDate : nil)
    }

    func remembered(in defaults: UserDefaults) -> NetEaseOrder? {
      guard let launch, let saved = defaults.dictionary(forKey: Self.key),
        saved["pid"] as? Int == Int(pid), saved["launch"] as? Date == launch,
        let mode = saved["mode"] as? String else { return nil }
      return NetEaseOrder(rawValue: mode)
    }

    func remember(_ mode: NetEaseOrder, in defaults: UserDefaults) {
      guard let launch, remembered(in: defaults) != mode else { return }
      defaults.set(["pid": Int(pid), "launch": launch, "mode": mode.rawValue], forKey: Self.key)
    }
  }

  var next: Self {
    switch self {
    case .sequential: .repeatOne
    case .repeatOne: .repeatAll
    case .repeatAll: .shuffle
    case .shuffle: .sequential
    }
  }

  @MainActor var label: (title: String, symbol: String) {
    switch self {
    case .sequential: (localized("顺序播放"), "arrow.right")
    case .repeatOne: (localized("单曲循环"), "repeat.1")
    case .repeatAll: (localized("列表循环"), "repeat")
    case .shuffle: (localized("随机播放"), "shuffle")
    }
  }

  // NetEase localizes its own menus independently of iLand. Shuffle is a
  // sibling of Repeat. The other three commands live inside its submenu.
  var menuPath: [[String]] {
    let controls = ["控制", "Controls", "Control"]
    let loop = ["循环播放", "Repeat"]
    switch self {
    case .sequential: return [controls, loop, ["关", "Off"]]
    case .repeatOne: return [controls, loop, ["单曲", "One"]]
    case .repeatAll: return [controls, loop, ["全部", "All"]]
    case .shuffle: return [controls, ["随机播放", "Shuffle"]]
    }
  }

  private static func application(_ pid: pid_t) -> NSRunningApplication? {
    guard !Task.isCancelled, AXIsProcessTrusted(),
      let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == Track.netEaseBundleID,
      !app.isTerminated else { return nil }
    return app
  }

  private static func controls(_ pid: pid_t) -> AXUIElement? {
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.2)
    guard let bar = MenuBridge.element(root, "AXMenuBar"),
      let item = find(in: bar, names: sequential.menuPath[0], role: "AXMenuBarItem") else { return nil }
    return MenuBridge.menu(of: item)
  }

  private static func find(in menu: AXUIElement, names: [String], role: String = "AXMenuItem") -> AXUIElement? {
    AXUIElementSetMessagingTimeout(menu, 0.2)
    return MenuBridge.children(menu).filter { node in
      AXUIElementSetMessagingTimeout(node, 0.2)
      guard !Task.isCancelled, let title = MenuBridge.attr(node, "AXTitle") as? String,
        names.contains(title) else { return false }
      return MenuBridge.attr(node, "AXRole") as? String == role
    }.onlyElement
  }

  private func item(in controls: AXUIElement) -> AXUIElement? {
    let path = menuPath
    if self == .shuffle { return Self.find(in: controls, names: path[1]) }
    guard let loop = Self.find(in: controls, names: path[1]), let submenu = MenuBridge.menu(of: loop) else { return nil }
    return Self.find(in: submenu, names: path[2])
  }

  // A highlighted row is not a selection. Accept only an unambiguous checkmark.
  @concurrent static func read(from pid: pid_t) async -> Self? {
    guard let app = application(pid), let controls = controls(pid) else { return nil }
    let marked = allCases.filter { mode in
      guard let item = mode.item(in: controls), MenuBridge.owner(of: item) == pid,
        let mark = MenuBridge.attr(item, "AXMenuItemMarkChar") as? String else { return false }
      return ["✓", "✔", "●"].contains(mark)
    }
    return app.isTerminated || Task.isCancelled ? nil : marked.onlyElement
  }

  // Press the leaf directly without opening the parent menus or activating the app.
  @concurrent func apply(to pid: pid_t) async -> Bool {
    guard let app = Self.application(pid), let controls = Self.controls(pid), let item = item(in: controls),
      MenuBridge.owner(of: item) == pid, MenuBridge.attr(item, "AXEnabled") as? Bool == true,
      MenuBridge.menu(of: item) == nil, !app.isTerminated, !Task.isCancelled, AXIsProcessTrusted()
    else { return false }
    return MenuBridge.press(item) == .success
  }
}
