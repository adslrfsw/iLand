import AppKit

@MainActor private final class VolumeSlider: NSSlider {
  var tracking: ((Bool) -> Void)?

  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }
    tracking?(true)
    defer { tracking?(false) }
    super.mouseDown(with: event)
  }
}

@MainActor final class PlayerView: NSView {
  private let cover = NSImageView(), title = NSTextField(labelWithString: "")
  private let artist = NSTextField(labelWithString: "")
  private let time = NSTextField(labelWithString: "")
  private let trackLine = CALayer(), fill = CALayer()
  private let volume = VolumeSlider()
  private let output = NSButton()
  private let orderButton = NSButton()
  private var orderSession: NetEaseOrder.Session?
  private var orderPID: pid_t? { orderSession?.pid }
  private var lastOrder: (session: NetEaseOrder.Session, mode: NetEaseOrder)?
  private var orderSteps = 0
  private var orderRead: Task<Void, Never>?
  private var orderTask: Task<Void, Never>?
  var readOrder: @MainActor (pid_t) async -> NetEaseOrder? = { await NetEaseOrder.read(from: $0) }
  var sendOrder: @MainActor (NetEaseOrder, pid_t) async -> Bool = { await $0.apply(to: $1) }
  private let speaker = NSImageView()
  private var volumeDevice: UInt32?
  private var speakerSymbol = ""
  private var controls = [NSButton]()
  private(set) var track: Track?
  var send: ((Int) -> Void)?
  var seek: ((Double) -> Void)?
  var menuTracking: ((Bool) -> Void)?
  private var previewFraction: Double?
  private var gesture = PlayerGesture()
  private var colorTask: Task<Void, Never>?
  private var logoBundle: String?
  private var appLogo: NSImage?
  private var videoTime: DouyinClock.Reading?
  private var videoClock: Task<Void, Error>?
  var videoSource: (String, Double) -> DouyinClock.Reader = DouyinClock.reader
  private var lyrics = Lyrics()
  private var lyricLoad: Task<Void, Never>?
  private var lyricClock: Task<Void, Error>?
  private var feedback: Task<Void, Error>?
  private var accent: NSColor?
  private let defaults = UserDefaults.iLand
  let compact = NSView()
  private let thumbnail = NSImageView()
  let pulse = AudioPulse()

