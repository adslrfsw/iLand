import AppKit

enum PulseStyle: String, CaseIterable {
  case balanced = "A"
  case centered = "B"

  @MainActor var title: String { self == .balanced ? localized("A · 三峰") : localized("B · 中央主峰") }
  // Height anchors across the row. Interpolation keeps neighboring bars connected visually.
  var profile: [Double] {
    switch self {
    case .balanced:
      return [0, 0.12, 0.43, 0.73, 0.49, 0.26, 0.58, 1, 0.62, 0.31, 0.24, 0.51, 0.36, 0.13, 0]
    case .centered:
      return [0, 0.13, 0.32, 0.19, 0.28, 0.54, 0.82, 1, 0.82, 0.54, 0.28, 0.19, 0.32, 0.13, 0]
    }
  }

  @MainActor var preview: NSImage {
    var sample = PulseBars(varies: false)
    sample.display(.init(id: 0, age: 0.06, strength: 0.81))
    let icon = NSImage(size: NSSize(width: 30, height: 16))
    icon.lockFocus()
    NSColor.black.setStroke()
    sample.path(in: CGRect(origin: .zero, size: icon.size), style: self).stroke()
    icon.unlockFocus()
    icon.isTemplate = true
    return icon
  }
}

// A repeatable visual timeline. No audio data or player PID is needed.
struct NaturalPulse {
  private let seed: UInt64
  private let interval: Double
  private let position: Double
  private let start: Double
  private let rate: Double

  init(_ track: Track, now: Double, date: Date) {
    let key = [track.title ?? "", track.artist ?? "", track.album ?? ""].joined(separator: "\u{0}")
    seed = key.utf8.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
    interval = 0.20 + Double(seed % 101) / 1000
    position = track.elapsed(at: date)
    start = now
    rate = track.playbackRate ?? 1
  }

  struct Variation: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9e3779b97f4a7c15
      var x = state
      x = (x ^ (x >> 30)) &* 0xbf58476d1ce4e5b9
      x = (x ^ (x >> 27)) &* 0x94d049bb133111eb
      return x ^ (x >> 31)
    }
  }

  struct Crest {
    let id: UInt64
    let age: Double
    let strength: Double
  }

  func crest(at now: Double) -> Crest {
    let time = max(0, position + (now - start) * rate)
    var index = UInt64(min(time, 1e14) / interval)
    var variation = Variation(state: seed &+ index)
    // Only odd beats can be skipped. The previous even beat is always present.
    if !index.isMultiple(of: 2), Double.random(in: 0..<1, using: &variation) <= 0.62 {
      index -= 1
      variation = Variation(state: seed &+ index)
    }
    let amount = Double.random(in: 0..<1, using: &variation)
    let strength = switch index % 4 {
    case 0: 0.74 + 0.25 * amount
    case 2: 0.38 + 0.44 * amount
    default: 0.24 + 0.41 * amount
    }
    return Crest(id: seed &+ index, age: time - Double(index) * interval, strength: strength)
  }
}

struct PulseBars {
  private let varies: Bool
  private var offsets = [Double]()

  init(varies: Bool = true) { self.varies = varies }

  // Box–Muller samples, smoothed across neighbours with unit variance.
  static func variations(seed: UInt64) -> [Double] {
    var random = NaturalPulse.Variation(state: seed)
    let count = 23
    var noise = [Double]()
    noise.reserveCapacity(count + 3)
    while noise.count < count + 2 {
      let radius = sqrt(-2 * log(1 - Double.random(in: 0..<1, using: &random)))
      let angle = Double.random(in: 0..<(2 * .pi), using: &random)
      noise.append(radius * cos(angle))
      noise.append(radius * sin(angle))
    }
    return (0..<count).map { i in
      (noise[i] + 2 * noise[i + 1] + noise[i + 2]) / sqrt(6)
    }
  }

  private var center = 0.0
  private var outer = 0.0

  private var lastCrest: UInt64?

  mutating func display(_ crest: NaturalPulse.Crest) {
    if varies && lastCrest != crest.id {
      offsets = Self.variations(seed: crest.id)
      lastCrest = crest.id
    }
    let age = crest.age
    let peak = crest.strength
    func pulse(_ time: Double) -> Double {
      if time <= 0 { return 0 }
      if time < 0.032 {
        let remaining = 1 - time / 0.032
        return peak * (1 - remaining * remaining * remaining)
      }
      let remaining = max(0, 1 - (time - 0.032) / 0.54)
      return peak * remaining * remaining
    }
    center = pulse(age + 0.008)
    outer = pulse(age - 0.012)
  }

