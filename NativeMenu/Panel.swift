import AppKit

@MainActor final class Launcher: NSObject {
  let panel = NSPanel.islandOverlay(interactive: true)
  let root = NotchView()
  let indicators = Indicators()
  let pet: PixelPet
  let content = NSView()
  lazy var settings = IslandSettings(self)
  var guide: FirstRunGuide?
  let hint = NSTextField(labelWithString: "")
  let status = NSTextField(labelWithString: "")
  let header = IslandHeader()
  let updates = AppUpdates()
  private(set) lazy var media = PanelPlayback(self, defaults: defaults)
  var geometry = PanelGeometry()
  let motion = PanelMotion()

  private let events = SystemEvents()
  let banner = EventBanner()

  enum Section { case icons, music }
  private var section = Section.icons
  private let defaults: UserDefaults
  private(set) var combined: Bool
  var showsIcons: Bool { combined || section == .icons || player.track == nil }
  var showsPlayer: Bool { player.track != nil && (combined || section == .music) }
  var canSwitchSection: Bool { !combined && !adding && status.isHidden && player.track != nil }

  lazy var commandDrag = CommandDrag(defaults: defaults)
  let preview = DragPreview()
  let glyphs = MenuGlyphs()
  lazy var snapshots = MenuSnapshotCache(self)
  var overflowTask: Task<Void, Never>?
  var menuReadings: Task<Void, Never>?
  var store = URL.applicationSupportDirectory.appending(path: AppIdentity.folder).appending(path: "items.json")
  var collection = MenuEntryStore()
  lazy var runningBundles = { [recovery] in recovery.runningBundles() }
  var icons = IconLayout([], active: [], width: 480)
  let live = LiveItems()
  var buttons = [IslandButton]()
  var lastSample: SystemSample?
  let hiding: MenuBackend
  lazy var recovery = MenuRecovery(self)
  var menuAction: MenuClick?
  let safety = MenuSafety()
  var updatingPolicy = false
  var needsPolicyRefresh = false

  private let iconHint = IconHint()
  private weak var hoveredButton: IslandButton? {
    didSet {
      guard oldValue !== hoveredButton else { return }
      oldValue?.hover = false
      hoveredButton?.hover = true
      iconHint.track(hoveredButton)
      if hoveredButton == nil { pet.look(at: nil) }
    }
  }
  enum Interaction { case drop, resolving, snapshot, reorder, menu, player, legacy }
  private var interactions = Set<Interaction>()
  var busy: Bool { !interactions.isEmpty }
  var adding: Bool { interactions.contains(.drop) }
  var runningAppsPending = false
  var playbackLayoutPending = false

  func beginInteraction(_ kind: Interaction) {
    snapshots.cancel()
    interactions.insert(kind)
    if kind == .menu { runningAppsPending = true }
    delay?.cancel()
    hoveredButton = nil
  }

  // Commit against the same slots the user saw. A commit can start another
  // interaction (e.g. legacy hiding), so only the last one resumes hover.
  func endInteraction(_ kind: Interaction, commit: () -> Void = {}) {
    guard interactions.remove(kind) != nil else { return }
    commit()
    guard !busy else { return }
    flushPanelUpdates()
    resumeHover()
  }

  var expanded = false
  var pinned = false {
    didSet {
      guard pinned != oldValue else { return }
      header.updatePin(pinned)
      if pinned {
        delay?.cancel()
        expand(true)
      } else {
        resumeHover()
      }
    }
  }
  private(set) var delay: Task<Void, Error>?
  private(set) var notice: Task<Void, Error>?
  private var refreshTask: Task<Void, Error>?

  init(defaults: UserDefaults = .iLand, hiding: MenuBackend = .current) {
    self.defaults = defaults
    pet = PixelPet(defaults: defaults)
    self.hiding = hiding
    combined = defaults.bool(forKey: "combinedExpansion")
    super.init()
    if case .spacer(let spacer) = hiding {
      spacer.overlay = panel
      // Keep the drop target and its hit region aligned during Show Desktop.
      panel.collectionBehavior.insert(.stationary)
    }
    panel.allowsToolTipsWhenApplicationIsInactive = true
    header.install(on: self)
  }

  func show(on screen: NSScreen) {
    panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 3)
    panel.hasShadow = false
    panel.acceptsMouseMovedEvents = true
    panel.appearance = NSAppearance(named: .darkAqua)
    panel.contentView = root
    root.hoverChanged = { [weak self] inside in self?.hover(inside) }
    root.pointerMoved = { [weak self] point in self?.updateButtonHover(at: point) }
    root.wantsLayer = true
    settings.updateBackdrop()
    root.layer?.addSublayer(root.backdrop)
    root.addSubview(indicators)
    root.addSubview(pet)
    pet.edgeChanged = { [weak self] in self?.sizeWindow() }
    root.addSubview(content)
    media.start()

    NotificationCenter.default.addObserver(self, selector: #selector(refreshSystemLanguage(_:)),
      name: NSLocale.currentLocaleDidChangeNotification, object: nil)

