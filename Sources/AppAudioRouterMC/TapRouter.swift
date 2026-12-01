import CoreAudio
import Foundation

/// One app to capture: its bundle ID and all of its audio processes.
struct AppTarget: Equatable {
    let bundleID: String
    let processes: [AudioObjectID]
}

/// Captures audio from a set of apps (muting them on their normal output) and plays it on
/// one output device, with a separate volume per app.
///
/// Pipeline: one process tap per app -> private aggregate device (taps as input, device as output)
/// -> IOProc mixes the taps with per-app gain into the output.
final class TapRouter {
    private struct Tap {
        let bundleID: String
        let id: AudioObjectID
        let description: CATapDescription
        var processes: [AudioObjectID]
    }

    /// Everything that makes up one running route. Kept together so a new route can be
    /// started before the old one is torn down (make-before-break).
    private struct Session {
        var taps: [Tap] = []
        var aggregateID = AudioObjectID.unknown
        var ioProcID: AudioDeviceIOProcID?
        var outputUID = ""

        func destroy() {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            if aggregateID != .unknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
            for tap in taps { AudioHardwareDestroyProcessTap(tap.id) }
        }
    }

    private let name: String
    private var session: Session?
    private let ioQueue: DispatchQueue
    private var appGains: [String: GainBox] = [:]
    private let masterGainBox = GainBox()

    init(name: String) {
        self.name = name
        ioQueue = DispatchQueue(label: "AppAudioRouterMC.\(name).io", qos: .userInteractive)
    }

    var isRunning: Bool { session != nil }

    /// Extra gain for the whole route, used when the device has no hardware volume.
    var masterGain: Float {
        get { masterGainBox.value }
        set { masterGainBox.value = min(max(newValue, 0), 1) }
    }

    func setGain(_ value: Float, for bundleID: String) {
        gainBox(for: bundleID).value = min(max(value, 0), 1)
    }

    private func gainBox(for bundleID: String) -> GainBox {
        if let box = appGains[bundleID] { return box }
        let box = GainBox()
        appGains[bundleID] = box
        return box
    }

    /// Makes the route capture exactly these apps and play them on this device.
    /// - Same apps and device: nothing happens, or only the changed taps are updated in place.
    /// - Otherwise: the new route is started before the old one is removed, so apps never
    ///   fall back to their normal output in between.
    func apply(_ targets: [AppTarget], outputUID: String) throws {
        guard !targets.isEmpty else { return stop() }

        if var current = session, current.outputUID == outputUID,
           current.taps.map(\.bundleID) == targets.map(\.bundleID) {
            var updated = true
            for (index, target) in targets.enumerated() where current.taps[index].processes != target.processes {
                guard update(current.taps[index], processes: target.processes) else { updated = false; break }
                current.taps[index].processes = target.processes
            }
            session = current
            if updated { return }
        }

        var new = Session(outputUID: outputUID)
        do {
            for target in targets { new.taps.append(try createTap(target)) }
            try createAggregate(&new)
            try startIO(&new)
        } catch {
            new.destroy()
            throw error
        }
        session?.destroy()
        session = new
    }

    func stop() {
        session?.destroy()
        session = nil
    }

    deinit { stop() }

    // MARK: - Setup

    private func createTap(_ target: AppTarget) throws -> Tap {
        let description = CATapDescription(stereoMixdownOfProcesses: target.processes)
        description.uuid = UUID()
        description.name = "AppAudioRouterMC \(name) \(target.bundleID)"
        description.isPrivate = true
        // Muted as soon as the tap exists, not only once audio flows through it. Otherwise,
        // while a new route is starting, apps briefly play on their normal output again.
        // Safe: taps are private, so they disappear with this app even if it crashes.
        description.muteBehavior = .muted

        var id = AudioObjectID.unknown
        try check(AudioHardwareCreateProcessTap(description, &id), "Create process tap")
        return Tap(bundleID: target.bundleID, id: id, description: description, processes: target.processes)
    }

    /// Changes which processes a tap captures, without rebuilding anything.
    private func update(_ tap: Tap, processes: [AudioObjectID]) -> Bool {
        tap.description.processes = processes
        var addr = CA.address(kAudioTapPropertyDescription)
        var value: CATapDescription = tap.description
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(tap.id, &addr, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
        }
        return status == noErr
    }

