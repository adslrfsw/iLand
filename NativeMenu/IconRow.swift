import AppKit

extension Extra {
  var slotFrame: CGRect { CGRect(x: 0, y: 9, width: slotWidth, height: 34) }

  private var slotWidth: CGFloat {
    if bundle == "com.yetone.magpie" { return 112 }
    switch target {
    case .network: return 90
    case .cpu: return 58
    case .docker: return 48
    default: return 40
    }
  }
}

// Saved slots keep their indices, even offline. Temporary shortcuts form a fixed suffix.
struct IconLayout {
  let active: [Int]
  private(set) var frames: [CGRect]
  private let width: CGFloat
  private let rows: Int
  var height: CGFloat { 50 + CGFloat(rows - 1) * 38 }

  init(_ entries: [Extra], active: [Int], width: CGFloat, widths: [CGFloat]? = nil) {
    self.active = active
    self.width = width
    var slots = Array(repeating: CGRect.zero, count: entries.count)
    for i in active {
      slots[i] = entries[i].slotFrame
      if let widths { slots[i].size.width = widths[i] }
    }
    // Fit the widest items together so rearranging them never changes the row count mid-drag.
    var remaining = width - 56
    var capacity = 0
    for slot in active.map({ slots[$0].width }).sorted(by: >) {
      guard slot <= remaining else { break }
      remaining -= slot
      capacity += 1
    }
    capacity = max(1, capacity)
    rows = max(1, (active.count + capacity - 1) / capacity)
    frames = slots
    position(active)
  }

  private mutating func position(_ order: [Int]) {
    var start = 0
    for row in 0..<rows {
      let count = order.count / rows + (row < order.count % rows ? 1 : 0)
      let indices = order[start..<(start + count)]
      let rowWidth = indices.reduce(CGFloat.zero) { $0 + frames[$1].width }
      var x = round((width - rowWidth) / 2)
      let y = height - 41 - CGFloat(row) * 38
      for index in indices {
        frames[index].origin = CGPoint(x: x, y: y)
        x += frames[index].width
      }
      start += count
    }
  }

  // Use resting positions even when neighboring buttons are still moving.
  func destination(at point: CGPoint) -> Int? {
    guard let nearest = active.min(by: {
      abs(frames[$0].midY - point.y) < abs(frames[$1].midY - point.y)
    }) else { return nil }
    let row = active.lazy.filter { frames[$0].minY == frames[nearest].minY }
    return row.first { point.x < frames[$0].maxX } ?? row.last
  }

  private func order(moving source: Int, to destination: Int) -> [Int] {
    guard let from = active.firstIndex(of: source),
          let to = active.firstIndex(of: destination) else { return active }
    var order = active
    order.remove(at: from)
    order.insert(source, at: to)
    return order
  }

  func preview(moving source: Int, to destination: Int) -> [CGRect] {
    var preview = self
    preview.position(order(moving: source, to: destination))
    return preview.frames
  }

  func moving(_ entries: [Extra], from source: Int, to destination: Int) -> [Extra]? {
    guard entries.indices.contains(source), entries.indices.contains(destination) else { return nil }
    let order = order(moving: source, to: destination)
    guard order != active else { return nil }
    var updated = entries
    for (slot, index) in zip(active, order) where entries.indices.contains(slot) { updated[slot] = entries[index] }
    return updated
  }
}

extension Launcher {
  func iconLayout(active: [Int]) -> IconLayout {
    IconLayout(buttons.map(\.entry), active: active, width: geometry.width, widths: buttons.map(\.preferredWidth))
  }

  // Keep menu and drag indices stable until the interaction ends.
  func syncRunningApps(first: Bool = false) {
    guard first || (!busy && !motion.isAnimating) else {
      runningAppsPending = true
      return
    }
    runningAppsPending = false
    let running = runningBundles()
    let indices = buttons.indices.filter { running.contains(buttons[$0].entry.bundle) }
    if first || indices != icons.active {
      icons = iconLayout(active: indices)
      if let screen = panel.screen { attach(to: screen) } else { layoutIcons() }
    } else if indices.contains(where: { icons.frames[$0].width != buttons[$0].preferredWidth }) {
      icons = iconLayout(active: indices)
      sizeWindow()
    }
  }

