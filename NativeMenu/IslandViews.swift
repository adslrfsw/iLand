import AppKit

extension NSPanel {
  static func islandOverlay(size: CGSize = .zero, interactive: Bool = false) -> NSPanel {
    let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.hidesOnDeactivate = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.ignoresMouseEvents = !interactive
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    return panel
  }

  static func dragPreview(_ view: NSView, size: CGSize, shadow: Float) -> NSPanel {
    let panel = islandOverlay(size: size)
    panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 6)
    panel.hasShadow = false
    panel.contentView = view
    view.wantsLayer = true
    view.layer?.shadowColor = NSColor.black.cgColor
    view.layer?.shadowOpacity = shadow
    view.layer?.shadowRadius = 2
    view.layer?.shadowOffset = .init(width: 0, height: -1)
    return panel
  }
}

@MainActor final class IslandButton: NSButton {
  let entry: Extra
  let overflow: MenuOverflow?
  var appName: String {
    if overflow != nil { return entry.displayName + " · " + localized("自动找回") }
    return entry.target?.stats == true ? "Stats" : entry.displayName
  }

  init(entry: Extra, overflow: MenuOverflow? = nil) {
    self.entry = entry
    self.overflow = overflow
    super.init(frame: entry.slotFrame)
    wantsLayer = true
    isBordered = false
    title = ""
    setAccessibilityLabel(overflow == nil ? entry.label : appName)
  }

  required init?(coder: NSCoder) { nil }

  var stateValue: LiveItems.State = .unknown
  func updateAccessibility() {
    switch entry.target {
    case .network: setAccessibilityLabel(localized("Stats · 上传 \(upper) · 下载 \(lower)"))
    case .cpu: setAccessibilityLabel("Stats · CPU \(lower)")
    case .some(let target): setAccessibilityLabel(target.displayName + " · " + stateValue.title)
    case nil: setAccessibilityLabel((overflow == nil ? entry.label : appName) + (reading.map { " · " + $0 } ?? ""))
    }
  }

  private static let speedFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
  private static let readingFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
  private var readingWidth: CGFloat = 0
  var reading: String? {
    didSet {
      guard reading != oldValue else { return }
      readingWidth = reading.map {
        ceil(($0 as NSString).size(withAttributes: [.font: Self.readingFont]).width) + 4
      } ?? 0
      updateAccessibility()
      needsDisplay = true
    }
  }

  var preferredWidth: CGFloat {
    let minimum = entry.slotFrame.width
    if entry.target == .network {
      let widest = [upper, lower].map { ($0 as NSString).size(withAttributes: [.font: Self.speedFont]).width }.max() ?? 0
      return max(minimum, ceil(widest) + 30)
    }
    guard MenuSnapshot.eligible(entry) else { return minimum }
    return max(minimum, ceil(image?.size.width ?? 0) + readingWidth + 16)
  }

  var upper = "—", lower = "—"
  var hover = false { didSet { needsDisplay = true } }

  override func rightMouseDown(with event: NSEvent) {
    (target as? Launcher)?.clearIconHover()
  }

  override func rightMouseUp(with event: NSEvent) {
    guard isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    if event.modifierFlags.contains(.option), let launcher = target as? Launcher {
      launcher.openOriginal(self)
    } else {
      sendAction(action, to: target)
    }
  }

  override func mouseDown(with event: NSEvent) {
    (target as? Launcher)?.clearIconHover()
    guard event.modifierFlags.contains(.command), let launcher = target as? Launcher else {
      super.mouseDown(with: event)
      return
    }
    launcher.trackReorder(self, down: event)
  }

