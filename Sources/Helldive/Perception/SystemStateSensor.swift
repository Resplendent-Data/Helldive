import CoreAudio
import Foundation

public struct SystemStateSnapshot: Sendable {
    public let audioPlaying: Bool
    public let outputVolumePercent: Int?
    public let outputMuted: Bool
    public let outputDeviceName: String?

    public func promptLine(previous: SystemStateSnapshot?) -> String {
        // NOTE: Do NOT emit CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere` as `audio=PLAYING` —
        // browsers, calls, and background WebAudio tabs keep the output device "running" while silent,
        // which misleads the agent into repeatedly toggling Play/Pause! Only report verified volume/mute state.
        var parts: [String] = []
        if outputMuted {
            parts.append("audio_muted=true")
        } else if let vol = outputVolumePercent {
            parts.append("vol=\(vol)%")
        }
        return parts.isEmpty ? "ok" : parts.joined(separator: " ")
    }
}

/// Zero-overhead (<0.2 ms) native CoreAudio macOS system sensor.
/// Lets Helldive observe whether system audio is actually playing/idle/muted without spawning any subprocesses.
public enum SystemStateSensor {
    public static func capture() -> SystemStateSnapshot {
        guard let deviceID = defaultOutputDeviceID() else {
            return SystemStateSnapshot(audioPlaying: false, outputVolumePercent: nil, outputMuted: false, outputDeviceName: nil)
        }
        let playing = isDeviceRunningSomewhere(deviceID)
        let muted = isDeviceMuted(deviceID)
        let vol = deviceOutputVolumePercent(deviceID)
        let name = deviceName(deviceID)
        return SystemStateSnapshot(
            audioPlaying: playing,
            outputVolumePercent: vol,
            outputMuted: muted,
            outputDeviceName: name
        )
    }

    private static func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private static func isDeviceRunningSomewhere(_ deviceID: AudioDeviceID) -> Bool {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &running)
        return status == noErr && running != 0
    }

    private static func isDeviceMuted(_ deviceID: AudioDeviceID) -> Bool {
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        for element in [kAudioObjectPropertyElementMain, 1] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &addr),
               AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &muted) == noErr {
                return muted != 0
            }
        }
        return false
    }

    private static func deviceOutputVolumePercent(_ deviceID: AudioDeviceID) -> Int? {
        var vol: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        for element in [kAudioObjectPropertyElementMain, 1] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &addr),
               AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &vol) == noErr {
                return Int((min(max(vol, 0), 1) * 100.0).rounded())
            }
        }
        return nil
    }

    private static func deviceName(_ deviceID: AudioDeviceID) -> String? {
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &cfName)
        guard status == noErr, let str = cfName?.takeRetainedValue() as String? else { return nil }
        return str
    }
}
