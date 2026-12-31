import AppKit

struct SystemSample {
  let timestamp = ProcessInfo.processInfo.systemUptime
  let ticks: [UInt32]?
  var counters: [String: (rx: UInt32, tx: UInt32)] = [:]

  init() {
    var load = host_cpu_load_info()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: load) / 4)
    let capacity = Int(count)
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    let result = withUnsafeMutablePointer(to: &load) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
        host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
      }
    }
    let (user, system, idle, nice) = load.cpu_ticks
    ticks = result == KERN_SUCCESS ? [user, system, nice, idle] : nil
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return }
    defer { freeifaddrs(list) }
    var node = list
    while let link = node?.pointee {
      node = link.ifa_next
      guard link.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
        link.ifa_flags & UInt32(IFF_UP) != 0, let raw = link.ifa_data
      else { continue }
      let name = String(cString: link.ifa_name)
      guard name.hasPrefix("en") else { continue }
      let data = raw.assumingMemoryBound(to: if_data.self).pointee
      counters[name] = (data.ifi_ibytes, data.ifi_obytes)
    }
  }

  func cpu(since old: Self) -> String {
    guard let ticks, let previous = old.ticks else { return "—" }
    let delta = zip(ticks, previous).map { Double($0 &- $1) }
    let total = delta.reduce(0, +)
    guard total > 0 else { return "—" }
    return "\(Int((100 * delta.prefix(3).reduce(0,+) / total).rounded()))%"
  }

  func speed(since old: Self) -> (String, String) {
    let elapsed = timestamp - old.timestamp
    guard elapsed > 0, elapsed < 5, !counters.isEmpty, counters.keys == old.counters.keys else {
      return ("—", "—")
    }
    var down = 0.0
    var up = 0.0
    for (name, value) in counters {
      guard let previous = old.counters[name] else { continue }
      down += Double(value.rx &- previous.rx)
      up += Double(value.tx &- previous.tx)
    }
    return (Self.rate(up / elapsed), Self.rate(down / elapsed))
  }

  static func rate(_ bytes: Double) -> String {
    var v = bytes / 1024
    var unit = "KB/s"
    for next in ["MB/s", "GB/s"] where v >= 1000 {
      v /= 1024
      unit = next
    }
    return String(format: v < 10 ? "%.1f %@" : "%.0f %@", v, unit)
  }
}

@MainActor final class LiveItems {
  enum State: Equatable {
    case on, off, running, stopped, unknown, absent
    case temporarilyDisabled(title: String, disconnected: Bool)

    func applyingBLEToggle(title: String?, expected: Set<String>, mark: String?) -> State {
      guard let title, expected.contains(title), let mark, !mark.isEmpty, mark != "–" else { return self }
      return .temporarilyDisabled(title: title, disconnected: self == .off)
    }

    var iconFraction: CGFloat {
      switch self {
      case .absent, .temporarilyDisabled: 0.4
      default: 1
      }
    }

    var usesOffIcon: Bool {
      if case .temporarilyDisabled(_, let disconnected) = self { return disconnected }
      return self == .off
    }

    @MainActor var title: String {
      switch self {
      case .on: localized("已连接")
      case .off: localized("未连接")
      case .running: localized("运行中")
      case .stopped: localized("已停止")
      case .unknown: localized("状态未知")
      case .temporarilyDisabled(let title, _): title
      case .absent: localized("未运行")
      }
    }
  }
  private var images = [Target: (normal: NSImage?, off: NSImage?)]()
  private var bleToggleTitles = Set<String>()
  private var bleOffTitles = Set<String>()
  // Menu references survive overflow on some apps. Never use these for activation.
  private var menus = [Target: (NSRunningApplication, AXUIElement)]()

  init() {
    for target in Target.allCases where !target.stats {
      let id = target == .docker ? "com.docker.docker" : target.id
      guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
        let bundle = Bundle(url: url)
      else { continue }
      func image(_ key: String) -> NSImage? {
        guard let icon = bundle.image(forResource: key)?.copy() as? NSImage, icon.isValid else { return nil }
        icon.isTemplate = false
        return MenuGlyphs.white(icon, size: icon.size)
      }
      switch target {
      case .docker:
        let icon = image("statusItemIcon-0")
        images[target] = (icon, icon)
      case .tailscale: images[target] = (image("StatusBarIcon"), image("StatusBarIconDimmed"))
      case .ble:
        // The source app can use a different language from iLand.
        let translations = bundle.localizations.compactMap { language in
          bundle.url(forResource: language, withExtension: "lproj").flatMap(Bundle.init(url:))
        }
        func titles(_ key: String) -> Set<String> {
          Set(translations.map { $0.localizedString(forKey: key, value: nil, table: "Localizable") }
            .filter { $0 != key && !$0.isEmpty })
        }
        bleToggleTitles = titles("temporarily_disabled")
        bleOffTitles = titles("not_detected").union(titles("device_not_set"))
        images[target] = (image("StatusBarConnected"), image("StatusBarDisconnected"))
      default: break
      }
    }
  }

  func remember(_ target: Target, _ app: NSRunningApplication, _ menu: AXUIElement) {
    menus[target] = (app, menu)
  }

  func state(_ target: Target) -> State {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: target.id)
    guard AXIsProcessTrusted(), let app = Extra.menuOwner(in: apps) else {
      menus[target] = nil
      return apps.isEmpty ? .absent : .unknown
    }
    let items = MenuBridge.extras(app.processIdentifier)
    if items.count > 1 { menus[target] = nil }
    else if let item = items.first, let menu = MenuBridge.menu(of: item) {
      remember(target, app, menu)
    }
    guard let (process, menu) = menus[target], !process.isTerminated, process.isEqual(app)
    else {
      menus[target] = nil
      return .unknown
    }
    let rows = MenuBridge.children(menu)
    guard let row = rows.first else {
      menus[target] = nil
      return .unknown
    }
    let title = MenuBridge.attr(row, "AXTitle") as? String ?? ""
    switch target {
    case .docker:
      if title == "Docker Desktop is running" { return .running }
      if title == "Docker Desktop is stopped" { return .stopped }
    case .ble:
      let connection = bleConnection(title)
      // BLEUnlock dims the same artwork independently of its signal reading.
      guard let toggle = rows.dropFirst().first else { return connection }
      return connection.applyingBLEToggle(
        title: MenuBridge.attr(toggle, "AXTitle") as? String,
        expected: bleToggleTitles,
        mark: MenuBridge.attr(toggle, "AXMenuItemMarkChar") as? String)
    case .tailscale:
      let nodes = MenuBridge.children(row)
      let labels = nodes.compactMap { MenuBridge.attr($0, "AXValue") as? String }
      guard
        let toggle = nodes.first(where: {
          MenuBridge.attr($0, "AXSubrole") as? String == "AXSwitch"
        }),
        let value = MenuBridge.attr(toggle, "AXValue") as? NSNumber
      else { return .unknown }
      if labels.contains("Connected") && value.intValue == 1 { return .on }
      if labels.contains("Disconnected") && value.intValue == 0 { return .off }
    default: break
    }
    return .unknown
  }

  private func bleConnection(_ title: String) -> State {
    if title.wholeMatch(of: #/^-?[0-9]+dBm( \(Active\))?$/#) != nil { return .on }
    return bleOffTitles.contains(title) ? .off : .unknown
  }

  func icon(_ target: Target, _ state: State) -> NSImage? {
    state.usesOffIcon ? images[target]?.off : images[target]?.normal
  }
}
