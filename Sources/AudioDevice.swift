import CoreAudio
import Foundation

/// Notices when the sound loses its device, such as headphones switched off or unplugged.
/// macOS then moves the sound to the loudspeakers, which at night is the last thing you want.
final class AudioDevice {
    private var device = AudioDevice.current()
    private var address = AudioDevice.address(kAudioHardwarePropertyDefaultOutputDevice)
    private var listener: AudioObjectPropertyListenerBlock?

    init(onGone: @escaping () -> Void) {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let before = self.device
            self.device = Self.current()
            // picking another device yourself leaves the old one there: that is not a surprise
            if let before, before != self.device, !Self.isAlive(before) { onGone() }
        }
        self.listener = listener
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
    }

    deinit {
        if let listener { AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener) }
    }

    static func current() -> AudioObjectID? {
        read(kAudioHardwarePropertyDefaultOutputDevice, of: AudioObjectID(kAudioObjectSystemObject)).flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    static func isAlive(_ device: AudioObjectID) -> Bool { read(kAudioDevicePropertyDeviceIsAlive, of: device) == 1 }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> UInt32? {
        var place = address(selector), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr ? value : nil
    }
}