  func heights(style: PulseStyle, count: Int) -> [Double] {
    guard count > 1 else { return [] }
    let anchors = style.profile
    return (0..<count).map { i in
      let x = Double(i) / Double(count - 1)
      let position = x * Double(anchors.count - 1)
      let index = min(Int(position), anchors.count - 2)
      let t = position - Double(index)
      let blend = t * t * (3 - 2 * t)
      let height = anchors[index] + (anchors[index + 1] - anchors[index]) * blend
      let edge = abs(2 * x - 1)
      let base = height * (center + (outer - center) * edge * edge)
      guard !offsets.isEmpty else { return base }
      let sample = offsets[Int((x * Double(offsets.count - 1)).rounded())]
      // Keep the tallest bar close to the crest height while the shoulders vary more.
      let spread = 0.065 + 0.255 * (1 - height)
      return min(1, base * (1 + spread * min(2.5, max(-2.5, sample))))
    }
  }

  @MainActor func path(in bounds: CGRect, style: PulseStyle, scale: CGFloat = 2) -> NSBezierPath {
    let path = NSBezierPath()
    path.lineWidth = 1
    path.lineCapStyle = .round
    let pitch: CGFloat = scale >= 2 ? 1.5 : 2
    let half = Int((bounds.width - 2) / (2 * pitch))
    guard half > 0 else { return path }
    let start = round((bounds.midX - CGFloat(half) * pitch - 0.5) * scale) / scale + 0.5
    for (index, height) in heights(style: style, count: half * 2 + 1).enumerated() {
      let x = start + CGFloat(index) * pitch
      let radius = 0.3 + height * (bounds.height / 2 - 1.3)
      path.move(to: CGPoint(x: x, y: bounds.midY - radius))
      path.line(to: CGPoint(x: x, y: bounds.midY + radius))
    }
    return path
  }
}

@MainActor final class AudioPulse: NSView {
  private let waveform = CAShapeLayer()
  private var refill: Task<Void, Error>?
  private var natural: NaturalPulse?
  var obscured = false {
    didSet { if obscured != oldValue { schedule() } }
  }
  private let defaults = UserDefaults.iLand
  private(set) lazy var style =
    PulseStyle(rawValue: defaults.string(forKey: "pulseStyle") ?? "") ?? .balanced
  var tint: NSColor? { didSet { updateColor() } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    waveform.fillColor = nil
    waveform.lineCap = .round
    waveform.lineWidth = 1
    layer?.addSublayer(waveform)
    updateColor()
  }

  required init?(coder: NSCoder) { nil }

  private func updateColor() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    waveform.strokeColor = (tint ?? NSColor(white: style == .balanced ? 0.95 : 0.82, alpha: 1)).cgColor
    CATransaction.commit()
  }

  func select(_ style: PulseStyle) {
    self.style = style
    defaults.set(style.rawValue, forKey: "pulseStyle")
    updateColor()
    schedule()
  }

  override func setFrameSize(_ newSize: NSSize) {
    let changed = newSize != frame.size
    super.setFrameSize(newSize)
    if changed { schedule() }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    schedule()
  }

  func follow(_ track: Track?) {
    natural = track.flatMap { $0.isPlaying ? NaturalPulse($0, now: CACurrentMediaTime(), date: Date()) : nil }
    schedule()
  }

  // Supply overlapping windows on the same absolute timeline. The compositor
  // advances the animation without waking AppKit on every display refresh.
  private func schedule() {
    refill?.cancel()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let scale = window?.backingScaleFactor ?? 2
    waveform.frame = bounds
    waveform.contentsScale = scale
    guard let natural, !obscured, !bounds.isEmpty else {
      waveform.removeAnimation(forKey: "pulse")
      let baseline = CGMutablePath()
      if bounds.width > 4 {
        baseline.move(to: CGPoint(x: bounds.minX + 2, y: bounds.midY))
        baseline.addLine(to: CGPoint(x: bounds.maxX - 2, y: bounds.midY))
      }
      waveform.path = baseline
      return
    }
    let fps = min(120, max(1, window?.screen?.maximumFramesPerSecond ?? 60))
    let start = floor(CACurrentMediaTime() * Double(fps)) / Double(fps)
    var bars = PulseBars()
    let animation = CAKeyframeAnimation(keyPath: "path")
    animation.values = (0..<(fps * 2)).map { i in
      bars.display(natural.crest(at: start + Double(i) / Double(fps)))
      return bars.path(in: bounds, style: style, scale: scale).cgPath
    }
    animation.duration = 2
    animation.calculationMode = .discrete
    animation.beginTime = waveform.convertTime(start, from: nil)
    animation.preferredFrameRateRange = .init(minimum: Float(min(60, fps)), maximum: Float(fps), preferred: Float(fps))
    waveform.add(animation, forKey: "pulse")
    refill = Task { [weak self] in
      try await Task.sleep(for: .milliseconds(1500))
      self?.schedule()
    }
  }
}
