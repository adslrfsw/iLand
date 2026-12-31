import AppKit

@MainActor func checkVideoTime() async throws {
  let reading = DouyinClock.Reading(current: "32:20", total: "43:04", duration: 2583.567)!
  let later = reading.sampledAt.addingTimeInterval(5)
  precondition(reading.position(at: later, rate: 1) == 1945)
  precondition(reading.position(at: later, rate: 2) == 1950)
  precondition(reading.position(at: later, rate: 0) == 1940)
  precondition(reading.position(at: later.addingTimeInterval(700), rate: 1) == reading.duration)
  let long = DouyinClock.Reading(current: "1:02:03", total: "1:03:00", duration: 3780)
  precondition(long?.elapsed == 3723)
  precondition(DouyinClock.Reading(current: "00:60", total: "43:04", duration: 2583.567) == nil)
  precondition(DouyinClock.Reading(current: "32:20", total: "43:04", duration: 40) == nil)
  precondition(DouyinClock.Reading(current: "00:25", total: "00:24", duration: 24) == nil)

  let host = NSView()
  let panel = NSPanel()
  panel.contentView = host
  host.isHidden = true
  let player = PlayerView()
  host.addSubview(player)
  let video = try JSONDecoder().decode(Track.self, from: Data("""
    {"bundleIdentifier":"com.bytedance.douyin.desktop","title":"A","playing":true,
     "elapsedTimeMicros":1937000000,"durationMicros":2583567000}
    """.utf8))
  var starts = 0
  player.videoSource = { bundle, duration in
    precondition(bundle == video.shortVideoBundleIdentifier && duration == video.duration)
    starts += 1
    return { DouyinClock.Reading(current: "32:20", total: "43:04", duration: duration) }
  }
  func hasTime(_ text: String) -> Bool {
    player.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == text }
  }
  player.display(video)
  player.isHidden = false
  precondition(starts == 0)
  host.isHidden = false
  await wait("video time replaces the lagging system position") { hasTime("32:20 / 43:04") }
  player.display(video)
  precondition(starts == 1 && hasTime("32:20 / 43:04"))
  let bar = player.layer!.sublayers!.first { $0.frame.width == 214 }!
  let progress = bar.sublayers!.first!.frame.width / bar.frame.width
  precondition(Int(progress * 2584.0) == 1940)
  var seeks = [Double]()
  player.seek = { seeks.append($0) }
  func scrub(_ type: NSEvent.EventType) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: player.convert(CGPoint(x: bar.frame.midX, y: 41), to: nil),
      modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
  }
  player.mouseDown(with: scrub(.leftMouseDown))
  player.tick()
  precondition(hasTime("21:32 / 43:04") && seeks.isEmpty)
  player.mouseUp(with: scrub(.leftMouseUp))
  precondition(seeks == [video.duration / 2])
  host.isHidden = true
  player.videoSource = { _, _ in
    { try? await Task.sleep(for: .milliseconds(80)); return reading }
  }
  host.isHidden = false
  precondition(hasTime("32:17 / 43:03"))
  try await Task.sleep(for: .milliseconds(15))
  let song = try JSONDecoder().decode(Track.self, from: Data("""
    {"bundleIdentifier":"com.apple.Music","title":"B","playing":true,
     "elapsedTimeMicros":7000000,"durationMicros":60000000}
    """.utf8))
  player.display(song)
  try await Task.sleep(for: .milliseconds(125))
  precondition(hasTime("0:07 / 1:00"))
  print("PASS: visible Douyin progress, validated duration, system fallback and source change")
}
