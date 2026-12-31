import AppKit

enum MenuStatus: Sendable {
  case shortcut, offline, multipleApps, multipleItems, access, paused, blocked, waiting
  case unreadablePositions, missingPosition, notApplied, stillVisible, missingItem
  case accepted, unverified, hidden

  @MainActor var title: String {
    switch self {
    case .shortcut: localized("未开启隐藏")
    case .offline: localized("应用未运行")
    case .multipleApps: localized("有多个运行实例，无法确定来源")
    case .multipleItems: localized("有多个菜单栏入口，无法单独隐藏")
    case .access: localized("辅助功能未授权")
    case .paused: localized("已暂停隐藏")
    case .blocked: localized("当前环境暂不支持收纳")
    case .waiting: localized("正在整理菜单栏")
    case .unreadablePositions: localized("无法读取系统菜单栏布局")
    case .missingPosition: localized("系统尚未记录图标位置")
    case .notApplied: localized("隐藏请求未应用")
    case .stillVisible: localized("原图标仍在菜单栏")
    case .missingItem: localized("系统已接受请求，未读到原图标")
    case .accepted: localized("系统已接受隐藏请求")
    case .unverified: localized("无法确认原图标已移出屏幕")
    case .hidden: localized("已隐藏（位置已核实）")
    }
  }
}

// Only allowlisted values can reach the clipboard. In particular, there is no
// application identity, AX text, window title or free-form error in a report.
struct MenuDiagnostics: Sendable {
  struct Row: Sendable {
    let managed: Bool
    let status: MenuStatus
  }

  let legacy: Bool
  let trusted: Bool
  let screens: Int
  let block: MenuRecovery.Block?
  let pause: MenuSafety.Pause?
  let rows: [Row]

  @MainActor var report: String {
    let os = ProcessInfo.processInfo.operatingSystemVersion
    func version(_ key: String) -> String {
      guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
        !value.isEmpty, value.allSatisfy({ $0.isNumber || $0 == "." }) else { return "—" }
      return value
    }
    let heading = localized("iLand 收纳诊断")
    var lines = [
      "\(heading) · \(version("CFBundleShortVersionString")) (\(version("CFBundleVersion")))",
      "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) · \(legacy ? localized("兼容收纳") : localized("系统限制"))",
      localized("显示器 \(screens) · 辅助功能\(trusted ? localized("已授权") : localized("未授权"))"),
    ]
    if let block { lines.append(block.title) }
    if let pause { lines.append(pause.title) }
    let selected = rows.count(where: \.managed)
    lines.append(localized("入口 \(rows.count) · 选择隐藏 \(selected)"))
    for (index, row) in rows.enumerated() {
      lines.append("#\(index + 1) \(row.managed ? localized("选择隐藏") : localized("保留原图标")) · \(row.status.title)")
    }
    return lines.joined(separator: "\n")
  }

  @MainActor func copy(to board: NSPasteboard) -> Bool {
    board.clearContents()
    return board.setString(report, forType: .string)
  }
}

// Capture AppKit state on the main actor. Only the short-lived check needs
// identifiers. No action, overflow expansion or policy change is part of a read.
struct MenuInspection: Sendable {
  struct Item: Sendable {
    let bundle: String
    let managed: Bool
    let pids: [pid_t]
    let multiple: Bool
    let waiting: Bool
    let accepted: Bool
  }

  enum Mode: Sendable {
    case system
    case legacy(verified: Bool)
  }

  let items: [Item]
  let menuBars: [CGRect]
  let trusted: Bool
  let block: MenuRecovery.Block?
  let pause: MenuSafety.Pause?
  let mode: Mode
}

extension MenuInspection {
  @MainActor init(_ owner: Launcher) {
    let recovery = owner.recovery
    trusted = recovery.trusted
    block = recovery.block
    pause = owner.safety.pauseReason
    menuBars = NSScreen.screens.compactMap { screen in
      guard var bounds = screen.displayBounds else { return nil }
      bounds.size.height = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
      return bounds
    }
    let counts = Dictionary(grouping: owner.entries, by: \.bundle)
    let busy = owner.updatingPolicy || (owner.hiding.spacer != nil && owner.busy)
    items = owner.entries.map { entry in
      let apps = entry.instances
      let source = recovery.trusted ? Extra.menuOwner(in: apps) : nil
      let pids = source.map { [$0.processIdentifier] } ?? apps.map(\.processIdentifier)
      return Item(bundle: entry.bundle, managed: entry.managed == true, pids: pids,
           multiple: entry.hasKnownSiblings || counts[entry.bundle]?.count != 1,
           waiting: busy || recovery.isStarting(entry.bundle),
           accepted: owner.hiding.policy?.hidden.contains(entry.bundle) == true)
    }
    if let legacy = owner.hiding.spacer {
      let pids = Set(items.compactMap { $0.managed && !$0.waiting ? $0.pids.onlyElement : nil })
      mode = .legacy(verified: !busy && legacy.active && legacy.verified(pids))
    } else {
      mode = .system
    }
  }

  func status(_ item: Item) -> MenuStatus {
    guard let pid = item.pids.onlyElement else { return item.pids.isEmpty ? .offline : .multipleApps }
    if !item.managed && item.multiple { return .multipleItems }
    if !trusted { return item.managed ? .access : .shortcut }
    if let block {
      guard item.managed else { return .shortcut }
      return block == .settling ? .waiting : .blocked
    }
    if pause != nil { return item.managed ? .paused : .shortcut }
    if item.waiting { return item.managed ? .waiting : .shortcut }
    if item.multiple { return .multipleItems }
    if case .legacy(let verified) = mode {
      guard item.managed else { return .shortcut }
      return verified ? .hidden : .unverified
    }
    let nodes = Extra.items(pid)
    if !item.managed || !item.accepted {
      return MenuPolicy.restriction(item.bundle, pid: pid, nodes: nodes) ?? (item.managed ? .notApplied : .shortcut)
    }
    guard let node = nodes.onlyElement else { return nodes.isEmpty ? .missingItem : .multipleItems }
    return visible(node, pid: pid) ? .stillVisible : .accepted
  }

  // Hidden items may keep a nonempty AXFrame and appear in AXVisibleChildren.
  // A hit on something else is inconclusive, never proof that the item is hidden.
  private func visible(_ node: AXUIElement, pid: pid_t) -> Bool {
    guard let frame = MenuBridge.frame(node) else { return false }
    let center = CGPoint(x: frame.midX, y: frame.midY)
    guard menuBars.contains(where: { $0.contains(center) }), let hit = MenuBridge.hit(at: center) else { return false }
    return hit.pid == pid && CFEqual(hit.node, node)
  }

  @concurrent func read() async -> MenuDiagnostics? {
    var rows = [MenuDiagnostics.Row]()
    for item in items {
      guard !Task.isCancelled else { return nil }
      rows.append(.init(managed: item.managed, status: status(item)))
    }
    let legacy = if case .legacy = mode { true } else { false }
    return MenuDiagnostics(legacy: legacy, trusted: trusted, screens: menuBars.count,
                           block: block, pause: pause, rows: rows)
  }
}
