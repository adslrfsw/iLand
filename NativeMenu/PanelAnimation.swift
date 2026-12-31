import AppKit

// Expanding and switching sections share a display link. Only expansion
// can reverse mid-flight, from the progress currently visible on screen.
@MainActor final class PanelMotion {
  fileprivate var panelLink: CADisplayLink?
  fileprivate var compactLink: CADisplayLink?
  // A width change in the compact panel must not block icon or media updates.
  var isAnimating: Bool { panelLink != nil }

  fileprivate var started: CFTimeInterval = 0
  fileprivate var initialProgress: CGFloat = 0
  fileprivate(set) var switchFrom: CGFloat?
  fileprivate(set) var switchProgress: CGFloat = 1
}

extension Launcher {
  func animateSection(from previous: CGFloat) {
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      motion.switchFrom = previous
      motion.switchProgress = 0
      motion.started = CACurrentMediaTime()
      motion.panelLink = startDisplayLink(#selector(advance(_:)))
    }
    sizeWindow()
  }

  func animateExpansion() {
    motion.initialProgress = root.progress
    if expanded { sizeWindow() }
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      finishAnimation()
      return
    }
    motion.started = CACurrentMediaTime()
    guard motion.panelLink == nil else { return }
    motion.panelLink = startDisplayLink(#selector(advance(_:)))
  }

  private func startDisplayLink(_ selector: Selector) -> CADisplayLink {
    let link = root.displayLink(target: self, selector: selector)
    let fps = Float(max(1, panel.screen?.maximumFramesPerSecond ?? 60))
    link.preferredFrameRateRange = .init(minimum: min(60, fps), maximum: fps, preferred: fps)
    link.add(to: .main, forMode: .common)
    return link
  }

  @objc private func advance(_ link: CADisplayLink) {
    let duration = motion.switchFrom != nil ? 0.20 : expanded ? 0.26 : 0.19
    let t = max(0, (link.targetTimestamp - motion.started) / duration)
    guard t < 1 else {
      finishAnimation()
      return
    }
    if motion.switchFrom != nil {
      motion.switchProgress = t * t * (3 - 2 * t)
      layout(1)
      return
    }
    let destination: CGFloat = expanded ? 1 : 0
    layout(motion.initialProgress + (destination - motion.initialProgress) * (1 - pow(1 - t, 3)))
  }

  func finishAnimation() {
    motion.panelLink?.invalidate()
    motion.panelLink = nil
    if motion.switchFrom != nil {
      motion.switchFrom = nil
      motion.switchProgress = 1
      sizeWindow()
    }
    if !expanded || !showsIcons { clearOverflow() }
    runningAppsPending = true
    flushPanelUpdates()
    layout(expanded ? 1 : 0)
    if expanded {
      updateButtonHover(at: panel.mouseLocationOutsideOfEventStream)
    } else {
      sizeWindow()
    }
  }

  func syncCompactAnimation() {
    if geometry.transition == nil {
      stopCompactAnimation()
    } else if motion.compactLink == nil {
      motion.compactLink = startDisplayLink(#selector(advanceCompact(_:)))
    }
  }

  func stopAnimations() {
    motion.panelLink?.invalidate()
    motion.panelLink = nil
    stopCompactAnimation()
  }

  func stopCompactAnimation() {
    motion.compactLink?.invalidate()
    motion.compactLink = nil
    geometry.stopTransition()
  }

  @objc private func advanceCompact(_ link: CADisplayLink) {
    guard geometry.transition != nil else { return }
    geometry.advance(to: link.targetTimestamp)
    if geometry.transition == nil {
      stopCompactAnimation()
      if !expanded && !motion.isAnimating {
        sizeWindow()
        return
      }
    }
    positionCompact()
    layout(root.progress)
  }
}
