//
//  AudioInputDevice.swift
//  PlaylistDetection
//

import CoreAudio
import Foundation

/// The user's choice in the audio input picker.
enum AudioInputSelection: Hashable {
    case systemAudio
    case systemDefault
    case device(AudioInputDevice)
}

/// An audio input device available for recording, backed by a Core Audio device.
struct AudioInputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String

    /// All devices that have at least one input stream.
    static func allInputs() -> [AudioInputDevice] {
        systemDeviceIDs().compactMap { deviceID in
            guard hasInputStreams(deviceID) else { return nil }
            return AudioInputDevice(id: deviceID, name: name(of: deviceID) ?? "Unknown Device")
        }
    }

    private static func propertyAddress(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func systemDeviceIDs() -> [AudioDeviceID] {
        var address = propertyAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }

        var deviceIDs = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &deviceIDs) == noErr else {
            return []
        }
        return deviceIDs
    }

    private static func hasInputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var address = propertyAddress(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr else { return false }
        return size > 0
    }

    private static func name(of deviceID: AudioDeviceID) -> String? {
        var address = propertyAddress(kAudioObjectPropertyName)
        var name: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &name) {
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, $0)
        }
        return status == noErr ? name as String : nil
    }
}
