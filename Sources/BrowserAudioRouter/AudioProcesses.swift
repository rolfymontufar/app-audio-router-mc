import AppKit
import CoreAudio
import Darwin

/// An app the user can route, made of one or more audio processes
/// (browsers, Spotify, Slack and other Electron/Chromium apps play from helper processes).
struct AudioApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    let path: String?
    var isPlaying: Bool

    var id: String { bundleID }
}

struct AudioProcess {
    let id: AudioObjectID
    let appBundleID: String
    let appName: String
    let appPath: String?
    let isPlaying: Bool
}

enum AudioProcesses {
    /// Safari and other WebKit apps play through a shared system process outside any .app.
    static let webKitBundleID = "com.apple.Safari"

    /// All Core Audio processes that belong to a user-facing app, excluding this app.
    static func all() -> [AudioProcess] {
        let ids = (try? CA.readIDs(.system, kAudioHardwarePropertyProcessObjectList)) ?? []
        let ownBundleID = Bundle.main.bundleIdentifier
        return ids.compactMap { id in
            let pid: pid_t = (try? CA.read(id, kAudioProcessPropertyPID, initial: pid_t(-1))) ?? -1
            guard pid > 0, pid != getpid() else { return nil }
            let processBundleID = CA.readString(id, kAudioProcessPropertyBundleID) ?? ""
            let running: UInt32 = (try? CA.read(id, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0

            guard let owner = owningApp(pid: pid, processBundleID: processBundleID),
                  owner.bundleID != ownBundleID else { return nil }
            return AudioProcess(id: id, appBundleID: owner.bundleID, appName: owner.name,
                                appPath: owner.path, isPlaying: running != 0)
        }
    }

    /// Groups processes into apps, sorted by name.
    static func apps(from processes: [AudioProcess]) -> [AudioApp] {
        var apps: [String: AudioApp] = [:]
        for process in processes {
            var app = apps[process.appBundleID]
                ?? AudioApp(bundleID: process.appBundleID, name: process.appName, path: process.appPath, isPlaying: false)
            app.isPlaying = app.isPlaying || process.isPlaying
            apps[process.appBundleID] = app
        }
        return apps.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Ownership

    private struct Owner {
        let bundleID: String
        let name: String
        let path: String?
    }

    private static var ownerCache: [String: Owner?] = [:]

    /// The app a process belongs to, but only for apps with a Dock icon, which hides
    /// background system parts like Control Center, Siri or PowerChime (the charger sound).
    private static func owningApp(pid: pid_t, processBundleID: String) -> Owner? {
        guard let owner = bundleOwner(pid: pid, processBundleID: processBundleID),
              isRegularApp(owner.bundleID) else { return nil }
        return owner
    }

    private static func isRegularApp(_ bundleID: String) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.activationPolicy == .regular }
    }

    /// The outermost .app containing the process executable, so helper processes
    /// (e.g. ".../Brave Browser.app/Contents/Frameworks/.../Brave Browser Helper.app/...") map to their parent app.
    private static func bundleOwner(pid: pid_t, processBundleID: String) -> Owner? {
        if processBundleID.hasPrefix("com.apple.WebKit") {
            // Shared by Safari and other WebKit apps; shown as Safari while Safari is open.
            return Owner(bundleID: webKitBundleID, name: "Safari", path: "/Applications/Safari.app")
        }
        guard let executable = executablePath(pid), let range = executable.range(of: ".app/") else { return nil }
        let appPath = String(executable[..<range.lowerBound]) + ".app"

        if let cached = ownerCache[appPath] { return cached }
        let owner: Owner? = Bundle(path: appPath)?.bundleIdentifier.map { bundleID in
            let name = (FileManager.default.displayName(atPath: appPath) as NSString).deletingPathExtension
            return Owner(bundleID: bundleID, name: name, path: appPath)
        }
        ownerCache[appPath] = owner
        return owner
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }
}
