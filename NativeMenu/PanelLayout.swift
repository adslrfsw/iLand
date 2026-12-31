import AppKit

extension NSScreen {
  fileprivate var cameraWidth: CGFloat? {
    guard safeAreaInsets.top > 0, let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea,
          right.minX > left.maxX else { return nil }
    return right.minX - left.maxX
  }

  @MainActor var islandHeight: CGFloat {
    PanelGeometry.compactHeight(safeTop: safeAreaInsets.top, reservedTop: frame.maxY - visibleFrame.maxY)
  }
}

// Keep a stable window while the visible edges move. A reversal starts at the
// last rendered width, including the pet's inset from the curved edge.
struct CompactTransition {
  let from, to, startInset, endInset: CGFloat
  let start: CFTimeInterval
  var duration: Double { to < from ? 0.40 : 0.32 }

  func sample(at time: CFTimeInterval) -> (width: CGFloat, inset: CGFloat, finished: Bool) {
    let t = min(1, max(0, (time - start) / duration))
    let eased = t * t * (3 - 2 * t)
    return (from + (to - from) * eased, startInset + (endInset - startInset) * eased, t >= 1)
  }
}

struct PanelGeometry {
  private(set) var anchor = CGPoint.zero
  private(set) var compact = CGSize.zero
  private(set) var width: CGFloat = 480
  private(set) var notchWidth: CGFloat = 0
  private(set) var petInset: CGFloat = 0
  private(set) var transition: CompactTransition?

  @MainActor static func compactHeight(safeTop: CGFloat, reservedTop: CGFloat) -> CGFloat {
    if safeTop > 0 { return safeTop }
    // A hidden menu bar can leave no margin or just a thin reveal strip.
    return reservedTop >= 20 ? reservedTop : NSStatusBar.system.thickness
  }

  @MainActor mutating func update(on screen: NSScreen, music: Bool, cpu: Bool,
                                  keepTransition: Bool, animate: Bool) {
    // Share the laptop's width, but fit the height to the destination display.
    let housing = screen.cameraWidth
    notchWidth = housing ?? NSScreen.screens.lazy.compactMap(\.cameraWidth).first ?? 220
    let target = notchWidth + (music ? 110 : cpu ? 80 : 0)
    // At a drawn edge the paws need to reach past the curved lip.
    let inset: CGFloat = housing == nil || music || cpu ? 6 : 0
    compact.height = screen.islandHeight
    anchor = .init(x: screen.frame.midX, y: screen.frame.maxY)
    // Leave room beside the notch for the gear, pin and left-hand pet.
    width = max(480, notchWidth + 2 * 124)
    if keepTransition, transition?.to == target { return }
    if animate, compact.width > 0, compact.width != target,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      transition = CompactTransition(from: compact.width, to: target,
        startInset: petInset, endInset: inset, start: CACurrentMediaTime())
    } else {
      transition = nil
      compact.width = target
      petInset = inset
    }
  }

  mutating func stopTransition() { transition = nil }

  mutating func advance(to time: CFTimeInterval) {
    guard let transition else { return }
    let frame = transition.sample(at: time)
    compact.width = frame.width
    petInset = frame.inset
    if frame.finished { self.transition = nil }
  }

  func frame(full: Bool, bodyHeight: CGFloat, petOffset: CGFloat) -> CGRect {
    let w = full ? width : max(compact.width, transition?.to ?? 0) + abs(petOffset) * 2
    let h = compact.height + (full ? bodyHeight : 0)
    let center = anchor.x + (full ? 0 : petOffset)
    return CGRect(x: center - w / 2, y: anchor.y - h, width: w, height: h)
  }
}

extension Launcher {
  var bodyHeight: CGFloat {
    (showsIcons ? icons.height : 0) + (showsPlayer ? player.frame.height : 0)
  }

  // A changed row also lays out playback. If that happened there is no second
  // resize to perform, even when a display link and a drag end in one turn.
  func flushPanelUpdates() {
    guard !busy, !motion.isAnimating else { return }
    if runningAppsPending { syncRunningApps() }
    if playbackLayoutPending, let screen = panel.screen { attach(to: screen) }
  }

  func requestPlaybackLayout() {
    playbackLayoutPending = true
    flushPanelUpdates()
  }

  func attach(to screen: NSScreen) {
    let sameScreen = panel.screen == screen
    let animatePlayback = playbackLayoutPending && !expanded && sameScreen
    playbackLayoutPending = false
    if !sameScreen { banner.hide() }
    let music = media.showsCompactPlayer
    indicators.showCPU = !music && icons.active.contains { buttons[$0].entry.target == .cpu }
    indicators.needsDisplay = true
    let previousWidth = geometry.width
    geometry.update(on: screen, music: music, cpu: indicators.showCPU,
                    keepTransition: sameScreen && !expanded, animate: animatePlayback)
    syncCompactAnimation()
    if previousWidth != geometry.width {
      icons = iconLayout(active: icons.active)
    }
    sizeWindow()
    settings.refresh()
    guide?.displayChanged()
  }

  // A link associated with a disconnected screen may never deliver its last
  // frame. End the transition here so it cannot keep the icon layout frozen.
  func finishDisplayChange() {
    delay?.cancel()
    banner.hide()
    clearIconHover()
    pet.finishSlide()
    stopCompactAnimation()
    if motion.isAnimating { finishAnimation() }
  }

  // Resize the window only at the endpoints so the collapsed panel releases menu bar clicks.
  func sizeWindow() {
    let full = expanded || motion.isAnimating
    let width = geometry.width
    let compact = geometry.compact
    let body = bodyHeight
    let reserved = max(body, motion.switchFrom ?? 0)
    let frame = geometry.frame(full: full, bodyHeight: reserved, petOffset: pet.offset)
    panel.setFrame(frame, display: false)
    positionCompact()
    content.frame = .init(x: (frame.width - width) / 2, y: reserved - body, width: width, height: body + compact.height)
    let offset = (width - 480) / 2
    player.isHidden = !showsPlayer
    player.setFrameOrigin(.init(x: offset, y: showsIcons ? icons.height : 0))
    hint.frame = .init(x: 26 + offset, y: icons.height / 2 - 11, width: 428, height: 22)
    status.setFrameOrigin(.init(x: 26 + offset, y: round((icons.height - status.frame.height) / 2)))
    header.layout(width: width, centerY: body + compact.height / 2, showsIcons: showsIcons)
    layoutIcons()
    layout(root.progress)
  }

  func positionCompact() {
    let compact = geometry.compact
    indicators.frame = .init(
      x: root.bounds.midX - compact.width / 2 + geometry.anchor.x - panel.frame.midX,
      y: root.bounds.height - compact.height, width: compact.width, height: compact.height)
    player.positionCompact(in: indicators.bounds)
  }

  func layout(_ p: CGFloat) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let compact = geometry.compact
    let height = motion.switchFrom.map { compact.height + $0 + (bodyHeight - $0) * motion.switchProgress }
    root.updateShape(p, compact: compact, shift: indicators.frame.midX - root.bounds.midX,
                     expandedHeight: height)
    indicators.alphaValue = max(0, 1 - p * 4)
    pet.position(beside: indicators.frame.insetBy(dx: geometry.petInset, dy: 0),
                 notchWidth: geometry.notchWidth, progress: p)
    player.pulse.obscured = indicators.alphaValue == 0
    content.isHidden = p <= 0.65
    content.alphaValue = min(1, max(0, (p - 0.65) / 0.35)) * motion.switchProgress
    CATransaction.commit()
  }
}
