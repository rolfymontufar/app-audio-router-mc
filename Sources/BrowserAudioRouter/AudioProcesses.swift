import CoreAudio
import Darwin

enum Browser: String, CaseIterable, Identifiable {
    case brave
    case chrome

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .brave: "Brave"
        case .chrome: "Chrome"
        }
    }

    /// Matches the main app and its helpers (e.g. com.brave.Browser.helper).
    var bundlePrefix: String {
        switch self {
        case .brave: "com.brave.Browser"
        case .chrome: "com.google.Chrome"
        }
    }

    /// Fallback when a helper process reports no bundle ID.
    var appPathFragment: String {
        switch self {
        case .brave: "/Brave Browser"
        case .chrome: "/Google Chrome"
        }
    }
}

struct AudioProcess {
    let id: AudioObjectID
    let pid: pid_t
    let bundleID: String
}

enum AudioProcesses {
    /// Core Audio process objects that belong to any of the given browsers.
    /// Chromium plays sound from helper processes, so we match all of them.
    static func matching(_ browsers: Set<Browser>) -> [AudioProcess] {
        guard !browsers.isEmpty else { return [] }
        let ids = (try? CA.readIDs(.system, kAudioHardwarePropertyProcessObjectList)) ?? []
        return ids.compactMap { id in
            let pid: pid_t = (try? CA.read(id, kAudioProcessPropertyPID, initial: pid_t(-1))) ?? -1
            let bundleID = CA.readString(id, kAudioProcessPropertyBundleID) ?? ""
            let path = executablePath(pid) ?? ""
            let matches = browsers.contains { browser in
                bundleID.hasPrefix(browser.bundlePrefix) || path.contains(browser.appPathFragment)
            }
            return matches ? AudioProcess(id: id, pid: pid, bundleID: bundleID) : nil
        }
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }
}
