import AppKit

enum PetSide: String, CaseIterable {
  case left, right, hidden
  @MainActor var title: String {
    switch self {
    case .right: localized("右侧")
    case .left: localized("左侧")
    case .hidden: localized("隐藏")
    }
  }
}

// The panel follows the visible edge. Change edges only while fully tucked away.
struct PetSlide {
  private(set) var edge: PetSide
  private(set) var reveal: CGFloat
  private var target: PetSide
  private var start: Double = 0
  private var initial: CGFloat = 0

  init(_ side: PetSide) {
    edge = side
    target = side
    reveal = side == .hidden ? 0 : 1
  }

  var finished: Bool { edge == target && reveal == (target == .hidden ? 0 : 1) }

  mutating func select(_ side: PetSide, at time: Double) {
    target = side
    if reveal == 0 { edge = side }
    initial = reveal
    start = time
  }

  mutating func advance(at time: Double) {
    guard !finished else { return }
    // Carry any time past retraction into the reveal, even on a missed frame.
    let retraction = 0.050 * initial
    if edge != target, time >= start + retraction {
      start += retraction
      edge = target
      reveal = 0
      initial = 0
      if edge == .hidden { return }
    }
    let emerging = edge == target
    let duration = emerging ? 0.075 * (1 - initial) : retraction
    let t = time >= start + duration ? 1 : max(0, (time - start) / duration)
    let eased = t * t * (3 - 2 * t)
    reveal = emerging ? initial + (1 - initial) * eased : initial * (1 - eased)
  }
}

enum PetActivity {
  case idle, music, shortVideo

  var stillPose: PetPose {
    switch self {
    case .idle: .idle
    case .music: .listening
    case .shortVideo: .phone(.watching)
    }
  }
}

enum PetPose: Equatable {
  case idle, blink, flick, lean, peek, happy, listening, nod, deepNod
  case glanceLeft, glanceRight, yawn, asleep
  case phone(PhoneFrame)

  var dozing: Bool { self == .yawn || self == .asleep }
  var wearsHeadphones: Bool { self == .listening || self == .nod || self == .deepNod }
  var gaze: Int { self == .glanceLeft ? -1 : self == .glanceRight ? 1 : 0 }
  var headDrop: CGFloat {
    switch self {
    case .nod, .phone(.touch): 1.0 / 3
    case .deepNod: 2.0 / 3
    case .yawn: -2.0 / 3
    case .asleep: 4.0 / 3
    default: 0
    }
  }

  static func music(at time: Double) -> PetPose {
    let phase = time * 2 * Double.pi / 0.94
    let depth = (1 - cos(phase)) * (0.84 + 0.16 * cos(phase / 2))
    return depth < 0.5 ? .listening : depth < 1.5 ? .nod : .deepNod
  }
}

@MainActor extension Kitten {
  var thumbnail: NSImage { sprite(.idle, scale: 1, resting: 0) }

  func sprite(_ pose: PetPose, scale: CGFloat, resting: CGFloat = 1, mirrored: Bool = false) -> NSImage {
    let image = NSImage(size: NSSize(width: CGFloat(Self.width) * scale, height: CGFloat(Self.height) * scale))
    image.lockFocus()
    let context = NSGraphicsContext.current?.cgContext
    context?.setShouldAntialias(false)
    if mirrored { context?.translateBy(x: image.size.width, y: 0) }
    context?.scaleBy(x: mirrored ? -scale : scale, y: scale)
    draw(pose, resting: resting)
    image.unlockFocus()
    return image
  }
}

