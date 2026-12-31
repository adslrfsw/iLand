import AppKit
import CoreAudio
import IOKit.ps

struct IslandEvent: Equatable {
  let symbol: String
  let title: String
  let detail: String

  @MainActor static func caps(_ on: Bool) -> Self {
    .init(symbol: on ? "capslock.fill" : "capslock", title: localized("大写锁定"),
          detail: on ? localized("已开启") : localized("已关闭"))
  }
}

struct BatteryState {
  let plugged, charging: Bool
  let percent: Int

  @MainActor var event: IslandEvent {
    .init(symbol: plugged ? "bolt.fill" : "battery.50",
          title: plugged ? (charging ? localized("正在充电") : localized("已接通电源")) : localized("使用电池"),
          detail: localized("\(percent)%"))
  }

  static func current() -> Self? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() else { return nil }
    for source in sources as NSArray {
      guard let data = IOPSGetPowerSourceDescription(info, source as CFTypeRef)?.takeUnretainedValue() as? [String: Any],
            data[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
            let state = data[kIOPSPowerSourceStateKey] as? String,
            let value = data[kIOPSCurrentCapacityKey] as? Int,
            let max = data[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
      return .init(plugged: state == kIOPSACPowerValue, charging: data[kIOPSIsChargingKey] as? Bool == true,
                   percent: value * 100 / max)
    }
    return nil
  }
}

struct ConnectedDevice: Equatable {
  let name: String
  let left: String?
  let right: String?

  @MainActor var event: IslandEvent {
    let pods = name.localizedCaseInsensitiveContains("AirPods")
    let charge = [left.map { localized("左 \($0)") }, right.map { localized("右 \($0)") }]
      .compactMap { $0 }.joined(separator: "  ")
    return .init(symbol: pods ? "airpodspro" : "dot.radiowaves.left.and.right",
                 title: name, detail: charge.isEmpty ? localized("已连接") : charge)
  }

  // Only ask System Profiler for names and charge when the set of Bluetooth links changes.
  static func links() -> Set<UInt64>? {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBluetoothDevice"),
                                       &iterator) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(iterator) }
    var ids = Set<UInt64>()
    while case let device = IOIteratorNext(iterator), device != 0 {
      defer { IOObjectRelease(device) }
      var id: UInt64 = 0
      if IORegistryEntryGetRegistryEntryID(device, &id) == KERN_SUCCESS { ids.insert(id) }
    }
    return ids
  }

  static func snapshot() -> [String: Self]? {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(filePath: "/usr/sbin/system_profiler")
    process.arguments = ["SPBluetoothDataType", "-json", "-timeout", "5"]
    process.standardOutput = pipe
    do { try process.run() } catch { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? parse(data) : nil
  }

  static func parse(_ data: Data) -> [String: Self]? {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]],
          let report = json["SPBluetoothDataType"]?.first else { return nil }
    var result = [String: Self]()
    for entry in report["device_connected"] as? [[String: [String: Any]]] ?? [] {
      for (name, values) in entry {
        guard let id = values["device_address"] as? String else { continue }
        result[id] = Self(name: name, left: values["device_batteryLevelLeft"] as? String,
                          right: values["device_batteryLevelRight"] as? String)
      }
    }
    return result
  }
}

@MainActor final class SystemEvents {
  private var localFlags: Any?
  private var globalFlags: Any?
  private var caps = false
  private var battery: BatteryState?
  private var mic: (device: AudioObjectID, muted: Bool)?
  private var inputRoute: AudioObservation?
  private var inputMute: AudioObservation?
  private var bluetoothTask: Task<Void, Never>?
  private var links: Set<UInt64>?
  private var devices: [String: ConnectedDevice]?
  private var publish: ((IslandEvent) -> Void)?

  func stop() {
    publish = nil
    if let localFlags { NSEvent.removeMonitor(localFlags) }
    if let globalFlags { NSEvent.removeMonitor(globalFlags) }
    localFlags = nil
    globalFlags = nil
    inputRoute = nil
    inputMute = nil
    mic = nil
    battery = nil
    bluetoothTask?.cancel()
    links = nil
    devices = nil
  }

  func start(publish: @escaping (IslandEvent) -> Void) {
    stop()
    self.publish = publish
    caps = NSEvent.modifierFlags.contains(.capsLock)
    localFlags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
      self?.updateCaps(event.modifierFlags)
      return event
    }
    inputRoute = AudioObservation(AudioObjectID(kAudioObjectSystemObject),
      kAudioHardwarePropertyDefaultInputDevice) { [weak self] in self?.checkInput() }
    refresh(trusted: AXIsProcessTrusted())
  }

  // Share the island's one-second tick for power, Bluetooth and missed events.
  // Only observe modifier changes globally while Accessibility is available.
  func refresh(trusted: Bool) {
    guard let publish else { return }
    if !trusted, let globalFlags {
      NSEvent.removeMonitor(globalFlags)
      self.globalFlags = nil
    } else if trusted, globalFlags == nil {
      globalFlags = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
        self?.updateCaps(event.modifierFlags)
      }
    }
    updateCaps(NSEvent.modifierFlags)
    checkInput()
    if let next = BatteryState.current() {
      if let battery, battery.plugged != next.plugged { publish(next.event) }
      battery = next
    }
    checkBluetooth()
  }

  func updateCaps(_ flags: NSEvent.ModifierFlags) {
    let locked = flags.contains(.capsLock)
    guard locked != caps else { return }
    caps = locked
    publish?(.caps(locked))
  }

  private func checkInput() {
    guard let publish else { return }
    let next = AudioOutput.inputMute
    if let mic, let next, mic.device == next.device, mic.muted != next.muted {
      publish(.init(symbol: next.muted ? "mic.slash.fill" : "mic.fill", title: localized("麦克风"),
                    detail: next.muted ? localized("已静音") : localized("已取消静音")))
    }
    if mic?.device != next?.device {
      inputMute = next.flatMap { input in
        AudioObservation(input.device, kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput) {
          [weak self] in self?.checkInput()
        }
      }
    }
    mic = next
  }

  private func checkBluetooth() {
    guard let next = ConnectedDevice.links(), next != links else { return }
    links = next
    bluetoothTask?.cancel()
    bluetoothTask = Task { [weak self] in
      if self?.devices != nil { try? await Task.sleep(for: .milliseconds(650)) }
      guard !Task.isCancelled else { return }
      let result = await Task.detached(priority: .utility) { ConnectedDevice.snapshot() }.value
      guard !Task.isCancelled, let self, let publish, let result else { return }
      defer { devices = result }
      guard let devices else { return }
      if let entry = result.first(where: { devices[$0.key] == nil }) {
        publish(entry.value.event)
      } else if let entry = devices.first(where: { result[$0.key] == nil }) {
        publish(.init(symbol: "bolt.horizontal.circle", title: entry.value.name, detail: localized("已断开")))
      }
    }
  }
}
