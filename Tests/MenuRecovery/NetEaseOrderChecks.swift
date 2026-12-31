import AppKit

@MainActor func checkNetEaseLaunch(_ prefs: UserDefaults) async throws {
  let owner = Launcher(defaults: prefs, hiding: .system(RecordingPolicy()))
  let media = owner.media
  let player = owner.player
  owner.panel.contentView = owner.root
  owner.root.addSubview(owner.content)
  owner.root.addSubview(owner.indicators)
  owner.content.addSubview(player)
  owner.indicators.addSubview(player.compact)
  owner.expanded = true
  owner.status.isHidden = true
  owner.attach(to: NSScreen.main!)
  let idleWidth = owner.geometry.compact.width
  let process: [String: Set<pid_t>] = [Track.netEaseBundleID: [42]]
  let wave = player.pulse.layer!.sublayers!.first as! CAShapeLayer
  let thumbnail = player.compact.subviews.compactMap { $0 as? NSImageView }.first!
  player.readOrder = { _ in nil }
  owner.playback.changed = { [weak media] in media?.update($0) }
  defer { media.stop() }

  media.applicationsChanged(process)
  let musicWidth = owner.geometry.compact.width
  precondition(musicWidth > idleWidth && media.showsCompactPlayer && owner.pet.activity == .idle)
  precondition(player.track == nil && thumbnail.image != nil)
  let line = wave.path!.boundingBoxOfPath
  precondition(line.width > 0 && line.height == 0 && wave.animation(forKey: "pulse") == nil)
  owner.playback.enabled = false
  await wait("disable playback while waiting for NetEase") { !media.showsCompactPlayer }
  owner.playback.enabled = true
  precondition(media.showsCompactPlayer && owner.geometry.compact.width == musicWidth)

  let opening = try JSONDecoder().decode(Track.self, from: Data(
    #"{"bundleIdentifier":"com.netease.163music","processIdentifier":42,"playing":true,"supportedCommands":[{"id":0},{"id":1}]}"#.utf8))
  owner.playback.receive(opening, output: { _ in (nil, false) })
  precondition(player.track?.isPlaying == false && owner.pet.activity == .idle)
  precondition(wave.path?.boundingBoxOfPath == line && wave.animation(forKey: "pulse") == nil)
  let paused = try JSONDecoder().decode(Track.self, from: Data(
    #"{"bundleIdentifier":"com.netease.163music","processIdentifier":42,"playing":false,"playbackRate":0}"#.utf8))
  owner.playback.receive(paused)
  precondition(wave.path?.boundingBoxOfPath == line && owner.pet.activity == .idle)
  let idle = try JSONDecoder().decode(Track.self, from: Data(
    #"{"bundleIdentifier":"com.netease.163music","processIdentifier":42,"playing":false,"supportedCommands":[{"id":0}]}"#.utf8))
  owner.playback.receive(idle, output: { _ in (nil, false) })
  precondition(player.track?.command(2) == 0 && player.track?.isPlaying == false)
  precondition(owner.hoverSection(at: owner.geometry.anchor.x + musicWidth / 2 - 16) == .music)
  precondition(owner.geometry.compact.width == musicWidth && wave.path?.boundingBoxOfPath == line)
  let song = try JSONDecoder().decode(Track.self, from: Data(
    #"{"bundleIdentifier":"com.netease.163music","processIdentifier":42,"title":"Test","playing":true}"#.utf8))
  owner.playback.receive(song, output: { _ in (nil, true) })
  precondition(owner.pet.activity == .music && owner.geometry.compact.width == musicWidth)
  let other = try JSONDecoder().decode(Track.self, from: Data(
    #"{"bundleIdentifier":"test.other","processIdentifier":78,"title":"Other","playing":true}"#.utf8))
  owner.playback.receive(other)
  media.applicationsChanged([:])
  media.applicationsChanged(process)
  precondition(player.track?.processIdentifier == 78 && owner.pet.activity == .music)
  owner.playback.receive(idle, output: { _ in (nil, false) })
  media.applicationsChanged([:])
  await wait("NetEase exit releases the wings") { !media.showsCompactPlayer }
  precondition(owner.geometry.compact.width == idleWidth && player.track == nil)
  print("PASS: NetEase launch, silent controls, first song, competing player, disabled playback and exit")
}

@MainActor func checkNetEaseOrder(_ prefs: UserDefaults) async throws {
  let launch = Date(timeIntervalSince1970: 12345)
  let session = NetEaseOrder.Session(pid: 42, launch: launch)
  session.remember(.repeatAll, in: prefs)
  precondition(NetEaseOrder.Session(pid: 42, launch: launch).remembered(in: prefs) == .repeatAll)
  precondition(NetEaseOrder.Session(pid: 42, launch: launch.addingTimeInterval(1)).remembered(in: prefs) == nil)
  precondition(NetEaseOrder.Session(pid: 43, launch: launch).remembered(in: prefs) == nil)
  print("PASS: remembered order survives iLand restart only for the original player process")
  let owner = Launcher(defaults: prefs, hiding: .system(RecordingPolicy()))
  let player = owner.player
  owner.panel.contentView = owner.root
  owner.root.addSubview(owner.content)
  owner.content.addSubview(player)
  owner.status.isHidden = true
  owner.expanded = true
  owner.attach(to: NSScreen.main!)
  func track(_ id: String, _ pid: pid_t) throws -> Track {
    let json = #"{"title":"Sample","bundleIdentifier":"\#(id)","processIdentifier":\#(pid),"playing":true,"playbackRate":1}"#
    return try JSONDecoder().decode(Track.self, from: Data(json.utf8))
  }
  let other = try track("test.other", 41)
  let netEase = try track("com.netease.163music", 42)
  var requests = [NetEaseOrder]()
  var readings = [pid_t]()
  player.readOrder = { pid in
    readings.append(pid)
    return readings.count == 1 ? .shuffle : nil
  }
  player.sendOrder = { mode, pid in
    precondition(pid == 42)
    requests.append(mode)
    return true
  }
  owner.media.update(other)
  let button = player.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "播放顺序" }!
  let title = player.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "Sample" }!
  let originalWidth = title.frame.width
  precondition(button.isHidden)
  owner.media.update(netEase)
  await wait("read current order before the first press") { !button.isHidden }
  precondition(button.toolTip == "随机播放 → 顺序播放" && requests.isEmpty)
  owner.media.update(netEase)
  await Task.yield()
  precondition(readings == [42])
  let previous = player.subviews.first { $0.toolTip == "上一首" }!
  precondition(!button.isHidden && button.image != nil && button.frame.maxX < previous.frame.minX)
  precondition(title.frame.maxX < button.frame.minX && title.frame.width < originalWidth)
  let tips = ["顺序播放 → 单曲循环", "单曲循环 → 列表循环", "列表循环 → 随机播放", "随机播放 → 顺序播放"]
  for (index, tip) in tips.enumerated() {
    button.performClick(nil)
    await wait("playback order selection") { requests.count == index + 1 }
    precondition(button.toolTip == tip && button.image != nil)
  }
  precondition(requests == [.sequential, .repeatOne, .repeatAll, .shuffle])
  let paths = requests.map(\.menuPath)
  precondition(paths.map { $0.map { $0[0] } } == [
    ["控制", "循环播放", "关"], ["控制", "循环播放", "单曲"], ["控制", "循环播放", "全部"], ["控制", "随机播放"],
  ])
  precondition(paths.map { $0.map { $0[1] } } == [
    ["Controls", "Repeat", "Off"], ["Controls", "Repeat", "One"], ["Controls", "Repeat", "All"], ["Controls", "Shuffle"],
  ])
  button.performClick(nil)
  button.performClick(nil)
  await wait("queued order changes") { requests.count == 6 }
  precondition(requests.suffix(2) == [.sequential, .repeatOne] && button.toolTip == tips[1])
  print("PASS: NetEase order cycles on each click, including wraparound and rapid clicks")

  button.performClick(nil)
  owner.media.update(other)
  precondition(button.isHidden && title.frame.width == originalWidth)
  owner.media.update(netEase)
  precondition(button.toolTip == tips[1])
  owner.media.update(try track("com.netease.163music", 43))
  await wait("new process with no known order") { !button.isHidden }
  precondition(button.toolTip == "播放顺序 · 状态未知 → 顺序播放")
  owner.media.update(netEase)
  owner.switchSection()
  owner.finishAnimation()
  precondition(owner.showsPlayer)
  owner.media.update(nil)
  precondition(button.isHidden)
  await Task.yield()
  precondition(requests.count == 6)
  print("PASS: player change cancels pending actions and the last order belongs to one NetEase process")

  // Replay the system events seen while NetEase was still producing audio.
  // Send them during each queued press, before the menu action returns.
  let interrupted = try JSONDecoder().decode(Track.self, from: Data(
    #"{"bundleIdentifier":"com.netease.163music","processIdentifier":42,"playing":false,"playbackRate":1,"title":"Sample"}"#.utf8))
  let missing = try JSONDecoder().decode(Track.self, from: Data(
    #"{"bundleIdentifier":"com.netease.163music","processIdentifier":42,"playing":false}"#.utf8))
  let playback = owner.playback
  playback.changed = { [weak owner] in owner?.media.update($0) }
  playback.receive(netEase)
  player.sendOrder = { mode, pid in
    precondition(pid == 42)
    playback.receive(interrupted)
    playback.receive(missing, output: { (nil, $0 == 42) })
    requests.append(mode)
    return true
  }
  for _ in 0..<8 { button.performClick(nil) }
  await wait("queued order changes during missing metadata") { requests.count == 14 }
  try await Task.sleep(for: .milliseconds(600))
  precondition(requests.suffix(8) == [.repeatAll, .shuffle, .sequential, .repeatOne,
                                      .repeatAll, .shuffle, .sequential, .repeatOne])
  precondition(owner.showsPlayer && owner.media.showsCompactPlayer && player.track?.isPlaying == true)
  precondition(!button.isHidden && button.toolTip == tips[1])
  playback.receive(other)
  precondition(button.isHidden && player.track?.processIdentifier == 41)
  player.readOrder = { _ in .repeatOne }
  playback.receive(netEase)
  await wait("initial single repeat") { button.toolTip == tips[1] && !button.isHidden }
  button.performClick(nil)
  await wait("cycle from actual mode") { requests.count == 15 }
  precondition(requests.last == .repeatAll && button.toolTip == tips[2])
  player.readOrder = { _ in .sequential }
  player.isHidden = true
  player.isHidden = false
  await wait("refresh after external mode change") { button.toolTip == tips[0] }
  precondition(requests.count == 15)
  owner.media.stop()
  print("PASS: initial mode and reopening use the observed NetEase order without sending an action")
  print("PASS: NetEase order and playback survive repeated metadata loss while switching modes")
}