@MainActor final class PixelPet: NSView {
  private let defaults: UserDefaults
  init(defaults: UserDefaults = .iLand) {
    self.defaults = defaults
    super.init(frame: .zero)
    isHidden = side == .hidden
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityChanged(_:)),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
  }

  required init?(coder: NSCoder) { nil }

  private(set) lazy var side = PetSide(rawValue: defaults.string(forKey: "petSide") ?? "") ?? .right
  private(set) lazy var skin = Kitten.bundled.first { $0.id == defaults.string(forKey: "petSkin") } ?? Kitten.bundled[0]
  private(set) var pose = PetPose.idle { didSet { if pose != oldValue { needsDisplay = true } } }
  private(set) var resting: CGFloat = 0
  private(set) var activity = PetActivity.idle
  private var motion: Task<Void, Error>?
  private var reaction: PetPose? { didSet { needsDisplay = true } }
  private var greeting: Task<Void, Error>?
  private var gaze = PetPose.idle
  private var lastMovement = ContinuousClock.now

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { resetMotion() }
    else { motion?.cancel() }
  }

  func setActivity(_ next: PetActivity, newClip: Bool = false) {
    guard next != activity || (next == .shortVideo && newClip) else { return }
    activity = next
    resetMotion(swipeNow: newClip)
  }

  // Briefly draw over the current activity. Music and video keep their timing.
  func greet(celebrating: Bool = false) {
    guard !isHidden, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    greeting?.cancel()
    let frames: [(PetPose, Int)] = celebrating
      ? [(.happy, 370), (.blink, 100), (.happy, 620)]
      : [(.lean, 110), (.peek, 440), (.lean, 100), (.blink, 130)]
    greeting = Task { [weak self] in
      for (pose, ms) in frames {
        try Task.checkCancellation()
        self?.reaction = pose
        try await Task.sleep(for: .milliseconds(ms))
      }
      self?.reaction = nil
    }
  }

  @objc private func accessibilityChanged(_ notification: Notification) {
    greeting?.cancel()
    reaction = nil
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { finishSlide() }
    resetMotion()
  }

  private func resetMotion(swipeNow: Bool = false) {
    motion?.cancel()
    motion = nil
    gaze = .idle
    pose = activity.stillPose
    guard !isHidden, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    switch activity {
    case .music: updateNod()
    case .shortVideo: watchPhone(swipeNow: swipeNow)
    case .idle where resting > 0:
      lastMovement = .now
      settle()
    case .idle:
      motion = Task { [weak self] in
        while !Task.isCancelled {
          try await Task.sleep(for: .seconds(Int.random(in: 32...85)))
          guard let self else { return }
          guard window?.isVisible == true else { continue }
          let frames: [(PetPose, Int)]
          switch Int.random(in: 0...3) {
          case 0: frames = [(.flick, 140), (.idle, 110), (.flick, 90)]
          case 1: frames = [(.lean, 140), (.peek, 360), (.lean, 140)]
          default: frames = [(.blink, 155)]
          }
          for (frame, duration) in frames {
            pose = frame
            try await Task.sleep(for: .milliseconds(duration))
          }
          pose = .idle
        }
      }
    }
  }

  private func watchPhone(swipeNow: Bool) {
    motion = Task { [weak self] in
      if !swipeNow { try await Task.sleep(for: .milliseconds(850)) }
      while self != nil {
        for (frame, duration) in PhoneFrame.cycle {
          try Task.checkCancellation()
          self?.pose = .phone(frame)
          try await Task.sleep(for: .milliseconds(duration))
        }
      }
    }
  }

  // Use the island's existing hover events. Only a change of direction starts a new glance.
  func look(at iconOffset: CGFloat?) {
    guard resting > 0, !isHidden, activity == .idle, motion != nil else { return }
    lastMovement = .now
    let x = (iconOffset ?? 0) * (slide.edge == .left ? -1 : 1)
    let direction: PetPose = x < -28 ? .glanceLeft : x > 28 ? .glanceRight : .idle
    guard direction != gaze || pose.dozing else { return }
    gaze = direction
    if pose.dozing { pose = .idle }
    settle()
  }

  private func settle() {
    motion?.cancel()
    motion = Task { [weak self, gaze] in
      try await Task.sleep(for: .milliseconds(gaze == .idle ? 180 : 95))
      self?.pose = gaze
      // Moving within a single icon postpones the nap without rescheduling on each event.
      while let last = self?.lastMovement {
        try await Task.sleep(until: last + .seconds(45), clock: .continuous)
        if last == self?.lastMovement { break }
      }
      try Task.checkCancellation()
      self?.pose = .yawn
      try await Task.sleep(for: .milliseconds(640))
      self?.pose = .asleep
    }
  }

  private func updateNod() {
    let now = CACurrentMediaTime()
    // Find the next visible pose change on the original 1.88 s cycle.
    let current = PetPose.music(at: now)
    pose = current
    var frames = 1
    while frames < 120 && PetPose.music(at: now + Double(frames) / 120) == current {
      frames += 1
    }
    motion = Task { [weak self] in
      try await Task.sleep(for: .seconds(Double(frames) / 120), tolerance: .zero)
      try Task.checkCancellation()
      self?.updateNod()
    }
  }

  private lazy var slide = PetSlide(side)
  private var slideLink: CADisplayLink?
  var edgeChanged: (() -> Void)?

  static let slot: CGFloat = 34
  var offset: CGFloat { isHidden ? 0 : (slide.edge == .right ? 1 : -1) * Self.slot / 2 }

  func position(beside row: CGRect, notchWidth: CGFloat, progress: CGFloat) {
    let size = CGFloat(Kitten.width) * pixelSize(height: row.height)
    // As the wings open, leave the cat beside the physical notch, clear of the controls.
    let compact = row.width / 2 - size / 12
    let distance = compact + (notchWidth / 2 + 5 - compact) * progress
    let x = row.midX + (slide.edge == .right ? distance : -distance - size)
    let scale = window?.backingScaleFactor ?? 2
    frame = CGRect(x: (x * scale).rounded() / scale, y: row.minY, width: size, height: row.height)
    let wasCompact = resting == 0
    let step = (progress * progress * 13).rounded() / 13
    if step != resting {
      resting = step
      needsDisplay = true
      if wasCompact != (step == 0), activity == .idle { resetMotion() }
    }
  }

  func select(side: PetSide) {
    guard side != self.side else { return }
    let previous = slide.edge
    self.side = side
    defaults.set(side.rawValue, forKey: "petSide")
    if let host = superview, window?.isVisible == true, alphaValue > 0,
       window?.screen != nil,
       !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      slide.select(side, at: CACurrentMediaTime())
      if !slide.finished && slideLink == nil {
        let link = host.displayLink(target: self, selector: #selector(advanceSlide(_:)))
        link.add(to: .main, forMode: .common)
        slideLink = link
      }
    } else {
      slide = PetSlide(side)
    }
    updateSlide(from: previous)
  }

  @objc private func advanceSlide(_ link: CADisplayLink) {
    let previous = slide.edge
    slide.advance(at: link.targetTimestamp)
    updateSlide(from: previous)
  }

  func finishSlide() {
    guard slideLink != nil else { return }
    let previous = slide.edge
    slide = PetSlide(side)
    updateSlide(from: previous)
  }

  private func updateSlide(from previous: PetSide) {
    if slide.finished {
      slideLink?.invalidate()
      slideLink = nil
    }
    if previous != slide.edge {
      isHidden = slide.edge == .hidden
      if activity == .idle || isHidden || previous == .hidden { resetMotion() }
      edgeChanged?()
    }
    needsDisplay = true
  }

  func select(skin: Kitten) {
    self.skin = skin
    defaults.set(skin.id, forKey: "petSkin")
    needsDisplay = true
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private func pixelSize(height: CGFloat) -> CGFloat {
    let scale = window?.backingScaleFactor ?? 2
    return max(1, floor(min(1.5, height / CGFloat(Kitten.height)) * scale)) / scale
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    context.setShouldAntialias(false)
    let pixel = pixelSize(height: bounds.height)
    context.clip(to: bounds)
    let scale = window?.backingScaleFactor ?? 2
    let travel = ((1 - slide.reveal) * bounds.width * scale).rounded() / scale
    let shift = slide.edge == .left ? travel : -travel
    context.translateBy(x: bounds.midX + shift, y: bounds.midY)
    context.scaleBy(x: slide.edge == .left ? -pixel : pixel, y: pixel)
    context.translateBy(x: -12, y: -10)
    skin.draw(reaction ?? pose, resting: resting)
  }
}
