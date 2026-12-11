import CoreAudio
import Foundation

/// Whether the default audio input device is in use by any process.
public enum MicrophoneStatus: Equatable, Sendable {
    /// Some process is recording from the default input device: a call, most often. Dictation
    /// and voice memos look the same.
    case inUse
    case idle
    /// The Mac has no audio input device.
    case noInputDevice
    /// CoreAudio refused the question, with this error code.
    case failed(Int32)
}

/// Asks CoreAudio whether the default input device is running somewhere. This reads a property
/// of the device; it opens no audio stream, hears nothing and needs no permission.
public enum MicrophoneProbe {
    public static func read() -> MicrophoneStatus {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        var status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        guard status == noErr else { return .failed(status) }
        guard device != kAudioObjectUnknown else { return .noInputDevice }

        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running)
        guard status == noErr else { return .failed(status) }
        return running != 0 ? .inUse : .idle
    }
}
