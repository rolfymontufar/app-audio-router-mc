import AudioToolbox
import CoreAudio

struct OutputDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let isBluetooth: Bool
}

enum AudioDevices {
    /// All devices that can play audio, Bluetooth ones first. Our own aggregate device is excluded.
    static func outputDevices() -> [OutputDevice] {
        let ids = (try? CA.readIDs(.system, kAudioHardwarePropertyDevices)) ?? []
        let devices: [OutputDevice] = ids.compactMap { id in
            let outputStreams = (try? CA.readIDs(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)) ?? []
            guard !outputStreams.isEmpty else { return nil }

            let transport: UInt32 = (try? CA.read(id, kAudioDevicePropertyTransportType, initial: UInt32(0))) ?? 0
            guard transport != kAudioDeviceTransportTypeAggregate else { return nil }

            guard let uid = CA.readString(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let name = CA.readString(id, kAudioObjectPropertyName) ?? uid
            let isBluetooth = transport == kAudioDeviceTransportTypeBluetooth
                || transport == kAudioDeviceTransportTypeBluetoothLE
            return OutputDevice(id: id, uid: uid, name: name, isBluetooth: isBluetooth)
        }
        return devices.sorted { $0.isBluetooth && !$1.isBluetooth }
    }

    /// The system output, where every non-routed app plays.
    static func defaultOutputID() -> AudioObjectID {
        (try? CA.read(.system, kAudioHardwarePropertyDefaultOutputDevice, initial: AudioObjectID.unknown)) ?? .unknown
    }

    // MARK: - Volume (same control as the Mac's volume keys)

    private static func volumeAddress() -> AudioObjectPropertyAddress {
        CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput)
    }

    static func canSetVolume(_ id: AudioObjectID) -> Bool {
        var addr = volumeAddress()
        guard AudioObjectHasProperty(id, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
    }

    static func volume(_ id: AudioObjectID) -> Float? {
        try? CA.read(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                     scope: kAudioObjectPropertyScopeOutput, initial: Float32(0))
    }

    static func setVolume(_ id: AudioObjectID, _ value: Float) {
        var addr = volumeAddress()
        var volume = Float32(min(max(value, 0), 1))
        AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume)
    }
}
