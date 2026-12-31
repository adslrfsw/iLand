import CoreAudio
import Foundation

func decode(_ json: String) throws -> Track {
  try JSONDecoder().decode(Track.self, from: Data(json.utf8))
}
let active = try decode(
  """
  {"title":"Demo","playing":true,"playbackRate":1.5,"elapsedTimeMicros":3000000,
   "timestampEpochMicros":10000000,"durationMicros":20000000,
   "supportedCommands":[{"id":1,"enabled":true},{"id":4,"enabled":false},{"id":5,"enabled":true}]}
  """)
precondition(active.elapsed(at: Date(timeIntervalSince1970: 12)) == 6)
precondition(active.elapsed(at: Date(timeIntervalSince1970: 60)) == 20)
precondition(active.command(2) == 1 && active.command(4) == nil && active.command(5) == 5)

let paused = try decode(
  """
  {"title":"Demo","playing":true,"playbackRate":0,"elapsedTimeMicros":2000000,
   "timestampEpochMicros":10000000,"durationMicros":20000000,"supportedCommands":[{"id":0}]}
  """)
precondition(!paused.isPlaying && paused.command(2) == 0)
precondition(paused.elapsed(at: Date(timeIntervalSince1970: 22)) == 2)
let live = try decode(#"{"title":"Live","playing":true,"supportedCommands":[{"id":2}]}"#)
precondition(live.duration == 0 && live.isPlaying && live.command(2) == 2)
print("PASS: playback progress, pause, stream and command availability")

let clip = try decode(
  #"{"bundleIdentifier":"com.bytedance.douyin.desktop","title":"A","playing":true,"durationMicros":500000000}"#)
let nextClip = try decode(
  #"{"parentApplicationBundleIdentifier":"com.bytedance.douyin.desktop","title":"B","playing":true}"#)
let loading = try decode(#"{"bundleIdentifier":"com.bytedance.douyin.desktop.helper","playing":true}"#)
let renderer = try decode(
  #"{"bundleIdentifier":"com.bytedance.douyin.desktop.helper.Renderer","title":"A","playing":true}"#)
let song = try decode(#"{"bundleIdentifier":"com.apple.Music","title":"抖音","playing":true,"durationMicros":8000000}"#)
precondition([clip, nextClip, loading, renderer].allSatisfy {
  $0.shortVideoBundleIdentifier == "com.bytedance.douyin.desktop"
})
precondition(!song.isShortVideoSource && !active.isShortVideoSource)
precondition(nextClip.isNewClip(after: clip) && !renderer.isNewClip(after: clip))
precondition(!loading.isNewClip(after: clip) && !clip.isNewClip(after: loading) && !clip.isNewClip(after: song))
print("PASS: Douyin app and helpers, title updates and source-based classification")

let lrc = Lyrics("[offset:+100]\n[00:01.25][00:04.00]A\n[00:02.50]B\n[00:03.00]\n[bad]ignored")
precondition(lrc.line(at: 0, advance: 0) == nil)
precondition(lrc.line(at: 1.2, advance: 0) == "A")
precondition(lrc.line(at: 2, advance: 0.5) == "B")
precondition(lrc.line(at: 3.4, advance: -0.8) == "B")
precondition(lrc.line(at: 3.2, advance: 0) == "")
precondition(lrc.line(at: 4, advance: 0) == "A")
print("PASS: LRC timestamps, repeats, clearing and offset")

var gesture = PlayerGesture()
precondition(gesture.update(x: -25, y: 2, precise: true, began: true) == nil)
precondition(gesture.update(x: -23, y: 35, precise: true, began: false) == .command(4))
precondition(gesture.update(x: -80, y: 0, precise: true, began: false) == nil)
precondition(gesture.update(x: 48, y: 0, precise: true, began: true) == .command(5))
precondition(gesture.update(x: 0, y: 80, precise: true, began: true) == .volume(0.03))
precondition(gesture.update(x: 80, y: -6, precise: true, began: false) == .volume(-0.01))
precondition(gesture.update(x: 0, y: -1, precise: false, began: true) == .volume(-0.025))
print("PASS: gesture axis lock, one command per swipe and volume limits")

let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: folder) }
try "[00:00]A".write(to: folder.appending(path: "test.lrc"), atomically: true, encoding: .utf8)
try "[00:00]B".write(to: folder.appending(path: "artist - test.lrc"), atomically: true, encoding: .utf8)
precondition(Lyrics.load(folder: folder, title: "test", artist: "artist").line(at: 0, advance: 0) == "B")
precondition(Lyrics.load(folder: folder, title: "test", artist: "other").line(at: 0, advance: 0) == "A")
print("PASS: artist-specific lyrics and title fallback")

// Audio polling is asynchronous and a VM can miss a fixed wake-up time.
@MainActor func waitForPlayback(_ reached: @autoclosure () -> Bool, _ message: String = "Playback timed out",
                                file: StaticString = #file, line: UInt = #line) {
  let deadline = ContinuousClock.now + .seconds(2)
  while !reached() && ContinuousClock.now < deadline {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
  }
  precondition(reached(), message, file: file, line: line)
}

let early = try decode(#"{"processIdentifier":42,"playing":true}"#)
let session = Playback(directory: folder)
var updates = [Bool]()
session.changed = { updates.append($0?.isPlaying == true) }
session.receive(early)
session.receive(nil, output: { (nil, $0 == 42) })
session.receive(nil, output: { (nil, $0 == 42) })
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
precondition(updates == [true])
session.receive(paused)
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.22))
precondition(updates == [true, false])
session.receive(early)
var activity: Bool? = false
session.receive(nil, output: { _ in (nil, activity) })
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
precondition(updates == [true, false, true, false])
activity = true
waitForPlayback(updates == [true, false, true, false, true])
activity = nil
waitForPlayback(updates == [true, false, true, false, true, false])
print("PASS: playback before title, metadata gaps, pause, output recovery and process exit")

precondition(Playback.outputState(status: noErr, running: 1) == true)
precondition(Playback.outputState(status: noErr, running: 0) == false)
precondition(Playback.outputState(status: kAudioHardwareBadObjectError) == false)
precondition(Playback.outputState(status: kAudioHardwareUnsupportedOperationError) == nil)
var polls = 0
session.receive(early)
session.receive(nil, output: { _ in
  polls += 1
  return (nil, Playback.outputState(status: kAudioHardwareUnknownPropertyError))
})
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
precondition(polls == 1 && updates.suffix(2) == [true, false])
print("PASS: unsupported output properties end polling, temporary object loss permits recovery")

// NetEase can publish only the player identity and commands after changing
// playback order. This may also be the first event after launching iLand.
let noInfo = try decode(
  #"{"bundleIdentifier":"com.netease.163music","processIdentifier":42,"playing":false,"supportedCommands":[{"id":1}]}"#)
let netPaused = try decode(
  """
  {"bundleIdentifier":"com.netease.163music","processIdentifier":42,"playing":false,"playbackRate":0,
   "title":"Sample","elapsedTimeMicros":9000000,"timestampEpochMicros":10,"supportedCommands":[{"id":0}]}
  """)
let resumed = Playback(directory: folder)
var current: Track?
resumed.changed = { current = $0 }
resumed.receive(noInfo, output: { (nil, $0 == 42) })
precondition(current?.isPlaying == true && current?.processIdentifier == 42 && current?.command(2) == 1,
             "NetEase output with no initial metadata must keep playback available")
resumed.receive(nil)
precondition(current?.isPlaying == true)
resumed.receive(netPaused)
precondition(current?.isPlaying == false && current?.command(2) == 0)
resumed.receive(noInfo, output: { (nil, $0 == 42) })
precondition(current?.isPlaying == true && current?.title == "Sample" && current?.command(2) == 1)
precondition((9..<10).contains(current!.elapsed(at: Date())))
resumed.receive(try decode(#"{"processIdentifier":42,"playing":true}"#))
precondition(current?.bundleIdentifier == "com.netease.163music")
resumed.receive(try decode(#"{"processIdentifier":75,"bundleIdentifier":"test.other","playing":false}"#),
                output: { _ in (nil, true) })
precondition(current == nil)
let idle = try decode(
  #"{"bundleIdentifier":"com.netease.163music","processIdentifier":42,"playing":false,"supportedCommands":[{"id":0},{"id":1}]}"#)
let opening = try decode(
  #"{"bundleIdentifier":"com.netease.163music","processIdentifier":42,"playing":true,"supportedCommands":[{"id":0},{"id":1}]}"#)
var outputRunning: Bool? = false
resumed.receive(opening, output: { _ in (nil, outputRunning) })
precondition(current?.isPlaying == false && current?.command(2) == 0,
             "NetEase launch without a rate or output must stay idle")
resumed.receive(netPaused)
precondition(current?.isPlaying == false)
let startingSong = try decode(
  #"{"bundleIdentifier":"com.netease.163music","processIdentifier":42,"title":"Sample","playing":true}"#)
resumed.receive(startingSong, output: { _ in (nil, outputRunning) })
precondition(current?.title == "Sample" && current?.isPlaying == false)
outputRunning = true
waitForPlayback(current?.title == "Sample" && current?.isPlaying == true)
resumed.receive(netPaused)
outputRunning = false
resumed.receive(try decode(
  #"{"bundleIdentifier":"com.netease.163music","processIdentifier":42,"playing":true,"playbackRate":1}"#),
  output: { _ in preconditionFailure("An explicit playback rate needs no output check") })
precondition(current?.isPlaying == true)
resumed.receive(netPaused)
print("PASS: NetEase startup waits for a rate or audio output, including delayed autoplay")
resumed.receive(idle, output: { _ in (nil, outputRunning) })
precondition(current?.netEasePID == 42 && current?.isPlaying == false && current?.command(2) == 0,
             "NetEase is available before the first song")
resumed.receive(noInfo)
precondition(current?.netEasePID == 42 && current?.command(2) == nil)
resumed.receive(nil)
precondition(current == nil, "An idle player must release withdrawn controls")
resumed.receive(try decode(#"{"bundleIdentifier":"com.netease.163music","processIdentifier":42,"playing":false}"#))
precondition(current == nil, "An app identity alone cannot receive playback commands")
resumed.receive(idle)
precondition(current?.command(2) == 0)
outputRunning = true
waitForPlayback(current?.isPlaying == true && current?.command(2) == 1)
outputRunning = false
waitForPlayback(current?.netEasePID == 42 && current?.isPlaying == false)
outputRunning = nil
waitForPlayback(current == nil, "An exited player must release its controls")
resumed.stop()
print("PASS: NetEase is ready before the first song, follows output and clears on exit")
print("PASS: NetEase missing metadata at launch, resumed audio, explicit pause and source replacement")

var budget = Playback.RetryBudget()
for _ in 0..<3 { precondition(budget.allowRetry(after: .seconds(1))) }
precondition(!budget.allowRetry(after: .seconds(1)))
precondition(budget.allowRetry(after: .seconds(60)))
let missing = Playback(directory: .temporaryDirectory.appending(path: UUID().uuidString))
precondition(!missing.componentsAvailable)
print("PASS: media adapter dependency check and bounded retries")