    private func createAggregate(_ session: inout Session) throws {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AppAudioRouterMC \(name)",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: session.outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: session.outputUID]
            ],
            kAudioAggregateDeviceTapListKey: session.taps.map {
                [
                    kAudioSubTapUIDKey: $0.description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ] as [String: Any]
            },
        ]

        var id = AudioObjectID.unknown
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id), "Create aggregate device")
        session.aggregateID = id
    }

    private func startIO(_ session: inout Session) throws {
        let tapChannels = try session.taps.map { tap in
            let format = try CA.read(tap.id, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
            return max(Int(format.mChannelsPerFrame), 1)
        }
        let gains = session.taps.map { gainBox(for: $0.bundleID) }
        let master = masterGainBox

        var procID: AudioDeviceIOProcID?
        try check(
            AudioDeviceCreateIOProcIDWithBlock(&procID, session.aggregateID, ioQueue) { _, input, _, output, _ in
                TapRouter.render(input: input, output: output, tapChannels: tapChannels, gains: gains, master: master)
            },
            "Create IOProc"
        )
        session.ioProcID = procID
        try check(AudioDeviceStart(session.aggregateID, procID), "Start audio")
    }

    // MARK: - Real-time mix

    /// Mixes the taps (float32) into the output buffers with per-app gain, mapping channels
    /// round-robin. Handles interleaved and non-interleaved layouts. No allocations.
    private static func render(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>,
        tapChannels: [Int],
        gains: [GainBox],
        master: GainBox
    ) {
        let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outBuffers = UnsafeMutableAudioBufferListPointer(output)

        for buffer in outBuffers {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }

        // Taps come after any input streams of the device itself, in tap-list order.
        var totalTapChannels = 0
        for channels in tapChannels { totalTapChannels += channels }
        var firstTapBuffer = inBuffers.count
        var channelsFound = 0
        while firstTapBuffer > 0 && channelsFound < totalTapChannels {
            firstTapBuffer -= 1
            channelsFound += Int(inBuffers[firstTapBuffer].mNumberChannels)
        }
        guard channelsFound == totalTapChannels else { return }

        let masterGain = master.value
        var tapStart = 0
        for tapIndex in 0..<tapChannels.count {
            let channels = tapChannels[tapIndex]
            let gain = gains[tapIndex].value * masterGain
            defer { tapStart += channels }
            guard gain > 0 else { continue }

            var outChannelBase = 0
            for outBuffer in outBuffers {
                let outChannels = Int(outBuffer.mNumberChannels)
                guard outChannels > 0, let outData = outBuffer.mData else { continue }
                let out = outData.assumingMemoryBound(to: Float.self)
                let outFrames = Int(outBuffer.mDataByteSize) / (MemoryLayout<Float>.size * outChannels)

                for c in 0..<outChannels {
                    // Find which input buffer and offset holds the source channel.
                    var source = tapStart + (outChannelBase + c) % channels
                    var bufferIndex = firstTapBuffer
                    while bufferIndex < inBuffers.count, source >= Int(inBuffers[bufferIndex].mNumberChannels) {
                        source -= Int(inBuffers[bufferIndex].mNumberChannels)
                        bufferIndex += 1
                    }
                    guard bufferIndex < inBuffers.count else { continue }
                    let inBuffer = inBuffers[bufferIndex]
                    let inChannels = Int(inBuffer.mNumberChannels)
                    guard inChannels > 0, let inData = inBuffer.mData else { continue }
                    let src = inData.assumingMemoryBound(to: Float.self)
                    let inFrames = Int(inBuffer.mDataByteSize) / (MemoryLayout<Float>.size * inChannels)

                    for frame in 0..<min(outFrames, inFrames) {
                        out[frame * outChannels + c] += src[frame * inChannels + source] * gain
                    }
                }
                outChannelBase += outChannels
            }
        }
    }
}

/// Shared between the main thread (writes) and the audio thread (reads). A single
/// aligned Float store/load is safe enough for a gain value.
final class GainBox: @unchecked Sendable {
    var value: Float = 1
}
