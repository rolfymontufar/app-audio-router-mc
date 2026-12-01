import AppKit
import AudioToolbox
import Combine
import CoreAudio

struct VolumeControl {
    let deviceID: AudioObjectID
    let name: String
    var value: Float
    /// false = speaker has no hardware volume, so the app scales the audio itself.
    let isHardware: Bool
}

final class RouterModel: ObservableObject {
    @Published var enabled: Bool { didSet { settingsChanged() } }
    @Published var browsers: Set<Browser> { didSet { settingsChanged() } }
    @Published var selectedDeviceUID: String? { didSet { settingsChanged() } }

    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var status = "Starting…"
    @Published private(set) var isRouting = false
    @Published private(set) var speakerVolume: VolumeControl?
    @Published private(set) var macVolume: VolumeControl?

    private let router = TapRouter()
    private let defaults = UserDefaults.standard
    private var activeProcesses: [AudioObjectID] = []
    private var activeDeviceUID: String?
    private var pendingRefresh: DispatchWorkItem?
    private var volumeListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]

    init() {
        enabled = defaults.object(forKey: "enabled") as? Bool ?? true
        let saved = defaults.stringArray(forKey: "browsers") ?? [Browser.brave.rawValue, Browser.chrome.rawValue]
        browsers = Set(saved.compactMap(Browser.init(rawValue:)))
        selectedDeviceUID = defaults.string(forKey: "deviceUID")
        router.gain = defaults.object(forKey: "softwareGain") as? Float ?? 1

        listen(kAudioHardwarePropertyDevices)
        listen(kAudioHardwarePropertyProcessObjectList)
        listen(kAudioHardwarePropertyDefaultOutputDevice)

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.router.stop()
        }

        refresh()
    }

    func toggle(_ browser: Browser) {
        if browsers.contains(browser) { browsers.remove(browser) } else { browsers.insert(browser) }
    }

    // MARK: - Volume

    /// Re-reads both volumes (they can also change via the volume keys or Control Center).
    func reloadVolumes() {
        if let uid = selectedDeviceUID, let device = devices.first(where: { $0.uid == uid }) {
            let hardware = AudioDevices.canSetVolume(device.id)
            let value = hardware ? (AudioDevices.volume(device.id) ?? 1) : router.gain
            speakerVolume = VolumeControl(deviceID: device.id, name: device.name, value: value, isHardware: hardware)
        } else {
            speakerVolume = nil
        }

        let macID = AudioDevices.defaultOutputID()
        if macID != .unknown, macID != speakerVolume?.deviceID, AudioDevices.canSetVolume(macID) {
            let name = CA.readString(macID, kAudioObjectPropertyName) ?? "Mac"
            macVolume = VolumeControl(deviceID: macID, name: name, value: AudioDevices.volume(macID) ?? 1, isHardware: true)
        } else {
            macVolume = nil
        }

        watchVolumes(of: Set([speakerVolume?.deviceID, macVolume?.deviceID].compactMap { $0 }))
    }

    /// Volume addresses that change when the volume keys or Control Center are used.
    /// Not every device has all of them; missing ones are simply skipped.
    private static let volumeAddresses: [AudioObjectPropertyAddress] = [
        CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput),
    ] + (0...2).map {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                   mScope: kAudioObjectPropertyScopeOutput, mElement: $0)
    }

    /// Keeps a volume listener on exactly the devices shown as sliders.
    private func watchVolumes(of devices: Set<AudioObjectID>) {
        for (id, block) in volumeListeners where !devices.contains(id) {
            for var addr in Self.volumeAddresses {
                AudioObjectRemovePropertyListenerBlock(id, &addr, .main, block)
            }
            volumeListeners[id] = nil
        }
        for id in devices where volumeListeners[id] == nil {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.reloadVolumes() }
            for var addr in Self.volumeAddresses where AudioObjectHasProperty(id, &addr) {
                AudioObjectAddPropertyListenerBlock(id, &addr, .main, block)
            }
            volumeListeners[id] = block
        }
    }

    func setSpeakerVolume(_ value: Float) {
        guard var control = speakerVolume else { return }
        control.value = value
        speakerVolume = control
        if control.isHardware {
            AudioDevices.setVolume(control.deviceID, value)
        } else {
            router.gain = value
            defaults.set(value, forKey: "softwareGain")
        }
    }

    func setMacVolume(_ value: Float) {
        guard var control = macVolume else { return }
        control.value = value
        macVolume = control
        AudioDevices.setVolume(control.deviceID, value)
    }

    // MARK: - Private

    private func settingsChanged() {
        defaults.set(enabled, forKey: "enabled")
        defaults.set(browsers.map(\.rawValue), forKey: "browsers")
        defaults.set(selectedDeviceUID, forKey: "deviceUID")
        scheduleRefresh()
    }

    /// Core Audio fires bursts of notifications, so coalesce them.
    private func scheduleRefresh() {
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func listen(_ selector: AudioObjectPropertySelector) {
        var addr = CA.address(selector)
        AudioObjectAddPropertyListenerBlock(.system, &addr, .main) { [weak self] _, _ in
            self?.scheduleRefresh()
        }
    }

    private func refresh() {
        devices = AudioDevices.outputDevices()
        defer { reloadVolumes() }
        if selectedDeviceUID == nil, let firstBluetooth = devices.first(where: \.isBluetooth) {
            selectedDeviceUID = firstBluetooth.uid  // didSet schedules another refresh
            return
        }

        guard enabled else { return stopRouting("Off") }
        guard let uid = selectedDeviceUID, let device = devices.first(where: { $0.uid == uid }) else {
            return stopRouting("Speaker not connected")
        }
        guard !browsers.isEmpty else { return stopRouting("No browser selected") }

        let processes = AudioProcesses.matching(browsers).map(\.id).sorted()
        guard !processes.isEmpty else { return stopRouting("Browser not running") }

        // Only rebuild when something relevant changed, to avoid audio glitches.
        if router.isRunning, processes == activeProcesses, uid == activeDeviceUID { return }

        do {
            try router.start(processes: processes, outputUID: uid)
            activeProcesses = processes
            activeDeviceUID = uid
            isRouting = true
            let names = Browser.allCases.filter(browsers.contains).map(\.displayName).joined(separator: " + ")
            status = "Routing \(names) to \(device.name)"
        } catch {
            stopRouting("Error: \(error)")
        }
    }

    private func stopRouting(_ message: String) {
        router.stop()
        activeProcesses = []
        activeDeviceUID = nil
        isRouting = false
        status = message
    }
}
