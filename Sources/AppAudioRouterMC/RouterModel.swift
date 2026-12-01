import AppKit
import AudioToolbox
import Combine
import CoreAudio
import ServiceManagement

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
    /// Volume keys control the speaker while only the speaker is playing.
    @Published var volumeKeysFollowSpeaker: Bool {
        didSet {
            defaults.set(volumeKeysFollowSpeaker, forKey: "volumeKeysFollowSpeaker")
            volumeKeysFollowSpeaker ? volumeKeys.start(prompt: true) : volumeKeys.stop()
        }
    }
    /// Start the app when the user logs in.
    @Published var openAtLogin: Bool {
        didSet {
            guard openAtLogin != oldValue else { return }
            do {
                openAtLogin ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister()
            } catch {
                NSLog("AppAudioRouterMC: login item change failed: \(error)")
            }
            updateLoginItemStatus()
        }
    }
    /// True when macOS wants the user to approve the login item in System Settings.
    @Published private(set) var loginItemNeedsApproval = false
    /// False while the Accessibility permission is missing.
    @Published private(set) var volumeKeysAllowed = false

    @Published private(set) var devices: [OutputDevice] = []
    /// Apps known to Core Audio plus selected apps that aren't running.
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var status = "Starting…"
    @Published private(set) var isRouting = false
    @Published private(set) var speakerVolume: VolumeControl?
    @Published private(set) var macVolume: VolumeControl?
    /// Per-app volume (0...1) by bundle ID. Missing means 100%.
    @Published private(set) var appVolumes: [String: Float]
    /// Apps currently sent to the speaker.
    @Published private(set) var speakerAppIDs: Set<String> = []

    /// Selected apps -> Bluetooth speaker.
    private let speakerRouter = TapRouter(name: "Speaker")
    /// Other apps whose volume was lowered -> captured and replayed on the Mac output at that volume.
    private let macRouter = TapRouter(name: "Mac")
    private let defaults = UserDefaults.standard
    private let volumeKeys = VolumeKeyInterceptor()
    private let hud = VolumeHUD()
    private var pendingRefresh: DispatchWorkItem?
    /// Names of selected apps, so they can be listed while not running.
    private var savedNames: [String: String]
    private var playingTimer: Timer?
    /// When each app was last seen playing, to keep recent apps in the main list.
    private var lastPlayed: [String: Date] = [:]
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
        volumeKeysFollowSpeaker = defaults.object(forKey: "volumeKeysFollowSpeaker") as? Bool ?? true
        openAtLogin = SMAppService.mainApp.status != .notRegistered
        speakerRouter.masterGain = defaults.object(forKey: "softwareGain") as? Float ?? 1
        appVolumes = defaults.dictionary(forKey: "appVolumes") as? [String: Float] ?? [:]
        for (bundleID, value) in appVolumes {
            speakerRouter.setGain(value, for: bundleID)
            macRouter.setGain(value, for: bundleID)
        }

        listen(kAudioHardwarePropertyDevices)
        listen(kAudioHardwarePropertyProcessObjectList)
        listen(kAudioHardwarePropertyDefaultOutputDevice)

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.speakerRouter.stop()
            self?.macRouter.stop()
            self?.volumeKeys.stop()
        }

        refresh()
        startPlayingTimer()

        volumeKeys.onActiveChange = { [weak self] active in self?.volumeKeysAllowed = active }
        volumeKeys.handler = { [weak self] key, fineStep in
            self?.handleVolumeKey(key, fineStep: fineStep) ?? false
        }
        if volumeKeysFollowSpeaker { volumeKeys.start(prompt: true) }
        setUpLoginItem()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// On by default: register once on first launch; after that, the switch decides.
    private func setUpLoginItem() {
        if !defaults.bool(forKey: "didSetUpLoginItem") {
            defaults.set(true, forKey: "didSetUpLoginItem")
            openAtLogin = true
        }
        updateLoginItemStatus()
    }

    private func updateLoginItemStatus() {
        let status = SMAppService.mainApp.status
        loginItemNeedsApproval = status == .requiresApproval
        if status == .notRegistered || status == .notFound, openAtLogin { openAtLogin = false }
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Volume keys go to the speaker only when it's the only thing playing.
    /// If anything plays on the Mac, the Mac always wins (macOS handles the key as usual).
    private func handleVolumeKey(_ key: VolumeKeyInterceptor.Key, fineStep: Bool) -> Bool {
        guard volumeKeysFollowSpeaker, isRouting, let speaker = speakerVolume,
              !playingApps(onSpeaker: true).isEmpty,
              playingApps(onSpeaker: false).isEmpty else { return false }

        let step: Float = fineStep ? 1 / 64 : 1 / 16  // same steps as macOS
        switch key {
        case .up: setSpeakerVolume(min(speaker.value + step, 1))
        case .down: setSpeakerVolume(max(speaker.value - step, 0))
        case .mute:
            guard speaker.isHardware, AudioDevices.toggleMute(speaker.deviceID) else { return false }
        }
        let muted = speaker.isHardware && AudioDevices.isMuted(speaker.deviceID)
        hud.show(name: speaker.name, value: speakerVolume?.value ?? speaker.value, muted: muted)
        return true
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

    // MARK: - App list sections

    /// Selected apps and apps that played in the last 10 minutes.
    var mainApps: [AudioApp] { apps.filter(isRecent) }
    /// Everything else, folded under "More apps".
    var moreApps: [AudioApp] { apps.filter { !isRecent($0) } }

    private func isRecent(_ app: AudioApp) -> Bool {
        if selectedApps.contains(app.bundleID) || app.isPlaying { return true }
        guard let last = lastPlayed[app.bundleID] else { return false }
        return Date().timeIntervalSince(last) < 10 * 60
    }

    // MARK: - Per-app volume

    /// Apps playing right now on the speaker (onSpeaker true) or on the Mac (false).
    func playingApps(onSpeaker: Bool) -> [AudioApp] {
        apps.filter { $0.isPlaying && speakerAppIDs.contains($0.bundleID) == onSpeaker }
    }

    func volume(of app: AudioApp) -> Float { appVolumes[app.bundleID] ?? 1 }

    func setVolume(_ value: Float, of app: AudioApp) {
        appVolumes[app.bundleID] = value
        defaults.set(appVolumes, forKey: "appVolumes")
        speakerRouter.setGain(value, for: app.bundleID)
        macRouter.setGain(value, for: app.bundleID)
        // A Mac app is only captured once its volume is below 100%, so the route may change.
        scheduleRefresh()
    }

    // MARK: - Device volume

    /// Re-reads both volumes (they can also change via the volume keys or Control Center).
    func reloadVolumes() {
        if let uid = selectedDeviceUID, let device = devices.first(where: { $0.uid == uid }) {
            let hardware = AudioDevices.canSetVolume(device.id)
            let value = hardware ? (AudioDevices.volume(device.id) ?? 1) : speakerRouter.masterGain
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
            speakerRouter.masterGain = value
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

        let byApp = Dictionary(grouping: allProcesses, by: \.appBundleID)
        func targets(_ bundleIDs: [String]) -> [AppTarget] {
            bundleIDs.sorted().compactMap { bundleID in
                byApp[bundleID].map { AppTarget(bundleID: bundleID, processes: $0.map(\.id).sorted()) }
            }
        }

        // 1. Selected apps -> speaker. Done first, so an app moving from the Mac route
        //    to the speaker is never uncaptured in between.
        var speakerTargets: [AppTarget] = []
        let device = selectedDeviceUID.flatMap { uid in devices.first { $0.uid == uid } }
        if !enabled {
            status = "Off"
        } else if device == nil {
            status = "Speaker not connected"
        } else if selectedApps.isEmpty {
            status = "No app selected"
        } else {
            speakerTargets = targets(Array(selectedApps))
            if speakerTargets.isEmpty { status = "Selected apps aren't playing audio yet" }
        }
        do {
            try speakerRouter.apply(speakerTargets, outputUID: device?.uid ?? "")
            if let device, !speakerTargets.isEmpty {
                let names = speakerTargets.compactMap { byApp[$0.bundleID]?.first?.appName }.sorted()
                status = "Routing \(names.joined(separator: ", ")) to \(device.name)"
            }
        } catch {
            speakerRouter.stop()
            speakerTargets = []
            status = "Error: \(error)"
        }
        isRouting = speakerRouter.isRunning
        let onSpeaker = Set(speakerTargets.map(\.bundleID))
        if onSpeaker != speakerAppIDs { speakerAppIDs = onSpeaker }

        // 2. Other apps with a lowered volume -> replayed on the Mac output at that volume.
        let lowered = byApp.keys.filter { !onSpeaker.contains($0) && (appVolumes[$0] ?? 1) < 0.999 }
        let macID = AudioDevices.defaultOutputID()
        if macID != .unknown, let macUID = CA.readString(macID, kAudioDevicePropertyDeviceUID) {
            do {
                try macRouter.apply(targets(lowered), outputUID: macUID)
            } catch {
                macRouter.stop()
            }
        } else {
            macRouter.stop()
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
        let now = Date()
        for app in sorted where app.isPlaying { lastPlayed[app.bundleID] = now }
        if sorted != apps { apps = sorted }
    }
}
