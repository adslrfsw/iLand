import AVFAudio
import Foundation

// Opt in only. A silent mixer exercises actual Core Audio notifications
// without changing the system volume or controlling a media player.
@main @MainActor struct AudioCheck {
  static func main() throws {
    let engine = AVAudioEngine()
    engine.mainMixerNode.outputVolume = 0
    engine.prepare()
    defer { engine.stop() }
    let track = try JSONDecoder().decode(Track.self, from: Data(
      "{\"playing\":true,\"processIdentifier\":\(getpid())}".utf8))
    let session = Playback(directory: .temporaryDirectory)
    defer { session.stop() }
    var changes = [Bool]()
    var reads = 0
    session.changed = { changes.append($0?.isPlaying == true) }
    session.receive(track)
    session.receive(nil, output: { pid in
      reads += 1
      return Playback.outputState(pid)
    })
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.05))
    let silent = reads
    try engine.start()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    engine.stop()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    print("silent reads", silent, "states", changes)
    guard changes == [true, false, true, false], silent < 3 else { exit(1) }
  }
}