  init() {
    super.init(frame: .init(x: 0, y: 50, width: 480, height: 118))
    wantsLayer = true
    compact.wantsLayer = true
    for image in [cover, thumbnail] {
      image.wantsLayer = true
      image.layer?.masksToBounds = true
      image.layer?.cornerRadius = image === cover ? 12 : 5
      image.imageScaling = .scaleProportionallyUpOrDown
      image.contentTintColor = .white
    }
    compact.addSubview(thumbnail)
    compact.addSubview(pulse)
    cover.frame = .init(x: 21, y: 15, width: 88, height: 88)
    addSubview(cover)
    for label in [title, artist, time] {
      label.lineBreakMode = .byTruncatingTail
      label.maximumNumberOfLines = 1
      label.textColor = label === title ? .white : .lightGray
      addSubview(label)
    }
    title.font = .systemFont(ofSize: 16, weight: .semibold)
    title.frame = .init(x: 115, y: 82, width: 204, height: 22)
    artist.font = .systemFont(ofSize: 13)
    artist.frame = .init(x: 115, y: 62, width: 204, height: 18)
    time.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
    time.alignment = .right
    time.frame = .init(x: 334, y: 33, width: 122, height: 15)
    trackLine.frame = .init(x: 117, y: 39, width: 214, height: 4)
    trackLine.backgroundColor = NSColor(white: 1, alpha: 0.2).cgColor
    trackLine.cornerRadius = 2
    fill.backgroundColor = NSColor.systemMint.cgColor
    fill.cornerRadius = 2
    trackLine.addSublayer(fill)
    layer?.addSublayer(trackLine)
    orderButton.title = ""
    orderButton.frame = .init(x: 283, y: 62, width: 36, height: 40)
    orderButton.isHidden = true
    addIconButton(orderButton, target: self, action: #selector(cycleOrder), tint: .white)
    for (i, id) in [5, 2, 4].enumerated() {
      let button = NSButton(frame: .init(x: 324 + CGFloat(i) * 45, y: 62, width: 40, height: 40))
      button.title = ""
      button.tag = id
      addIconButton(button, target: self, action: #selector(press(_:)), tint: .white)
      controls.append(button)
    }
    speaker.frame = .init(x: 115, y: 9, width: 19, height: 17)
    speaker.contentTintColor = .lightGray
    addSubview(speaker)
    volume.controlSize = .small
    volume.frame = .init(x: 139, y: 7, width: 285, height: 21)
    volume.minValue = 0
    volume.maxValue = 1
    volume.isContinuous = true
    volume.trackFillColor = .white
    volume.target = self
    volume.action = #selector(changeVolume)
    volume.tracking = { [weak self] active in self?.menuTracking?(active) }
    addSubview(volume)
    output.title = ""
    output.frame = .init(x: 430, y: 5, width: 26, height: 25)
    addIconButton(output, target: self, action: #selector(outputs(_:)))
    refreshLanguage()
    isHidden = true
    compact.alphaValue = 0
  }
  required init?(coder: NSCoder) { fatalError() }

  func refreshLanguage() {
    volume.setAccessibilityLabel(localized("系统音量"))
    output.image = NSImage(systemSymbolName: "airplayaudio", accessibilityDescription: localized("音频输出"))
    output.toolTip = localized("切换系统音频输出")
    title.toolTip = localized("打开播放器")
    updateOrderIcon()
    updateSpeaker()
    guard let track else { return }
    title.stringValue = track.title ?? (track.isPlaying ? localized("正在播放") : localized("暂停"))
    updateControls(track, refreshAll: true)
    if track.artworkData == nil { displayCover(nil) }
  }

  @objc private func press(_ sender: NSButton) {
    if let id = track?.command(sender.tag) { send?(id) }
  }

  func positionCompact(in bounds: CGRect) {
    compact.frame = bounds
    let side = min(24, bounds.height - 6)
    thumbnail.frame = .init(x: 13, y: (bounds.height - side) / 2, width: side, height: side)
    pulse.frame = .init(x: bounds.width - 48, y: bounds.midY - 11, width: 37, height: 22)
  }

  func display(_ newTrack: Track?, idleApp: String? = nil) {
    let old = track
    let wasVisible = old != nil || logoBundle != nil
    let visible = newTrack != nil || idleApp != nil
    track = newTrack
    updateOrderSource(newTrack?.netEasePID)
    let changed = old?.title != newTrack?.title || old?.artist != newTrack?.artist
      || old?.processIdentifier != newTrack?.processIdentifier || old?.duration != newTrack?.duration
    let timelineChanged = changed || old?.shortVideoBundleIdentifier != newTrack?.shortVideoBundleIdentifier
      || old?.isPlaying != newTrack?.isPlaying || old?.playbackRate != newTrack?.playbackRate
      || old?.elapsedTimeMicros != newTrack?.elapsedTimeMicros
      || old?.timestampEpochMicros != newTrack?.timestampEpochMicros
    if timelineChanged { updateVideoClock() }
    if changed {
      previewFraction = nil
      reloadLyrics()
    }
    if newTrack == nil { isHidden = true }
    let playing = track?.isPlaying == true
    if wasVisible != visible {
      let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      NSAnimationContext.runAnimationGroup { context in
        context.duration = motion ? 0.22 : 0
        compact.animator().alphaValue = visible ? 1 : 0
      }
    }
    updateLyricClock()
    // A repeated media event (e.g. artwork only) can reuse the current keyframes.
    if timelineChanged || old?.album != newTrack?.album { pulse.follow(newTrack) }
    guard visible else {
      colorTask?.cancel()
      logoBundle = nil
      appLogo = nil
      cover.image = nil
      return
    }
    if old?.isPlaying != playing { thumbnail.alphaValue = playing ? 1 : 0.72 }
    updateArtwork(newTrack, after: old, idleApp: idleApp)
    guard let track else { return }
    title.stringValue = track.title ?? (playing ? localized("正在播放") : localized("暂停"))
    updateControls(track, refreshAll: old?.isPlaying != playing)
    tick()
  }

  private func updateControls(_ track: Track, refreshAll: Bool) {
    let playing = track.isPlaying
    for (index, b) in controls.enumerated() {
      b.isEnabled = track.command(b.tag) != nil
      guard b.image == nil || refreshAll else { continue }
      let symbol = ["backward.fill", playing ? "pause.fill" : "play.fill", "forward.fill"][index]
      let label = [localized("上一首"), playing ? localized("暂停") : localized("播放"), localized("下一首")][index]
      b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
        .withSymbolConfiguration(.init(pointSize: index == 1 ? 23 : 16, weight: .medium))
      b.toolTip = label
    }
  }

  func tick() {
    guard let track else { return }
    let now = Date()
    let duration = videoTime?.duration ?? track.duration
    let elapsed = previewFraction.map { $0 * duration }
      ?? videoTime?.position(at: now, rate: track.isPlaying ? track.playbackRate ?? 1 : 0)
      ?? track.elapsed(at: now)
    if feedback == nil {
      let line = lyrics.line(at: elapsed, advance: advance)
      let text = line.flatMap { $0.isEmpty ? nil : $0 } ?? track.artist ?? track.album ?? ""
      if artist.stringValue != text { artist.stringValue = text }
    }
    trackLine.isHidden = duration <= 0
    guard duration > 0 else {
      time.stringValue = ""
      return
    }
    func stamp(_ seconds: Double) -> String {
      let n = Int(min(seconds, 3_599_999))
      return String(format: "%d:%02d", n / 60, n % 60)
    }
    let stampText = stamp(elapsed) + " / " + stamp(duration)
    if time.stringValue != stampText { time.stringValue = stampText }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fill.frame = .init(
      x: 0, y: 0, width: trackLine.bounds.width * (elapsed / duration), height: 4)
    CATransaction.commit()
  }
}

extension PlayerView {
  var usesArtworkColor: Bool {
    get { !defaults.bool(forKey: "monochromePlayer") }
    set { defaults.set(!newValue, forKey: "monochromePlayer"); updateColors() }
  }

  private func displayCover(_ artwork: NSImage?, animated: Bool = false) {
    let large = artwork ?? appLogo
      ?? NSImage(systemSymbolName: "music.note", accessibilityDescription: localized("无封面"))
    let small = appLogo ?? large
    for (view, image) in [(cover, large), (thumbnail, small)] where view.image !== image {
      if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.24
        view.layer?.add(fade, forKey: "artwork")
      }
      view.layer?.backgroundColor = image === appLogo ? nil : NSColor(white: 0.15, alpha: 1).cgColor
      view.image = image
    }
  }

  private func updateArtwork(_ track: Track?, after old: Track?, idleApp: String?) {
    let data = track?.artworkData
    let fallback = track?.netEasePID != nil && data == nil ? Track.netEaseBundleID : idleApp
    let source = track?.shortVideoBundleIdentifier ?? fallback
    guard logoBundle != source || cover.image == nil || old?.artworkData != data else { return }
    if logoBundle != source {
      logoBundle = source
      appLogo = source.flatMap(Artwork.appLogo)
    }
    displayCover(data.flatMap { NSImage(data: $0) }, animated: old != nil)
    colorTask?.cancel()
    colorTask = Task { [weak self] in
      let color = await Task.detached(priority: .utility) { data.flatMap(Artwork.color) }.value
      guard !Task.isCancelled, let self else { return }
      accent = color
      updateColors()
    }
  }

  private func updateColors() {
    pulse.tint = usesArtworkColor ? accent : nil
    fill.backgroundColor = (pulse.tint ?? .systemMint).cgColor
  }

  var lyricsFolder: URL? {
    get { defaults.url(forKey: "lyricsFolder") }
    set { defaults.set(newValue, forKey: "lyricsFolder"); reloadLyrics() }
  }
  var advance: Double {
    get { defaults.double(forKey: "lyricsAdvance") }
    set { defaults.set(newValue, forKey: "lyricsAdvance"); tick() }
  }

  private func reloadLyrics() {
    lyricLoad?.cancel()
    lyrics = Lyrics()
    updateLyricClock()
    guard let folder = lyricsFolder, let track, let name = track.title else { tick(); return }
    lyricLoad = Task { [weak self] in
      let result = await Task.detached(priority: .utility) {
        Lyrics.load(folder: folder, title: name, artist: track.artist)
      }.value
      guard !Task.isCancelled else { return }
      self?.lyrics = result
      self?.tick()
      self?.updateLyricClock()
    }
  }

  override func viewDidHide() {
    super.viewDidHide()
    updateVideoClock()
    updateLyricClock()
  }
  override func viewDidUnhide() {
    super.viewDidUnhide()
    tick()
    refreshOrder()
    updateVideoClock()
    updateLyricClock()
    refreshVolume()
  }

  private func updateVideoClock() {
    videoClock?.cancel()
    videoClock = nil
    videoTime = nil
    guard !isHiddenOrHasHiddenAncestor, let track, let bundle = track.shortVideoBundleIdentifier,
          track.duration > 0 else { return }
    let read = videoSource(bundle, track.duration)
    let playing = track.isPlaying
    videoClock = Task { [weak self] in
      while !Task.isCancelled, self != nil {
        let value = await read()
        guard !Task.isCancelled else { return }
        // Equal samples must not reset the anchor while Douyin throttles background updates.
        if let value, self?.videoTime?.elapsed != value.elapsed {
          self?.videoTime = value
        }
        if self?.videoTime != nil { self?.tick() }
        guard playing else { return }
        try await Task.sleep(for: .milliseconds(value == nil ? 2000 : 200))
      }
    }
  }

  private func updateLyricClock() {
    guard !lyrics.isEmpty, track?.isPlaying == true, !isHiddenOrHasHiddenAncestor else {
      lyricClock?.cancel()
      lyricClock = nil
      return
    }
    guard lyricClock == nil else { return }
    lyricClock = Task { [weak self] in
      while self != nil {
        try await Task.sleep(for: .milliseconds(100))
        self?.tick()
      }
    }
  }

  private func message(_ text: String) {
    feedback?.cancel()
    artist.stringValue = text
    feedback = Task { [weak self] in
      try await Task.sleep(for: .seconds(1))
      self?.feedback = nil
      self?.tick()
    }
  }

  func updateOrderSource(_ pid: pid_t?) {
    guard orderPID != pid else { return }
    orderSession = pid.map(NetEaseOrder.Session.running)
    if let session = orderSession, let mode = session.remembered(in: defaults) {
      lastOrder = (session, mode)
    }
    orderRead?.cancel()
    orderRead = nil
    orderTask?.cancel()
    orderTask = nil
    orderSteps = 0
    feedback?.cancel()
    feedback = nil
    orderButton.isHidden = pid == nil || currentOrder == nil
    if pid != nil {
      updateOrderIcon()
      refreshOrder()
    }
    let right = pid == nil ? controls[0].frame.minX : orderButton.frame.minX
    for label in [title, artist] {
      label.frame.size.width = right - label.frame.minX - 5
    }
  }

  // Recheck on entry, not on every track or progress event. A returning
  // player may have changed mode outside iLand.
  private func refreshOrder() {
    guard let pid = orderPID, orderRead == nil, orderTask == nil else { return }
    let read = readOrder
    orderRead = Task { [weak self] in
      guard !Task.isCancelled else { return }
      let mode = await read(pid)
      guard !Task.isCancelled, let self, orderPID == pid else { return }
      orderRead = nil
      if let mode { rememberOrder(mode) }
      updateOrderIcon()
      orderButton.isHidden = false
    }
  }

  // Never use another player's last selection as the starting point.
  private var currentOrder: NetEaseOrder? {
    lastOrder?.session == orderSession ? lastOrder?.mode : nil
  }

  private func rememberOrder(_ mode: NetEaseOrder) {
    guard let session = orderSession else { return }
    lastOrder = (session, mode)
    session.remember(mode, in: defaults)
  }

  private func updateOrderIcon() {
    let label = currentOrder?.label
    let title = localized("播放顺序")
    let value = label?.title ?? localized("状态未知")
    let next = (currentOrder?.next ?? .sequential).label.title
    orderButton.image = NSImage(systemSymbolName: label?.symbol ?? "list.bullet",
      accessibilityDescription: label?.title ?? title)?
      .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
    orderButton.toolTip = "\(label == nil ? title + " · " : "")\(value) → \(next)"
    orderButton.setAccessibilityLabel(title)
    orderButton.setAccessibilityValue(value)
  }

  @objc private func cycleOrder() {
    guard let pid = orderPID else { return }
    orderSteps += 1
    guard orderTask == nil else { return }
    orderTask = Task { [weak self] in
      guard let self else { return }
      await orderRead?.value
      while !Task.isCancelled, orderSteps > 0 {
        orderSteps -= 1
        let mode = currentOrder?.next ?? .sequential
        let sent = await sendOrder(mode, pid)
        guard !Task.isCancelled, orderPID == pid else { return }
        guard sent else {
          orderSteps = 0
          if AXIsProcessTrusted() { message(localized("无法切换播放顺序")) }
          else { AppSetup.openAccessibilitySettings() }
          break
        }
        rememberOrder(mode)
        updateOrderIcon()
        message(mode.label.title)
      }
      if !Task.isCancelled { orderTask = nil }
    }
  }

  @objc private func outputs(_ button: NSButton) {
    let menu = NSMenu()
    let current = AudioOutput.current
    for device in AudioOutput.devices() {
      let item = menu.addItem(withTitle: device.name, action: #selector(selectOutput(_:)), keyEquivalent: "")
      item.tag = Int(device.id)
      item.target = self
      item.state = device.id == current ? .on : .off
    }
    guard !menu.items.isEmpty else { message(localized("未找到可用的输出设备")); return }
    menuTracking?(true)
    defer { menuTracking?(false) }
    menu.popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.maxY), in: button)
  }

  @objc private func selectOutput(_ item: NSMenuItem) {
    if !AudioOutput.select(UInt32(item.tag)) { message(localized("无法切换输出设备")) }
    refreshVolume()
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    return hit === title || hit === cover || hit === artist ? self : hit
  }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if trackLine.frame.insetBy(dx: -3, dy: -8).contains(point), let track, track.duration > 0 {
      scrub(point.x)
    } else if title.frame.contains(point) || cover.frame.contains(point) {
      guard let pid = track?.processIdentifier, let app = NSRunningApplication(processIdentifier: pid),
            app.activate() else { message(localized("无法唤起播放器")); return }
    }
  }

