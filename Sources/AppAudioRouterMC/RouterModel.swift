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
    /// Bundle IDs of the apps whose audio goes to the speaker.
    @Published var selectedApps: Set<String> { didSet { settingsChanged() } }
    @Published var selectedDeviceUID: String? { didSet { settingsChanged() } }

    @Published private(set) var devices: [OutputDevice] = []
    /// Apps known to Core Audio plus selected apps that aren't running.
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var status = "Starting…"
    @Published private(set) var isRouting = false
    @Published private(set) var speakerVolume: VolumeControl?
    @Published private(set) var macVolume: VolumeControl?

    private let router = TapRouter()
    private let defaults = UserDefaults.standard
    private var activeProcesses: [AudioObjectID] = []
    private var activeDeviceUID: String?
    private var pendingRefresh: DispatchWorkItem?
    /// Names of selected apps, so they can be listed while not running.
    private var savedNames: [String: String]
    private var playingTimer: Timer?
    private var volumeListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]

    init() {
        Self.migrateSettingsFromOldName()
        enabled = defaults.object(forKey: "enabled") as? Bool ?? true
        savedNames = defaults.dictionary(forKey: "appNames") as? [String: String] ?? [:]
        if let saved = defaults.stringArray(forKey: "selectedApps") {
            selectedApps = Set(saved)
        } else {
            // Migrate the MVP's browser checkboxes.
            let legacy = ["brave": "com.brave.Browser", "chrome": "com.google.Chrome"]
            let old = defaults.stringArray(forKey: "browsers") ?? []
            selectedApps = Set(old.compactMap { legacy[$0] })
        }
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
        startPlayingTimer()
    }

    func toggle(_ app: AudioApp) {
        if selectedApps.contains(app.bundleID) {
            selectedApps.remove(app.bundleID)
        } else {
            savedNames[app.bundleID] = app.name
            defaults.set(savedNames, forKey: "appNames")
            selectedApps.insert(app.bundleID)
        }
    }

    /// Called when the menu opens, so the "playing" dots are current.
    func menuOpened() {
        reloadVolumes()
        scheduleRefresh()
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

    /// The app used to be called BrowserAudioRouter (bundle ID local.browseraudiorouter).
    /// Copy its saved settings once so the rename doesn't reset them.
    private static func migrateSettingsFromOldName() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "migratedFromBrowserAudioRouter") else { return }
        defaults.set(true, forKey: "migratedFromBrowserAudioRouter")
        guard let old = defaults.persistentDomain(forName: "local.browseraudiorouter") else { return }
        for (key, value) in old where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
    }

    private func settingsChanged() {
        defaults.set(enabled, forKey: "enabled")
        defaults.set(Array(selectedApps), forKey: "selectedApps")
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
        let allProcesses = AudioProcesses.all()
        updateAppList(allProcesses)
        defer { reloadVolumes() }
        if selectedDeviceUID == nil, let firstBluetooth = devices.first(where: \.isBluetooth) {
            selectedDeviceUID = firstBluetooth.uid  // didSet schedules another refresh
            return
        }

        guard enabled else { return stopRouting("Off") }
        guard let uid = selectedDeviceUID, let device = devices.first(where: { $0.uid == uid }) else {
            return stopRouting("Speaker not connected")
        }
        guard !selectedApps.isEmpty else { return stopRouting("No app selected") }

        let matched = allProcesses.filter { selectedApps.contains($0.appBundleID) }
        let processes = matched.map(\.id).sorted()
        guard !processes.isEmpty else { return stopRouting("Selected apps aren't playing audio yet") }

        if router.isRunning, processes == activeProcesses, uid == activeDeviceUID { return }

        do {
            // Same speaker: just change which apps are captured, no rebuild.
            // Otherwise start the new route before the old one stops (no blip on the Mac).
            let updatedInPlace = router.isRunning && router.outputUID == uid
                && router.updateProcesses(processes)
            if !updatedInPlace {
                try router.start(processes: processes, outputUID: uid)
            }
            activeProcesses = processes
            activeDeviceUID = uid
            isRouting = true
            let names = Set(matched.map(\.appName)).sorted().joined(separator: ", ")
            status = "Routing \(names) to \(device.name)"
        } catch {
            stopRouting("Error: \(error)")
        }
    }

    // MARK: - Live "playing" indicator

    /// Core Audio doesn't reliably notify when another app starts or stops playing,
    /// so re-check once a second. Cheap, and the UI only updates when something changed.
    private func startPlayingTimer() {
        playingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.updateAppList(AudioProcesses.all())
        }
    }

    private func updateAppList(_ processes: [AudioProcess]) {
        var list = AudioProcesses.apps(from: processes)
        let present = Set(list.map(\.bundleID))
        for bundleID in selectedApps where !present.contains(bundleID) {
            list.append(AudioApp(bundleID: bundleID, name: savedNames[bundleID] ?? bundleID, path: nil, isPlaying: false))
        }
        // Selected first, then by name. Not by "playing", so rows don't jump while the menu is open.
        let sorted = list.sorted {
            let a = selectedApps.contains($0.bundleID), b = selectedApps.contains($1.bundleID)
            return a != b ? a : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        if sorted != apps { apps = sorted }
    }

    private func stopRouting(_ message: String) {
        router.stop()
        activeProcesses = []
        activeDeviceUID = nil
        isRouting = false
        status = message
    }
}