  func refresh(first: Bool = false) {
    if !first && busy { return }
    syncRunningApps(first: first)
    if !first { refreshOverflow() }
    refreshReadings()
    // No host statistics or network enumeration unless Stats is configured.
    let now = entries.contains { $0.target?.stats == true } ? SystemSample() : nil
    for index in icons.active {
      let button = buttons[index]
      let entry = button.entry
      if !first && !(expanded && showsIcons) && entry.target?.stats != true { continue }
      guard let t = entry.target else {
        if entry.bundle == "com.yetone.magpie" { refreshGlyph(button) }
        continue
      }
      switch t {
      case .network:
        if !first, let now, let lastSample {
          (button.upper, button.lower) = now.speed(since: lastSample)
          if button.frame.width != button.preferredWidth { runningAppsPending = true }
        }
      case .cpu:
        if !first, let now, let lastSample { button.lower = now.cpu(since: lastSample) }
      default:
        let state = live.state(t)
        button.stateValue = state
        button.image =
          live.icon(t, state)
          ?? NSImage(systemSymbolName: "app", accessibilityDescription: t.rawValue)
      }
      button.updateAccessibility()
      button.needsDisplay = true
    }
    if let cpu = buttons.first(where: { $0.entry.target == .cpu }),
      let percent = Double(cpu.lower.dropLast())
    {
      indicators.history.removeFirst()
      indicators.history.append(percent / 100)
    }
    if indicators.showCPU { indicators.needsDisplay = true }
    lastSample = now
  }

  private func refreshReadings() {
    guard menuReadings == nil, expanded, showsIcons, !busy, status.isHidden, recovery.trusted else { return }
    let visible = icons.active.map { buttons[$0] }.filter { $0.overflow == nil && MenuSnapshot.eligible($0.entry) }
    guard !visible.isEmpty else { return }
    menuReadings = Task { [weak self] in
      let readings = await MenuReading.read(visible.map(\.entry))
      guard !Task.isCancelled, let self else { return }
      menuReadings = nil
      guard expanded, showsIcons, !busy else { return }
      for (button, value) in zip(visible, readings) where button.reading != value {
        button.reading = value
        if button.frame.width != button.preferredWidth { runningAppsPending = true }
      }
      flushPanelUpdates()
    }
  }

  private func refreshGlyph(_ button: IslandButton) {
    button.image = glyphs.image(button.entry, live: live)
    button.needsDisplay = true
  }

  private func makeButton(_ entry: Extra, overflow: MenuOverflow? = nil, previous: [IslandButton] = []) -> IslandButton {
    let b = IslandButton(entry: entry, overflow: overflow)
    if entry.target == nil {
      b.reading = previous.first(where: { $0.entry.sameItem(as: entry) })?.reading
      if let png = entry.snapshotPNG, let image = MenuSnapshot.image(png) {
        b.image = image
      } else {
        refreshGlyph(b)
        Task { [weak b] in
          await glyphs.prepare(entry)
          if let b {
            refreshGlyph(b)
            if !b.isHidden, b.frame.width != b.preferredWidth {
              runningAppsPending = true
              flushPanelUpdates()
            }
          }
        }
      }
    }
    b.target = self
    b.action = #selector(open(_:))
    content.addSubview(b)
    return b
  }

  func rebuild() {
    overflowTask?.cancel()
    overflowTask = nil
    clearIconHover()
    menuReadings?.cancel()
    menuReadings = nil
    let previous = buttons
    buttons.forEach { $0.removeFromSuperview() }
    buttons = entries.map { makeButton($0, previous: previous) }
    refresh(first: true)
  }

  // Touch only the temporary suffix. Keep the saved buttons and their live
  // readings intact when a changing menu title makes another icon overflow.
  func showOverflow(_ items: [MenuOverflow]) {
    guard !busy, items != buttons.compactMap(\.overflow) else { return }
    clearIconHover()
    buttons.dropFirst(entries.count).forEach { $0.removeFromSuperview() }
    buttons.removeAll { $0.overflow != nil }
    buttons += items.map { makeButton($0.entry, overflow: $0) }
    syncRunningApps(first: true)
  }

  func layoutIcons() {
    clearIconHover()
    header.updateAvailability(adding: adding, canSwitch: canSwitchSection)
    let visible = showsIcons && status.isHidden
    hint.isHidden = !visible || !(adding || icons.active.isEmpty)
    if adding {
      hint.stringValue = localized("移到岛外松开取消")
    } else if !commandDrag.enabled {
      hint.stringValue = localized("⌘ 拖入不可用，请检查辅助功能权限")
    } else {
      hint.stringValue = hidingIssue ?? localized("按住 ⌘，将菜单栏图标拖到这里")
    }
    hint.textColor = adding ? .white : .lightGray
    for (i, button) in buttons.enumerated() {
      let frame = icons.frames[i]
      button.isHidden = !visible || adding || frame.isEmpty
      if !frame.isEmpty { button.frame = frame }
    }
  }
}