  private func scrub(_ x: CGFloat) {
    previewFraction = min(1, max(0, (x - trackLine.frame.minX) / trackLine.frame.width))
    tick()
  }

  override func mouseDragged(with event: NSEvent) {
    guard previewFraction != nil else { return }
    scrub(convert(event.locationInWindow, from: nil).x)
  }

  override func mouseUp(with event: NSEvent) {
    guard previewFraction != nil, let track else { return }
    scrub(convert(event.locationInWindow, from: nil).x)
    if let previewFraction { seek?(previewFraction * track.duration) }
    previewFraction = nil
  }

  override func scrollWheel(with event: NSEvent) {
    switch gesture.update(event) {
    case .command(let code):
      if let id = track?.command(code) { send?(id) }
    case .volume(let step): adjustVolume(step)
    case nil: break
    }
  }

  func refreshVolume() {
    guard !isHiddenOrHasHiddenAncestor else { return }
    let state = AudioOutput.outputLevel
    volumeDevice = state?.device
    volume.isEnabled = state.map { AudioOutput.canAdjust($0.device) } ?? false
    volume.floatValue = state?.level ?? 0
    updateSpeaker()
  }

  private func updateSpeaker() {
    let percent = Int((volume.floatValue * 100).rounded())
    volume.toolTip = volume.isEnabled ? localized("系统音量 \(percent)%") : localized("此设备不支持调音量")
    let symbol = percent == 0 ? "speaker.slash.fill" :
      "speaker.wave.\(percent < 34 ? 1 : percent < 67 ? 2 : 3).fill"
    guard speakerSymbol != symbol else { return }
    speakerSymbol = symbol
    speaker.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
  }

  @objc private func changeVolume() {
    guard let volumeDevice, AudioOutput.setVolume(volume.floatValue, device: volumeDevice) else {
      refreshVolume()
      message(localized("无法调节当前设备音量"))
      return
    }
    updateSpeaker()
  }

  private func adjustVolume(_ step: Float) {
    defer { refreshVolume() }
    if let value = AudioOutput.adjust(step) { message(localized("系统音量 \(value)%")) }
    else { message(localized("此设备不支持调音量")) }
  }
}
