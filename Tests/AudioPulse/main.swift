import Foundation

func peak(_ strength: Double, fps: Int, style: PulseStyle) -> Double {
  var bars = PulseBars(varies: false)
  var heights = [Double]()
  for i in 0..<(2 * fps) {
    bars.display(.init(id: 0, age: Double(i) / Double(fps), strength: strength))
    let samples = bars.heights(style: style, count: 23)
    precondition(samples.first == 0 && samples.last == 0)
    let height = samples.max()!
    precondition(height <= 1 && samples.allSatisfy { $0 >= 0 })
    if i == fps / 10 {
      precondition(samples[11] == height)
      precondition(samples[11] > 3 * samples[2])
      precondition(zip(samples, samples.dropFirst()).allSatisfy { abs($0 - $1) < 0.4 * height })
      if style == .centered {
        precondition(zip(samples, samples.reversed()).allSatisfy { abs($0 - $1) < 1e-9 })
      } else {
        let peaks = (1..<22).filter {
          samples[$0] > samples[$0 - 1] && samples[$0] > samples[$0 + 1]
        }
        precondition(peaks.count == 3)
      }
    }
    heights.append(height)
  }
  let apex = heights.indices.max { heights[$0] < heights[$1] }!
  precondition(Double(apex) / Double(fps) <= 0.06)
  let fall = heights[apex...]
  precondition(zip(fall, fall.dropFirst()).allSatisfy { $0 >= $1 })
  precondition(heights[fps / 4] > 0 && heights[fps] == 0 && heights.last == 0)
  return heights[apex]
}
for fps in [30, 60, 120] {
  for style in PulseStyle.allCases {
    precondition(peak(0.30, fps: fps, style: style) > peak(0.16, fps: fps, style: style))
    precondition(peak(0.16, fps: fps, style: style) > 3 * peak(0.012, fps: fps, style: style))
  }
}
print(
  "PASS: crest contrast, decay at 30/60/120 fps"
)

// Across many beats the offsets should be approximately standard normal,
// with adjacent bars more alike than independent bars.
var sum = 0.0
var variance = 0.0
var adjacent = 0.0
var withinOne = 0
let trials = 2000
for seed in 0..<trials {
  let offsets = PulseBars.variations(seed: UInt64(seed))
  precondition(offsets.count == 23)
  for i in 0..<22 {
    let z = offsets[i]
    sum += z
    variance += z * z
    adjacent += z * offsets[i + 1]
    if abs(z) < 1 { withinOne += 1 }
  }
}
let n = Double(trials * 22)
precondition(abs(sum / n) < 0.05 && abs(variance / n - 1) < 0.07)
precondition((0.60...0.73).contains(adjacent / n))
precondition((0.65...0.72).contains(Double(withinOne) / n))
print("mean", sum / n, "variance", variance / n, "within 1 sigma", Double(withinOne) / n)
for style in PulseStyle.allCases {
  var bars = PulseBars()
  var previous = [Double]()
  for id in UInt64(0)..<100 {
    bars.display(.init(id: id, age: 0.06, strength: 0.8))
    let row = bars.heights(style: style, count: 23)
    precondition(row != previous && row == bars.heights(style: style, count: 23))
    precondition(row.allSatisfy { (0...1).contains($0) })
    bars.display(.init(id: id, age: 0.18, strength: 0.8))
    let decay = bars.heights(style: style, count: 23)
    precondition(zip(row, decay).allSatisfy { $0 >= $1 })
    previous = row
  }
}

func checkNaturalPulse() throws {
  func track(_ name: String, seconds: Int, speed: Double = 1) throws -> Track {
    let json = """
      {"title":"\(name)","playing":true,"playbackRate":\(speed),
       "elapsedTimeMicros":\(seconds * 1000000)}
      """
    return try JSONDecoder().decode(Track.self, from: Data(json.utf8))
  }
  let playing = try track("Sample", seconds: 0, speed: 1.5)
  let date = Date()
  let initial = NaturalPulse(playing, now: 10, date: date)
  let seek = NaturalPulse(try track("Sample", seconds: 6), now: 25, date: date)
  let changed = NaturalPulse(try track("Other", seconds: 6), now: 25, date: date)
  func heights(_ pulse: NaturalPulse, _ time: Double) -> [Double] {
    var bars = PulseBars()
    bars.display(pulse.crest(at: time))
    return bars.heights(style: .balanced, count: 23)
  }
  precondition(heights(initial, 14) == heights(seek, 25))
  precondition(heights(initial, 14) != heights(changed, 25))
  let peaks = (0..<600).map { heights(initial, 10 + Double($0) / 60).max()! }
  precondition(peaks.max()! > 0.7 && peaks.min()! < 0.12)
  print("PASS: natural pulse, seek, speed and track change")
}
try checkNaturalPulse()

import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let pulseView = AudioPulse(frame: CGRect(x: 0, y: 0, width: 37, height: 22))
let sampleTrack = try JSONDecoder().decode(Track.self, from: Data(#"{"playing":true,"title":"A"}"#.utf8))
pulseView.follow(sampleTrack)
let waveform = pulseView.layer!.sublayers!.first as! CAShapeLayer
let animation = waveform.animation(forKey: "pulse") as! CAKeyframeAnimation
let paths = animation.values as! [CGPath]
precondition(paths.count == 120 && animation.duration == 2 && animation.calculationMode == .discrete)
precondition(Set(paths.map { $0.boundingBox.height }).count > 30)
precondition(waveform.lineWidth == 1 && waveform.lineCap == .round)
pulseView.obscured = true
precondition(waveform.animation(forKey: "pulse") == nil)
pulseView.obscured = false
precondition(waveform.animation(forKey: "pulse") != nil)
let pausedTrack = try JSONDecoder().decode(Track.self, from: Data(#"{"playing":false,"title":"A"}"#.utf8))
pulseView.follow(pausedTrack)
let line = waveform.path!.boundingBoxOfPath
precondition(line.width > 0 && line.height == 0 && line.midY == pulseView.bounds.midY)
precondition(waveform.animation(forKey: "pulse") == nil)
pulseView.follow(sampleTrack)
precondition(waveform.animation(forKey: "pulse") != nil)
pulseView.follow(nil)
precondition(waveform.animation(forKey: "pulse") == nil)
print("PASS: waveform keyframes, obscuring, flat paused line and resume")
