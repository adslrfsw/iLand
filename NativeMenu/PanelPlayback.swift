import AppKit

extension Launcher {
  var player: PlayerView { media.player }
  var playback: Playback { media.playback }
}

// Playback can briefly lose the track between songs. The player and the compact
// wings have separate grace periods, both cancelled when playback resumes.
@MainActor final class PanelPlayback {
  private unowned let owner: Launcher
  let player = PlayerView()
  let playback: Playback

  private(set) var showsCompactPlayer = false
  private var netEasePID: pid_t?
  private var missingTrack: Task<Void, Error>?
  private var fadeTask: Task<Void, Error>?

  init(_ owner: Launcher, defaults: UserDefaults) {
    self.owner = owner
    playback = Playback(
      directory: AppSetup.isPackaged
        ? Bundle.main.resourceURL!
        : URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".build/unavailable"),
      frameworks: AppSetup.isPackaged ? Bundle.main.privateFrameworksURL : nil,
      defaults: defaults
    )
  }

  func start() {
    owner.content.addSubview(player)
    owner.indicators.addSubview(player.compact)
    player.seek = { [weak playback] in playback?.seek(to: $0) }
    player.send = { [weak playback] in playback?.send($0) }
    player.menuTracking = { [weak owner] tracking in
      if tracking { owner?.beginInteraction(.player) }
      else { owner?.endInteraction(.player) }
    }
    playback.changed = { [weak self] in self?.update($0) }
    playback.availabilityChanged = { [weak owner] in owner?.settings.refresh() }
    playback.start()
  }

  func stop() {
    missingTrack?.cancel()
    fadeTask?.cancel()
    player.pulse.follow(nil)
    playback.stop()
  }

  // A launch can precede the first media event. Show only the compact preview
  // until the system identifies a player that can receive commands.
  func applicationsChanged(_ processes: [String: Set<pid_t>]) {
    let pids = processes[Track.netEaseBundleID]
    let next = pids?.onlyElement
    guard next != netEasePID else { return }
    netEasePID = next
    if let track = player.track, missingTrack == nil {
      guard let pid = track.netEasePID, pids?.contains(pid) != true else { return }
    }
    update(nil)
  }

  func update(_ track: Track?) {
    let previous = player.track
    let wasCompact = showsCompactPlayer
    let idleApp = track == nil && netEasePID != nil && playback.enabled ? Track.netEaseBundleID : nil
    missingTrack?.cancel()
    missingTrack = nil
    if track == nil, owner.expanded, owner.showsPlayer, playback.enabled {
      // The grace period preserves the artwork, not the old command target.
      player.updateOrderSource(nil)
      missingTrack = Task { [weak self] in
        try await Task.sleep(for: .milliseconds(500))
        guard let self else { return }
        missingTrack = nil
        owner.displayTrack(nil, idleApp: idleApp)
        owner.requestPlaybackLayout()
      }
    } else {
      owner.displayTrack(track, idleApp: idleApp)
    }
    let playing = track?.isPlaying == true
    if let track, playing, track.isShortVideoSource {
      owner.pet.setActivity(.shortVideo, newClip: track.isNewClip(after: previous))
    } else {
      owner.pet.setActivity(playing ? .music : .idle)
    }
    if track != nil || idleApp != nil {
      fadeTask?.cancel()
      fadeTask = nil
      showsCompactPlayer = true
    } else if showsCompactPlayer && fadeTask == nil {
      fadeTask = Task { [weak self] in
        try await Task.sleep(for: .milliseconds(500))
        guard let self else { return }
        showsCompactPlayer = false
        fadeTask = nil
        owner.requestPlaybackLayout()
      }
    }
    if wasCompact != showsCompactPlayer || (previous == nil) != (track == nil) {
      owner.requestPlaybackLayout()
    }
  }
}
