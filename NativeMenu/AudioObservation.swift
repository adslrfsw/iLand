import CoreAudio
import Dispatch

// Core Audio requires the same block and queue when removing a listener.
final class AudioObservation {
  let object: AudioObjectID
  private var address: AudioObjectPropertyAddress
  private let block: AudioObjectPropertyListenerBlock

  init?(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        changed: @escaping @MainActor @Sendable () -> Void) {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
      mElement: kAudioObjectPropertyElementMain)
    let block: AudioObjectPropertyListenerBlock = { _, _ in
      Task { @MainActor in changed() }
    }
    guard AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr else { return nil }
    self.object = object
    self.address = address
    self.block = block
  }

  deinit {
    AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
  }
}
