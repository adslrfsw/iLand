import SwiftUI

enum GuideStep: Int, CaseIterable {
  case welcome, tour, collect, pet
}

enum GuideZone: CaseIterable {
  case icons, music, settings

  @MainActor var label: (title: String, symbol: String) {
    switch self {
    case .icons: (localized("菜单栏"), "square.grid.2x2.fill")
    case .music: (localized("音乐"), "music.note")
    case .settings: (localized("设置"), "gearshape")
    }
  }
}

@MainActor final class FirstRunGuide: NSObject, ObservableObject, NSWindowDelegate {
  static let size = CGSize(width: 504, height: 480)
  private static let seen = "didShowGuide"
  static func shouldPresent(in defaults: UserDefaults = .standard) -> Bool {
    !defaults.bool(forKey: seen)
  }

  unowned let owner: Launcher
  private let defaults: UserDefaults
  private var window: NSWindow?
  private var cue: NSPanel?
  private var expandedForGear = false
  @Published private(set) var step = GuideStep.welcome
  @Published private(set) var zone = GuideZone.icons
  @Published private(set) var collected = false
  @Published private(set) var trusted = false
  @Published private(set) var needsSnapshotAccess = false
  private var skippedSnapshot = false
  var snapshotAuthorized: () -> Bool = { CGPreflightScreenCaptureAccess() }
  @Published private(set) var issue: String?

  init(_ owner: Launcher, defaults: UserDefaults = .standard) {
    self.owner = owner
    self.defaults = defaults
  }

  func show(from start: GuideStep) {
    if window == nil {
      let panel = NSWindow(contentRect: CGRect(origin: .zero, size: Self.size),
        styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
      panel.titleVisibility = .hidden
      panel.titlebarAppearsTransparent = true
      panel.isMovableByWindowBackground = true
      panel.isReleasedWhenClosed = false
      panel.collectionBehavior = .moveToActiveSpace
      for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
        panel.standardWindowButton(button)?.isHidden = true
      }
      // The artwork fills the title bar. Don't let the hosting view add the
      // title bar height again when AppKit performs its first layout pass.
      let host = NSHostingView(rootView: GuideView(guide: self).ignoresSafeArea())
      host.sizingOptions = []
      panel.contentView = host
      panel.delegate = self
      window = panel
      positionWindow()
    }
    collected = false
    skippedSnapshot = false
    refreshLanguage()
    go(to: start)
    if NSApp.isHidden { NSApp.unhide(nil) }
    NSApp.activate()
    window?.makeKeyAndOrderFront(nil)
  }

  private func positionWindow() {
    guard let screen = owner.panel.screen ?? NSScreen.main, let window else { return }
    let bounds = screen.visibleFrame
    let x = min(bounds.maxX - Self.size.width, max(bounds.minX, screen.frame.midX - Self.size.width / 2))
    let y = max(bounds.minY, bounds.midY - Self.size.height / 2)
    window.setFrame(CGRect(origin: CGPoint(x: round(x), y: round(y)), size: Self.size), display: false)
  }

  func displayChanged() {
    if let window, !NSScreen.screens.contains(where: { $0.visibleFrame.contains(window.frame) }) {
      positionWindow()
    }
    updateCue()
  }

  func refreshLanguage() {
    window?.title = localized("欢迎使用 iLand")
    syncAccess()
    objectWillChange.send()
  }

  func windowDidBecomeKey(_ notification: Notification) {
    owner.refreshSystemLanguage(notification)
    if step == .collect { owner.recovery.checkAccess() }
    if step == .tour { select(zone) }
    objectWillChange.send()
  }

  func windowDidResignKey(_ notification: Notification) { endTour() }

  func windowWillClose(_ notification: Notification) { finish() }

  func finish() {
    defaults.set(true, forKey: Self.seen)
    dismiss()
  }

  // A system quit or update in the middle of onboarding is not a dismissal.
  func dismiss() {
    endTour()
    window?.delegate = nil
    window?.orderOut(nil)
    window = nil
    owner.guide = nil
  }

  func advance() {
    if let next = GuideStep(rawValue: step.rawValue + 1) { go(to: next) }
    else { finish() }
  }

  func back() {
    if let previous = GuideStep(rawValue: step.rawValue - 1) { go(to: previous) }
  }

  func go(to next: GuideStep) {
    endTour()
    step = next
    switch next {
    case .welcome: owner.pet.greet()
    case .tour: select(.icons)
    case .collect: syncAccess()
    case .pet: break
    }
  }

  func syncAccess() {
    guard step == .collect else { return }
    let access = owner.recovery.trusted
    let reason = !access ? nil : !owner.commandDrag.enabled
      ? localized("⌘ 拖入不可用，请检查辅助功能权限") : owner.hidingIssue
    if trusted != access { trusted = access }
    if #available(macOS 27, *) {
      let offer = access && !collected && !skippedSnapshot && !snapshotAuthorized()
      if needsSnapshotAccess != offer { needsSnapshotAccess = offer }
    }
    if issue != reason { issue = reason }
  }

  func skipSnapshot() {
    skippedSnapshot = true
    needsSnapshotAccess = false
  }

  func didCollect() {
    guard step == .collect, !collected else { return }
    collected = true
    needsSnapshotAccess = false
    owner.pet.greet(celebrating: true)
  }

  func select(_ target: GuideZone) {
    guard step == .tour else { return }
    zone = target
    if target == .settings && !owner.expanded && !owner.busy {
      expandedForGear = true
      owner.expand(true)
    } else if target != .settings {
      releaseGear()
    }
    updateCue()
  }

  private func releaseGear() {
    guard expandedForGear else { return }
    expandedForGear = false
    if !owner.pinned && !owner.busy && owner.status.isHidden { owner.resumeHover() }
  }

  private func endTour() {
    cue?.orderOut(nil)
    cue = nil
    releaseGear()
  }

  // Point at the real hit targets without intercepting hover, clicks or drags.
  func updateCue() {
    guard step == .tour, window?.isKeyWindow == true, owner.panel.isVisible,
      !owner.busy, owner.status.isHidden, owner.expanded == (zone == .settings)
    else {
      cue?.orderOut(nil)
      return
    }
    let panel = cue ?? NSPanel.islandOverlay()
    panel.level = .init(rawValue: owner.panel.level.rawValue + 1)
    panel.hasShadow = false
    let layout = owner.geometry
    let offset = zone == .music && !owner.combined ? layout.notchWidth / 2 + 26 : 0
    let x = zone == .settings
      ? layout.anchor.x - layout.width / 2 + owner.header.settingsButton.frame.midX : layout.anchor.x
    let frame = CGRect(x: x - offset - 14, y: layout.anchor.y - layout.compact.height - 24,
                       width: 2 * offset + 28, height: 24)
    panel.setFrame(frame, display: false)
    panel.contentView = NSHostingView(rootView: HStack(spacing: 0) {
      ForEach(0..<(offset > 0 ? 2 : 1), id: \.self) { i in
        if i > 0 { Spacer() }
        Image(systemName: "chevron.up").font(.system(size: 13, weight: .heavy))
          .foregroundStyle(.orange).frame(width: 28, height: 20).background(.black, in: Capsule())
      }
    }.accessibilityHidden(true))
    panel.orderFrontRegardless()
    cue = panel
  }
}
