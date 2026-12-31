import AppKit

/// AppKit's standard tooltip follows the pointer. Anchor this label to the icon instead.
@MainActor final class IconHint {
  private let panel = NSPanel.islandOverlay()
  private let label = NSTextField(labelWithString: "")
  private var pending: Task<Void, Error>?

  init() {
    panel.animationBehavior = .none
    let background = NSVisualEffectView()
    background.material = .toolTip
    background.state = .active
    background.wantsLayer = true
    background.layer?.cornerRadius = 6
    background.layer?.masksToBounds = true
    label.font = .toolTipsFont(ofSize: 12)
    label.alignment = .center
    label.maximumNumberOfLines = 1
    label.lineBreakMode = .byClipping
    background.addSubview(label)
    panel.contentView = background
  }

  func track(_ button: IslandButton?) {
    pending?.cancel()
    panel.orderOut(nil)
    guard let button else { return }
    pending = Task { [weak self, weak button] in
      try await Task.sleep(for: .milliseconds(300))
      guard let self, let button, !button.isHiddenOrHasHiddenAncestor,
        let window = button.window, window.isVisible,
        button.bounds.contains(button.convert(window.mouseLocationOutsideOfEventStream, from: nil))
      else { return }
      let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
      let screen = window.screen?.frame ?? window.frame
      label.stringValue = button.appName
      let size = label.intrinsicContentSize
      let width = ceil(size.width / 2) * 2 + 16
      let height = ceil(size.height) + 8
      let x = max(screen.minX, min(icon.midX - width / 2, screen.maxX - width))
      panel.level = .init(rawValue: window.level.rawValue + 1)
      panel.setFrame(.init(x: x, y: icon.minY - 6 - height,
                           width: width, height: height), display: false)
      label.frame = panel.contentView!.bounds.insetBy(dx: 8, dy: 4)
      panel.orderFrontRegardless()
    }
  }
}
