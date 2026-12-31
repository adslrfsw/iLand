import AppKit
import CoreAudio

struct Track: Decodable, Sendable {
  struct Command: Decodable, Equatable, Sendable {
    let id: Int
    let enabled: Bool?
  }
  let processIdentifier: pid_t?
  fileprivate(set) var bundleIdentifier: String?
  let parentApplicationBundleIdentifier: String?
  let title: String?
  let artist: String?
  let album: String?
  private(set) var playing: Bool
  var isPlaying: Bool { playing && playbackRate != 0 && !needsOutputConfirmation }
  let artworkData: Data?
  let durationMicros: Double?
  let elapsedTimeMicros: Double?
  private(set) var timestampEpochMicros: Double?
  private(set) var playbackRate: Double?
  private(set) var supportedCommands: [Command]?

  static let netEaseBundleID = "com.netease.163music"
  var netEasePID: pid_t? {
    guard bundleIdentifier == Self.netEaseBundleID, let processIdentifier, processIdentifier > 0 else { return nil }
    return processIdentifier
  }

  // NetEase briefly reports playing=true on a silent launch. With no rate,
  // wait for its own audio output, even if it already supplied a title.
  fileprivate var needsOutputConfirmation: Bool {
    playing && playbackRate == nil && netEasePID != nil
  }

  fileprivate func matchesSource(of previous: Track) -> Bool {
    if let processIdentifier, processIdentifier != previous.processIdentifier { return false }
    guard let source = bundleIdentifier ?? parentApplicationBundleIdentifier else { return true }
    return source == (previous.bundleIdentifier ?? previous.parentApplicationBundleIdentifier)
  }

  fileprivate func resumingOnOutput(commands: [Command]?) -> Track {
    guard !isPlaying else { return self }
    var track = self
    track.playing = true
    track.playbackRate = 1
    // Resume from the last known position without counting time spent paused.
    if elapsedTimeMicros != nil { track.timestampEpochMicros = Date().timeIntervalSince1970 * 1e6 }
    track.supportedCommands = commands ?? supportedCommands
    return track
  }

  // A helper can publish playback. Resolve it to the app that owns the icon.
  var shortVideoBundleIdentifier: String? {
    let douyin = "com.bytedance.douyin.desktop"
    if bundleIdentifier == douyin || parentApplicationBundleIdentifier == douyin
      || bundleIdentifier == douyin + ".helper" || bundleIdentifier == douyin + ".helper.Renderer" {
      return douyin
    }
    return nil
  }

  var isShortVideoSource: Bool { shortVideoBundleIdentifier != nil }

  // Titles and artwork can arrive separately for a single clip.
  func isNewClip(after previous: Track?) -> Bool {
    guard isShortVideoSource, let previous, previous.isShortVideoSource,
          let title, !title.isEmpty, let oldTitle = previous.title, !oldTitle.isEmpty else { return false }
    return title != oldTitle
  }

  var duration: Double { max(0, (durationMicros ?? 0) / 1e6) }
  func elapsed(at date: Date) -> Double {
    let time = (elapsedTimeMicros ?? 0) / 1e6
    let delta = timestampEpochMicros.map { max(0, date.timeIntervalSince1970 - $0 / 1e6) } ?? 0
    let position = max(0, time + (isPlaying ? delta * (playbackRate ?? 1) : 0))
    return duration > 0 ? min(duration, position) : position
  }

  func command(_ id: Int) -> Int? {
    let preferred = id == 2 ? (isPlaying ? 1 : 0) : id
    guard let supportedCommands, !supportedCommands.isEmpty else { return id }
    return [preferred, id].first { code in
      supportedCommands.contains { $0.id == code && $0.enabled != false }
    }
  }
}

@MainActor final class Playback {
  private let directory: URL
  private var stream: Process?
  private var gap: OutputActivity?
  private var lastTrack: Track?
  private var idleSource: Track?
  private var retry: Task<Void, Error>?
  var changed: ((Track?) -> Void)?
  var availabilityChanged: (() -> Void)?
  private(set) var unavailable = false {
    didSet { if oldValue != unavailable { availabilityChanged?() } }
  }
  struct RetryBudget {
    private var failures = 0

