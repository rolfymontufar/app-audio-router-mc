import AppKit
import ApplicationServices

/// Intercepts the keyboard volume keys (up, down, mute) so the app can decide where they go.
/// Needs the Accessibility permission. Events the handler doesn't take go to macOS as usual.
final class VolumeKeyInterceptor {
    enum Key { case up, down, mute }

    /// Return true to take the key (macOS won't see it), false to let macOS handle it.
    /// Called on key down (including auto-repeat) on the main thread.
    var handler: ((_ key: Key, _ fineStep: Bool) -> Bool)?
    var onActiveChange: ((Bool) -> Void)?

    private(set) var isActive = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retryTimer: Timer?
    /// Keys whose key-down we took, so we also take their key-up.
    private var takenKeys: Set<Int> = []

    /// Starts listening. If permission is missing, asks once (when `prompt`) and keeps retrying quietly.
    func start(prompt: Bool) {
        guard tap == nil else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options),
              let tap = CGEvent.tapCreate(
                  tap: .cgSessionEventTap,
                  place: .headInsertEventTap,
                  options: .defaultTap,
                  eventsOfInterest: CGEventMask(1 << Self.systemDefinedType),
                  callback: volumeKeyCallback,
                  userInfo: Unmanaged.passUnretained(self).toOpaque()
              )
        else {
            scheduleRetry()
            return
        }

        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.source = source
        CGEvent.tapEnable(tap: tap, enable: true)
        setActive(true)
    }

    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        takenKeys = []
        setActive(false)
    }

    private func scheduleRetry() {
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            self?.start(prompt: false)
        }
    }

    private func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        onActiveChange?(active)
    }

    // MARK: - Event handling

    /// NSEventTypeSystemDefined, which carries the media and volume keys.
    private static let systemDefinedType: UInt32 = 14
    /// NX_SUBTYPE_AUX_CONTROL_BUTTONS
    private static let auxControlButtons: Int16 = 8

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        guard type.rawValue == Self.systemDefinedType,
              let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == Self.auxControlButtons else { return pass }

        let data = nsEvent.data1
        let keyCode = (data & 0xFFFF_0000) >> 16
        let isDown = ((data & 0xFF00) >> 8) == 0xA

        let key: Key
        switch keyCode {
        case 0: key = .up      // NX_KEYTYPE_SOUND_UP
        case 1: key = .down    // NX_KEYTYPE_SOUND_DOWN
        case 7: key = .mute    // NX_KEYTYPE_MUTE
        default: return pass
        }

        if !isDown {
            return takenKeys.remove(keyCode) != nil ? nil : pass
        }
        let fineStep = nsEvent.modifierFlags.contains([.shift, .option])
        if handler?(key, fineStep) == true {
            takenKeys.insert(keyCode)
            return nil
        }
        return pass
    }
}

private func volumeKeyCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let interceptor = Unmanaged<VolumeKeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
    return interceptor.handle(type: type, event: event)
}