    hint.alignment = .center
    content.addSubview(hint)
    status.maximumNumberOfLines = 2
    status.lineBreakMode = .byWordWrapping
    status.alignment = .center
    status.isHidden = true
    status.textColor = .systemOrange
    content.addSubview(status)
    attach(to: screen)
    panel.orderFrontRegardless()
    configureEvents()
    loadEntries()
    safety.load(beside: store)
    recovery.observeApplications { [weak media] in media?.applicationsChanged($0) }
    rebuild()
    recovery.start()
    updates.onReminder = { [weak self] available in
      self?.header.showUpdateDot(available)
      self?.settings.refresh()
    }
    updates.start()
    startRefreshLoop()
  }

  private func startRefreshLoop() {
    refreshTask = Task { [weak self] in
      while !Task.isCancelled {
        try await Task.sleep(for: .seconds(1))
        guard let self else { return }
        recovery.checkAccess()
        refreshPanel()
      }
    }
  }

  func refreshPanel() {
    events.refresh(trusted: recovery.trusted)
    guard !busy, !motion.isAnimating else { return }
    refresh()
    flushPanelUpdates()
    if expanded && showsPlayer {
      player.tick()
      player.refreshVolume()
    }
  }

  func selectLanguage(_ language: AppLanguage) {
    Localization.select(language, in: defaults)
    refreshLanguage()
  }

  @objc func refreshSystemLanguage(_ notification: Notification) {
    if Localization.selection == .system && Localization.refresh() { refreshLanguage() }
  }

  private func refreshLanguage() {
    settings.refreshLanguage()
    guide?.refreshLanguage()
    header.refreshLanguage(pinned: pinned, showsIcons: showsIcons)
    player.refreshLanguage()
    for button in buttons { button.updateAccessibility() }
    if !busy { layoutIcons() }
  }

  var eventsEnabled: Bool {
    get { !defaults.bool(forKey: "disableEventBanner") }
    set { defaults.set(!newValue, forKey: "disableEventBanner"); configureEvents() }
  }

  private func configureEvents() {
    guard eventsEnabled else { events.stop(); banner.hide(); return }
    events.start { [weak self] event in self?.presentEvent(event) }
  }

  func previewEvent() { presentEvent(banner.preview(), preview: true) }

  private func presentEvent(_ event: IslandEvent, preview: Bool = false) {
    guard !busy, status.isHidden, !motion.isAnimating, preview || !expanded else { return }
    banner.show(event, on: panel, center: geometry.anchor.x, notchWidth: geometry.notchWidth)
  }

  func clearIconHover() { hoveredButton = nil }

  func updateButtonHover(at point: CGPoint) {
    guard expanded, !busy, !content.isHidden else { return }
    let local = content.convert(point, from: nil)
    hoveredButton = buttons.first { !$0.isHidden && $0.frame.contains(local) }
    pet.look(at: hoveredButton.map { $0.frame.midX - content.bounds.midX })
  }

  func resumeHover() { hover(panel.frame.contains(NSEvent.mouseLocation)) }

  func hover(_ inside: Bool) {
    if !inside { hoveredButton = nil }
    delay?.cancel()
    guard !busy, !pinned, status.isHidden else { return }
    delay = Task {
      try await Task.sleep(for: .milliseconds(inside ? 110 : 300))
      if panel.frame.insetBy(dx: -0.5, dy: -0.5).contains(NSEvent.mouseLocation) == inside {
        if inside && !expanded {
          section = hoverSection(at: NSEvent.mouseLocation.x)
        }
        expand(inside)
      }
    }
  }

  func hoverSection(at screenX: CGFloat) -> Section {
    let distance = abs(screenX - geometry.anchor.x)
    guard !combined, player.track != nil,
          distance > geometry.notchWidth / 2, distance <= geometry.compact.width / 2 else { return .icons }
    return .music
  }

  func setCombined(_ value: Bool) {
    combined = value
    defaults.set(value, forKey: "combinedExpansion")
    showIcons()
  }

  func showIcons() {
    section = .icons
    if motion.switchFrom != nil { finishAnimation() }
    sizeWindow()
  }

  func displayTrack(_ track: Track?, idleApp: String? = nil) {
    if track == nil { section = .icons }
    player.display(track, idleApp: idleApp)
    player.isHidden = !showsPlayer
  }

  @objc func switchSection() {
    guard expanded, canSwitchSection, !busy, !motion.isAnimating else { return }
    let previous = bodyHeight
    section = showsIcons ? .music : .icons
    if showsIcons { refresh() }
    delay?.cancel()
    animateSection(from: previous)
  }

  func expand(_ value: Bool) {
    guard value != expanded else { return }
    if motion.switchFrom != nil { finishAnimation() }
    if !value {
      overflowTask?.cancel()
      overflowTask = nil
      hoveredButton = nil
      menuReadings?.cancel()
      menuReadings = nil
    }
    banner.hide()
    expanded = value
    if value && showsIcons { refresh() }
    animateExpansion()
    guide?.updateCue()
  }

  func notify(_ message: String) {
    status.stringValue = message
    let height = min(38, max(22, status.sizeThatFits(NSSize(width: 428, height: 38)).height))
    status.setFrameSize(NSSize(width: 428, height: height))
    status.isHidden = false
    showIcons()
    expand(true)
    notice?.cancel()
    notice = Task {
      try await Task.sleep(for: .seconds(2))
      status.isHidden = true
      layoutIcons()
      resumeHover()
    }
  }
}

extension Launcher: NSApplicationDelegate {
  // An explicit reopen must work even while the island is busy or unreachable.
  // Launching at login and activating a settings window don't take this path.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    settings.show(tab: .icons)
    return false
  }

  func applicationWillTerminate(_ notification: Notification) {
    guide?.dismiss()
    refreshTask?.cancel()
    delay?.cancel()
    notice?.cancel()
    recovery.stop()
    events.stop()
    banner.hide()
    stopAnimations()
    media.stop()
  }
}
