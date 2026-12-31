import AudioToolbox
import Foundation

enum AudioOutput {
  private static let system = AudioObjectID(kAudioObjectSystemObject)
  private static let route = kAudioHardwarePropertyDefaultOutputDevice
  private static let output = kAudioDevicePropertyScopeOutput

  private static func address(_ key: AudioObjectPropertySelector,
                              _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
    -> AudioObjectPropertyAddress {
    .init(mSelector: key, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }

  private static func read<T: BitwiseCopyable>(_ id: AudioObjectID, _ key: AudioObjectPropertyAddress,
                                              into value: inout T) -> Bool {
    var key = key, size = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(id, &key, 0, nil, &size, &value) == noErr
  }

  private static func writable(_ id: AudioObjectID, _ key: AudioObjectPropertyAddress) -> Bool {
    var key = key, writable = DarwinBoolean(false)
    return AudioObjectIsPropertySettable(id, &key, &writable) == noErr && writable.boolValue
  }

  private static func write<T: BitwiseCopyable>(_ id: AudioObjectID, _ key: AudioObjectPropertyAddress,
                                               _ value: T) -> Bool {
    var key = key, value = value
    return writable(id, key)
      && AudioObjectSetPropertyData(id, &key, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
  }

  static var current: AudioObjectID {
    var id: AudioObjectID = 0
    return read(system, address(route), into: &id) ? id : 0
  }

  static func devices() -> [(id: AudioObjectID, name: String)] {
    var key = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &key, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
    guard AudioObjectGetPropertyData(system, &key, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.compactMap { id in
      var allowed: UInt32 = 0
      var name: Unmanaged<CFString>?
      guard read(id, address(kAudioDevicePropertyDeviceCanBeDefaultDevice, output), into: &allowed),
        allowed != 0, read(id, address(kAudioObjectPropertyName), into: &name), let name
      else { return nil }
      return (id, name.takeRetainedValue() as String)
    }
  }

  static func select(_ id: AudioObjectID) -> Bool {
    devices().contains { $0.id == id } && write(system, address(route), id)
  }

  private static var volumeKey: AudioObjectPropertyAddress {
    address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, output)
  }

  static func canAdjust(_ id: AudioObjectID) -> Bool { writable(id, volumeKey) }

  static func setVolume(_ value: Float, device: AudioObjectID) -> Bool {
    guard value.isFinite, device != 0, current == device else { return false }
    let level = min(1, max(0, value))
    guard write(device, volumeKey, level) else { return false }
    let mute = address(kAudioDevicePropertyMute, output)
    var muted: UInt32 = 0
    if level > 0, read(device, mute, into: &muted), muted != 0 {
      return write(device, mute, UInt32(0))
    }
    return true
  }

  static func adjust(_ delta: Float) -> Int? {
    guard let state = outputLevel else { return nil }
    let target = min(1, max(0, state.level + delta))
    guard setVolume(target, device: state.device) else { return nil }
    return Int((target * 100).rounded())
  }

  static var inputMute: (device: AudioObjectID, muted: Bool)? {
    var id: AudioObjectID = 0, muted: UInt32 = 0
    guard read(system, address(kAudioHardwarePropertyDefaultInputDevice), into: &id),
          id != 0, read(id, address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput),
                        into: &muted) else { return nil }
    return (id, muted != 0)
  }

  static var outputLevel: (device: AudioObjectID, level: Float)? {
    let id = current
    var level: Float = 0, muted: UInt32 = 0
    guard id != 0, read(id, volumeKey, into: &level), level.isFinite else { return nil }
    _ = read(id, address(kAudioDevicePropertyMute, output), into: &muted)
    return (id, muted == 0 ? min(1, max(0, level)) : 0)
  }
}
