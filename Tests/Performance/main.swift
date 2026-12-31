import Foundation

func positive(_ position: Int) -> Int {
  guard let n = Int(CommandLine.arguments[position]), n > 0 else {
    print("请输入正整数")
    exit(1)
  }
  return n
}

func usage(_ pid: pid_t) -> rusage_info_v6 {
  var info = rusage_info_v6()
  let status = withUnsafeMutablePointer(to: &info) {
    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
      proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
    }
  }
  guard status == 0 else { perror("proc_pid_rusage"); exit(1) }
  return info
}

// Both CPU time and mach_absolute_time are in Mach ticks on Apple silicon.
// ri_energy_nj is the kernel's estimate for this process, not whole-system power.
@MainActor func measure(_ name: String, pid: pid_t = getpid(), _ body: () -> Void) {
  var timebase = mach_timebase_info_data_t()
  mach_timebase_info(&timebase)
  let start = usage(pid), t0 = mach_absolute_time()
  body()
  let dt = Double(mach_absolute_time() - t0), end = usage(pid)
  guard start.ri_proc_start_abstime == end.ri_proc_start_abstime else { print("进程已更换"); exit(1) }
  let seconds = dt * Double(timebase.numer) / Double(timebase.denom) / 1e9
  let cpu = Double(end.ri_user_time + end.ri_system_time - start.ri_user_time - start.ri_system_time) / dt
  let wakes = Double(end.ri_interrupt_wkups - start.ri_interrupt_wkups) / seconds
  let power = Double(end.ri_energy_nj - start.ri_energy_nj) / 1e6 / seconds
  print(name, String(format: "%.3fs CPU=%.3f%% intr/s=%.2f mW=%.2f footprint=%.2f→%.2f MiB peak=%.2f MiB",
    seconds, 100 * cpu, wakes, power, Double(start.ri_phys_footprint) / 1048576,
    Double(end.ri_phys_footprint) / 1048576, Double(end.ri_lifetime_max_phys_footprint) / 1048576))
  fflush(nil)
}

#if MEASURE_INSTALLED
let seconds = positive(2)
measure("iLand", pid: pid_t(positive(1))) { Thread.sleep(forTimeInterval: Double(seconds)) }
#else
import AppKit

@MainActor func run(_ seconds: Double) {
  RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
let suite = "iLand.Performance." + UUID().uuidString
let prefs = UserDefaults(suiteName: suite)!
let dir = URL.temporaryDirectory.appending(path: suite)
let owner = Launcher(defaults: prefs, hiding: .system(RecordingPolicy()))
owner.store = dir.appending(path: "items.json")
defer {
  owner.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
  owner.panel.orderOut(nil)
  prefs.removePersistentDomain(forName: suite)
  try? FileManager.default.removeItem(at: dir)
}

// Exercise real views without launching the media adapter, enabling menu
// hiding, installing mouse hooks or capturing the actual menu bar.
owner.panel.ignoresMouseEvents = true
owner.panel.hasShadow = false
owner.panel.alphaValue = 0.01
owner.panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 3)
owner.panel.contentView = owner.root
owner.root.wantsLayer = true
owner.root.layer?.addSublayer(owner.root.backdrop)
owner.root.addSubview(owner.indicators)
owner.root.addSubview(owner.pet)
owner.root.addSubview(owner.content)
owner.content.addSubview(owner.player)
owner.indicators.addSubview(owner.player.compact)
owner.status.isHidden = true
owner.attach(to: NSScreen.main!)
owner.panel.orderFrontRegardless()
owner.recovery.observeApplications()
let seconds = positive(1), cycles = positive(2)
print("apps", NSWorkspace.shared.runningApplications.count, "Hz", owner.panel.screen?.maximumFramesPerSecond ?? 0)

@MainActor func sample(_ name: String, prepare: (Int) -> Void = { _ in }) {
  run(0.75)
  measure(name) {
    for index in 0..<seconds {
      let start = CACurrentMediaTime()
      autoreleasepool {
        prepare(index)
        owner.refreshPanel()
        run(max(0, 1 - (CACurrentMediaTime() - start)))
      }
    }
  }
}

sample("collapsed")
owner.eventsEnabled = true
run(1)
sample("collapsed-events")
let track = try JSONDecoder().decode(Track.self, from: Data(
  #"{"playing":true,"title":"iLand sample","durationMicros":300000000}"#.utf8))
owner.media.update(track)
owner.pet.select(side: .hidden)
sample("waveform")
owner.pet.select(side: .right)
sample("waveform-pet")
measure("duplicate-media-300") {
  for _ in 0..<300 { autoreleasepool { owner.media.update(track) } }
}
owner.media.update(nil)
run(1)
let gap = Playback(directory: dir)
gap.receive(try JSONDecoder().decode(Track.self, from: Data(
  "{\"playing\":true,\"processIdentifier\":\(getpid())}".utf8)))
gap.receive(nil)
sample("silent-gap")
gap.stop()
owner.eventsEnabled = false

let context = IconResources.bitmap(112, 48)!
context.setFillColor(gray: 1, alpha: 1)
context.fillEllipse(in: CGRect(x: 18, y: 6, width: 40, height: 36))
context.fill(CGRect(x: 74, y: 10, width: 10, height: 26))
let image = context.makeImage()!
@MainActor func encode() -> String {
  MenuSnapshot.encode(MenuSnapshot.isolate(image, scale: 2, number: "1")!, scale: 2)!
}
let png = encode()
measure("png-roundtrip-1000") {
  for _ in 0..<1000 { autoreleasepool { precondition(MenuSnapshot.image(encode()) != nil) } }
}

let fixtures = (0..<24).map {
  Extra(bundle: "test.iland.perf.\($0)", name: "Test", key: nil, value: "", builtin: nil, snapshotPNG: png)
}
let systemBundles = owner.runningBundles
owner.runningBundles = { systemBundles().union(fixtures.map(\.bundle)) }
owner.expand(true)
run(0.6)
for count in [6, 24] {
  precondition(owner.save(Array(fixtures.prefix(count))))
  precondition(owner.icons.active.count == count)
  sample("expanded-\(count)") { index in
    for button in owner.buttons { button.reading = index.isMultiple(of: 2) ? "1" : "999+" }
  }
}
owner.expand(false)
run(0.5)
measure("expand-collapse-\(cycles)") {
  for _ in 0..<cycles {
    autoreleasepool {
      owner.expand(true)
      run(0.36)
      precondition(!owner.motion.isAnimating)
      owner.expand(false)
      run(0.29)
      precondition(!owner.motion.isAnimating)
    }
  }
}
sample("settled")
#endif
