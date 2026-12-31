import SwiftUI

private struct EventStrip: View {
  let event: IslandEvent

  var body: some View {
    HStack(spacing: 9) {
      Image(systemName: event.symbol)
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(event.symbol == "bolt.fill" ? Color.green : .white)
        .frame(width: 19)
      Text(event.title).font(.system(size: 13, weight: .medium))
      Spacer(minLength: 0)
      Text(event.detail).font(.system(size: 12, weight: .medium).monospacedDigit())
        .foregroundStyle(.white.opacity(0.74)).fixedSize()
    }
    .lineLimit(1).foregroundStyle(.white)
    .padding(.horizontal, 19).padding(.top, 10)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.black, in: UnevenRoundedRectangle(bottomLeadingRadius: 19, bottomTrailingRadius: 19))
    .accessibilityElement(children: .combine)
    .accessibilityLabel(event.title + " " + event.detail)
  }
}

@MainActor final class EventBanner {
  private let panel = NSPanel.islandOverlay()
  private let strip = NSHostingView(rootView: EventStrip(event: .caps(false)))
  private var dismissal: Task<Void, Error>?
  private var previewIndex = 0

  init() {
    panel.hasShadow = false
    panel.collectionBehavior.insert(.ignoresCycle)
    let clip = NSView()
    clip.wantsLayer = true
    clip.layer?.masksToBounds = true
    strip.sizingOptions = []
    clip.addSubview(strip)
    panel.contentView = clip
  }

  func preview() -> IslandEvent {
    let samples = [
      BatteryState(plugged: true, charging: true, percent: 68).event,
      ConnectedDevice(name: "AirPods", left: "86%", right: "92%").event,
      .caps(true),
      .init(symbol: "mic.slash.fill", title: localized("麦克风"), detail: localized("已静音"))
    ]
    defer { previewIndex = (previewIndex + 1) % samples.count }
    return samples[previewIndex]
  }

  func hide() {
    dismissal?.cancel()
    panel.orderOut(nil)
  }

  func show(_ event: IslandEvent, on island: NSPanel, center: CGFloat, notchWidth: CGFloat) {
    let title = (event.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)])
    let detail = (event.detail as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)])
    let required = min(380, ceil(title.width + detail.width) + 84)
    let width = max(208, notchWidth - 12, required)
    dismissal?.cancel()
    let height: CGFloat = 52
    let rect = NSRect(x: center - width / 2, y: island.frame.minY - height + 16,
                      width: width, height: height)
    panel.level = island.level
    panel.setFrame(rect, display: false)
    strip.rootView = EventStrip(event: event)
    if !panel.isVisible {
      strip.frame = NSRect(x: 0, y: height, width: width, height: height)
      strip.alphaValue = 0
      panel.order(.below, relativeTo: island.windowNumber)
    }
    animate(visible: true)
    dismissal = Task { [weak self] in
      try await Task.sleep(for: .milliseconds(1500))
      self?.animate(visible: false)
      try await Task.sleep(for: .milliseconds(220))
      self?.panel.orderOut(nil)
    }
  }

  private func animate(visible: Bool) {
    NSAnimationContext.runAnimationGroup { context in
      context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.21
      context.timingFunction = CAMediaTimingFunction(name: visible ? .easeOut : .easeIn)
      strip.animator().setFrameOrigin(.init(x: 0, y: visible ? 0 : strip.frame.height))
      strip.animator().alphaValue = visible ? 1 : 0
    }
  }
}