    mutating func allowRetry(after uptime: Duration) -> Bool {
      failures = uptime >= .seconds(60) ? 1 : failures + 1
      return failures <= 3
    }
  }
  private var budget = RetryBudget()
  private let defaults: UserDefaults
  var enabled: Bool {
    get { !defaults.bool(forKey: "hidePlayback") }
    set {
      guard newValue != enabled else { return }
      defaults.set(!newValue, forKey: "hidePlayback")
      if newValue {
        start()
      } else {
        stop()
      }
      changed?(nil)
    }
  }

  private let framework: URL

  init(directory: URL, frameworks: URL? = nil, defaults: UserDefaults = .iLand) {
    self.directory = directory
    self.defaults = defaults
    framework = (frameworks ?? directory).appending(path: "MediaRemoteAdapter.framework")
  }

  private func process(_ arguments: [String]) -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    p.arguments = [directory.appending(path: "mediaremote-adapter.pl").path, framework.path] + arguments
    p.standardInput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    return p
  }

  func send(_ command: Int) {
    guard enabled, stream?.isRunning == true else { return }
    try? process(["send", String(command)]).run()
  }

  func seek(to seconds: Double) {
    guard enabled, stream?.isRunning == true, (0...3_599_999).contains(seconds) else { return }
    try? process(["seek", String(Int64((seconds * 1e6).rounded()))]).run()
  }

  func stop() {
    resetGap(to: nil)
    retry?.cancel()
    if let stream, stream.isRunning { stream.terminate() }
    stream = nil
  }

  var componentsAvailable: Bool {
    let files = FileManager.default
    return files.isExecutableFile(atPath: "/usr/bin/perl")
      && files.isReadableFile(atPath: directory.appending(path: "mediaremote-adapter.pl").path)
      && files.isReadableFile(atPath: framework.appending(path: "MediaRemoteAdapter").path)
  }

  func start() {
    retry?.cancel()
    budget = RetryBudget()
    connect()
  }

  private func connect() {
    guard enabled, stream == nil else { return }
    guard componentsAvailable else { unavailable = true; return }
    let p = process(["stream", "--no-diff", "--micros", "--allow-missing-title", "--debounce=30"])
    let pipe = Pipe()
    p.standardOutput = pipe
    do { try p.run() }
    catch { unavailable = true; return }
    let started = ContinuousClock.now
    stream = p
    unavailable = false
    let handle = pipe.fileHandleForReading
    // The stream is newline-delimited JSON. Keep artwork decoding off the UI thread.
    DispatchQueue.global(qos: .utility).async { [weak self] in
      var buffer = Data()
      while true {
        let chunk = handle.availableData
        if chunk.isEmpty { break }
        buffer.append(chunk)
        while let end = buffer.firstIndex(of: 10) {
          let track = try? JSONDecoder().decode(Event.self, from: buffer[..<end]).payload
          buffer.removeSubrange(...end)
          DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === p else { return }
            self.receive(track)
          }
        }
        if buffer.count > 32 * 1024 * 1024 { break }
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.stream === p else { return }
        self.stop()
        self.unavailable = true
        self.changed?(nil)
        // A broken adapter may exit immediately after every launch.
        guard self.budget.allowRetry(after: started.duration(to: .now)) else { return }
        self.retry = Task { [weak self] in
          try await Task.sleep(for: .seconds(10))
          self?.connect()
        }
      }
    }
  }

  private func resetGap(to track: Track?) {
    gap = nil
    idleSource = nil
    lastTrack = track
  }

  typealias OutputSample = (object: AudioObjectID?, running: Bool?)

  // A player can clear its queue before publishing the next title. Only bridge
  // that gap for the same process, and let the next complete event win immediately.
  func receive(_ event: Track?, output: @escaping (pid_t) -> OutputSample = Playback.outputState) {
    var track = event
    if let pid = lastTrack?.netEasePID, track?.processIdentifier == pid,
       track?.bundleIdentifier == nil, track?.parentApplicationBundleIdentifier == nil {
      track?.bundleIdentifier = Track.netEaseBundleID
    }
    let hasTitle = track?.title?.isEmpty == false
    if let track, track.isPlaying || hasTitle
        || (track.netEasePID != nil && track.playbackRate == 0) {
      resetGap(to: track)
      if !track.needsOutputConfirmation {
        changed?(track)
        return
      }
    }
    if let track, let lastTrack, !track.matchesSource(of: lastTrack) {
      resetGap(to: nil)
    }
    // NetEase can report playing=false with just its identity and commands,
    // even before its first song. Only use controls from the current session.
    let netEase = track?.netEasePID != nil
    let idle = netEase && (hasTitle || track?.supportedCommands?.isEmpty == false) ? track : nil
    if let gap {
      let controlsChanged = idleSource?.supportedCommands != idle?.supportedCommands
      idleSource = idle
      if controlsChanged && gap.running == false { changed?(idle) }
      return
    }
    let wasPlaying = lastTrack?.isPlaying == true
    guard wasPlaying || netEase,
          let previous = lastTrack ?? track, let pid = previous.processIdentifier else {
      resetGap(to: nil)
      changed?(nil)
      return
    }
    lastTrack = previous
    idleSource = idle
    var playing: Bool? = wasPlaying ? true : nil
    gap = OutputActivity(pid: pid, output: output) { [weak self] running in
      guard let self else { return }
      guard let running else {
        resetGap(to: nil)
        changed?(nil)
        return
      }
      guard playing != running else { return }
      playing = running
      changed?(running ? previous.resumingOnOutput(commands: idleSource?.supportedCommands) : idleSource)
    }
    gap?.check()
  }

  // A missing process object can be temporary. An unsupported selector ends polling.
  nonisolated static func outputState(status: OSStatus, running: UInt32 = 0) -> Bool? {
    switch status {
    case kAudioHardwareUnknownPropertyError, kAudioHardwareUnsupportedOperationError: nil
    default: status == noErr && running != 0
    }
  }

  // Read a process activity flag only. No tap, audio buffers or recording.
  nonisolated static func outputState(_ pid: pid_t) -> OutputSample {
    guard pid > 0, kill(pid, 0) == 0 else { return (nil, nil) }
    var pid = pid, object: AudioObjectID = 0
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    var key = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    let lookup = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &key,
      UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
    guard lookup == noErr else { return (nil, outputState(status: lookup)) }
    guard object != kAudioObjectUnknown else { return (object, false) }
    var running: UInt32 = 0
    key.mSelector = kAudioProcessPropertyIsRunningOutput
    let status = AudioObjectGetPropertyData(object, &key, 0, nil, &size, &running)
    return (object, outputState(status: status, running: running))
  }

  // IsRunningOutput can change without a notification. Use process and
  // device changes as hints, and decide playback from the output flag.
  @MainActor private final class OutputActivity {
    private(set) var running: Bool?
    private let pid: pid_t
    private let output: (pid_t) -> OutputSample
    private let changed: (Bool?) -> Void
    private var processes: AudioObservation?
    private var activity: AudioObservation?
    private var devices: AudioObservation?
    private var fallback: Task<Void, Error>?

    init(pid: pid_t, output: @escaping (pid_t) -> OutputSample, changed: @escaping (Bool?) -> Void) {
      self.pid = pid
      self.output = output
      self.changed = changed
    }

    deinit { fallback?.cancel() }

    func check() {
      fallback?.cancel()
      let (object, running) = output(pid)
      self.running = running
      changed(running)
      guard let running else { return }
      if object != nil && processes == nil {
        processes = AudioObservation(AudioObjectID(kAudioObjectSystemObject),
          kAudioHardwarePropertyProcessObjectList) { [weak self] in self?.check() }
      }
      let target = object == kAudioObjectUnknown ? nil : object
      if activity?.object != target || devices?.object != target {
        activity = target.flatMap { id in
          AudioObservation(id, kAudioProcessPropertyIsRunning) { [weak self] in self?.check() }
        }
        devices = target.flatMap { id in
          AudioObservation(id, kAudioProcessPropertyDevices) { [weak self] in self?.check() }
        }
      }
      // A player without an audio object will reappear in ProcessObjectList.
      // If a listener failed, keep the fast polling path until it recovers.
      let observed = processes != nil && (object == kAudioObjectUnknown || (activity != nil && devices != nil))
      let delay: Duration = observed ? .seconds(2) : .milliseconds(running ? 200 : 400)
      fallback = Task { [weak self] in
        try await Task.sleep(for: delay)
        self?.check()
      }
    }
  }

  private struct Event: Decodable { let payload: Track }
}
