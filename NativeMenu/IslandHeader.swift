import AppKit

// Keep the controls in the content view so the pet and the notch keep their hit areas.
@MainActor final class IslandHeader {
  let settingsButton = NSButton()
  let pinButton = NSButton()
  private let switchButton = NSButton()
  private let updateDot = CALayer()
  private var swipe = PlayerGesture()

  func install(on owner: Launcher) {
    pinButton.setButtonType(.toggle)
    pinButton.image = pinIcon("pin")
    pinButton.alternateImage = pinIcon("pin.fill")
    owner.content.addIconButton(settingsButton, target: owner, action: #selector(Launcher.showSettings))
    settingsButton.wantsLayer = true
    updateDot.isHidden = true
    updateDot.backgroundColor = NSColor.systemOrange.cgColor
    updateDot.cornerRadius = 3
    updateDot.frame = CGRect(x: 19, y: settingsButton.isFlipped ? 1 : 19, width: 6, height: 6)
    settingsButton.layer?.addSublayer(updateDot)
    owner.content.addIconButton(pinButton, target: owner, action: #selector(Launcher.togglePin))
    owner.content.addIconButton(switchButton, target: owner, action: #selector(Launcher.switchSection))
    owner.root.scrollHeader = { [weak owner] event in
      guard let owner, owner.expanded, event.hasPreciseScrollingDeltas,
        event.locationInWindow.y >= owner.root.bounds.height - owner.geometry.compact.height else { return }
      if case .command = self.swipe.update(event) { owner.switchSection() }
    }
    refreshLanguage(pinned: owner.pinned, showsIcons: owner.showsIcons)
  }

  func showUpdateDot(_ visible: Bool) {
    updateDot.isHidden = !visible
    settingsButton.toolTip = visible ? localized("有可用更新") : localized("设置")
    settingsButton.setAccessibilityLabel(settingsButton.toolTip)
  }

  func refreshLanguage(pinned: Bool, showsIcons: Bool) {
    showUpdateDot(!updateDot.isHidden)
    settingsButton.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: settingsButton.toolTip)
    updatePin(pinned)
    updateSection(showsIcons)
  }

  func updatePin(_ pinned: Bool) {
    let action = pinned ? localized("取消固定") : localized("固定展开")
    pinButton.toolTip = action
    pinButton.setAccessibilityLabel(action)
    pinButton.state = pinned ? .on : .off
    pinButton.contentTintColor = pinned ? .white : .lightGray
  }

  private func updateSection(_ showsIcons: Bool) {
    switchButton.toolTip = showsIcons ? localized("显示播放器") : localized("显示收纳图标")
    switchButton.setAccessibilityLabel(switchButton.toolTip)
    switchButton.image = showsIcons ? Self.beamedEighthNotes
      : NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: switchButton.toolTip)
  }

  static let beamedEighthNotes: NSImage = {
    let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
      NSColor.black.set()
      for x: CGFloat in [5.5, 14] {
        let y: CGFloat = x == 5.5 ? 1 : 2.5
        NSBezierPath(ovalIn: NSRect(x: x - 4.75, y: y, width: 5.5, height: 4)).fill()
        NSRect(x: x - 0.75, y: y + 2, width: 1.5, height: 10).fill()
      }
      let beam = NSBezierPath()
      beam.move(to: CGPoint(x: 4.75, y: 11))
      beam.line(to: CGPoint(x: 14.75, y: 12.75))
      beam.line(to: CGPoint(x: 14.75, y: 15.25))
      beam.line(to: CGPoint(x: 4.75, y: 13.5))
      beam.close()
      beam.fill()
      return true
    }
    image.isTemplate = true
    return image
  }()

  func updateAvailability(adding: Bool, canSwitch: Bool) {
    settingsButton.isEnabled = !adding
    pinButton.isEnabled = !adding
    switchButton.isHidden = !canSwitch
  }

  func layout(width: CGFloat, centerY: CGFloat, showsIcons: Bool) {
    let y = centerY - 13
    settingsButton.frame = .init(x: 21, y: y, width: 26, height: 26)
    pinButton.frame = settingsButton.frame.offsetBy(dx: 29, dy: 0)
    switchButton.frame = .init(x: width - 47, y: y, width: 26, height: 26)
    updateSection(showsIcons)
  }

  // Rotate the glyph only. The button keeps the same hit area as the gear.
  private func pinIcon(_ name: String) -> NSImage? {
    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
    let image = NSImage(size: NSSize(width: 22, height: 22), flipped: false) { rect in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      context.saveGState()
      defer { context.restoreGState() }
      context.translateBy(x: rect.midX, y: rect.midY)
      context.rotate(by: -.pi / 4)
      symbol.draw(at: CGPoint(x: -symbol.size.width / 2, y: -symbol.size.height / 2),
                  from: .zero, operation: .sourceOver, fraction: 1)
      return true
    }
    image.isTemplate = true
    return image
  }
}

extension Launcher {
  @objc fileprivate func togglePin() {
    pinned.toggle()
    settings.refresh()
  }
}