  func text(
    _ value: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor,
    center: Bool = true
  ) {
    let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let w = (value as NSString).size(withAttributes: a).width
    (value as NSString).draw(at: .init(x: round(x - (center ? w / 2 : w)), y: y), withAttributes: a)
  }
  override func draw(_ dirtyRect: NSRect) {
    if hover || isHighlighted {
      NSColor.white.withAlphaComponent(isHighlighted ? 0.19 : 0.10).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12).fill()
    }
    drawGlyph()
    if overflow != nil {
      NSColor.systemMint.setFill()
      for dx: CGFloat in [-4, 0, 4] {
        NSBezierPath(ovalIn: CGRect(x: bounds.midX + dx - 1, y: 1, width: 2, height: 2)).fill()
      }
    }
  }

  func drawGlyph() {
    let x = bounds.midX
    switch entry.target {
    case .cpu:
      text(lower, x, 9, .monospacedDigitSystemFont(ofSize: 13, weight: .semibold), .white)
    case .network:
      for (i, value) in [upper, lower].enumerated() {
        let y: CGFloat = i == 0 ? 17 : 4
        text(
          i == 0 ? "↑" : "↓", 12, y, .systemFont(ofSize: 12, weight: .bold),
          i == 0 ? .systemOrange : .systemCyan)
        text(
          value, bounds.width - 9, y, Self.speedFont,
          .white, center: false)
      }
    default:
      if let image {
        let size = image.size
        let rect = NSRect(
          x: round(x - (size.width + readingWidth) / 2), y: round(bounds.midY - size.height / 2), width: size.width,
          height: size.height)
        image.draw(
          in: rect, from: .zero, operation: .sourceOver, fraction: stateValue.iconFraction,
          respectFlipped: false, hints: nil)
        if let reading {
          let font = Self.readingFont
          let height = (reading as NSString).size(withAttributes: [.font: font]).height
          text(reading, rect.maxX + readingWidth, round(bounds.midY - height / 2), font, .white, center: false)
        }
      }
    }
  }
  override var isFlipped: Bool { false }
}

@MainActor final class NotchView: NSView {
  var pointerMoved: ((CGPoint) -> Void)?
  var hoverChanged: ((Bool) -> Void)?
  var scrollHeader: ((NSEvent) -> Void)?
  override func scrollWheel(with event: NSEvent) { scrollHeader?(event) }
  var progress: CGFloat = 0
  let backdrop = CAShapeLayer()

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
    addTrackingArea(NSTrackingArea(
      rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited, .mouseMoved],
      owner: self, userInfo: nil))
  }
  override func mouseMoved(with event: NSEvent) { pointerMoved?(event.locationInWindow) }
  override func mouseEntered(with event: NSEvent) {
    hoverChanged?(true)
    pointerMoved?(event.locationInWindow)
  }
  override func mouseExited(with event: NSEvent) { hoverChanged?(false) }
  override func mouseDown(with event: NSEvent) { hoverChanged?(true) }

  func updateShape(_ progress: CGFloat, compact: CGSize, shift: CGFloat, expandedHeight: CGFloat? = nil) {
    self.progress = progress
    let w = compact.width + (bounds.width - compact.width) * progress
    let h = compact.height + ((expandedHeight ?? bounds.height) - compact.height) * progress
    let lip = 6 + 6 * progress
    let radius = 12 + 14 * progress
    let path = NSBezierPath()
    path.move(to: .init(x: 0, y: h))
    path.appendArc(from: .init(x: lip, y: h), to: .init(x: lip, y: 0), radius: lip)
    path.appendArc(from: .init(x: lip, y: 0), to: .init(x: w - lip, y: 0), radius: radius)
    path.appendArc(from: .init(x: w - lip, y: 0), to: .init(x: w - lip, y: h), radius: radius)
    path.appendArc(from: .init(x: w - lip, y: h), to: .init(x: w, y: h), radius: lip)
    path.line(to: .init(x: w, y: h))
    path.close()
    backdrop.frame = CGRect(x: (bounds.width - w) / 2 + shift * (1 - progress), y: bounds.height - h, width: w, height: h)
    backdrop.path = path.cgPath
  }
}

@MainActor final class Indicators: NSView {
  var showCPU = false
  var history = Array(repeating: CGFloat(0), count: 5)
  override func draw(_ dirtyRect: NSRect) {
    let w = bounds.width
    let h = bounds.height
    guard showCPU else { return }
    for (i, sample) in history.enumerated() {
      NSColor.systemMint.withAlphaComponent(0.45 + CGFloat(i) * 0.13).setFill()
      let height = 3 + 15 * sqrt(sample)
      NSBezierPath(
        roundedRect: .init(
          x: w - 33 + CGFloat(i) * 4, y: (h - height) / 2, width: 2.5, height: height),
        xRadius: 1.25, yRadius: 1.25
      ).fill()
    }
  }
}

extension NSView {
  func addIconButton(_ button: NSButton, target: AnyObject, action: Selector, tint: NSColor = .lightGray) {
    button.target = target
    button.action = action
    button.isBordered = false
    button.imagePosition = .imageOnly
    button.contentTintColor = tint
    addSubview(button)
  }
}
