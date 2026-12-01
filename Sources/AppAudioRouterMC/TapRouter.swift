import CoreAudio
import Foundation

/// Captures audio from a set of processes (muting them on their normal output)
/// and plays it on a chosen output device.
///
/// Pipeline: process tap -> private aggregate device (tap as input, speaker as output) -> IOProc copies input to output.
final class TapRouter {
    /// Everything that makes up one running route. Kept together so a new route can be
    /// started before the old one is torn down (make-before-break).
    private struct Session {
        var tapID = AudioObjectID.unknown
        var aggregateID = AudioObjectID.unknown
        var ioProcID: AudioDeviceIOProcID?
        var description: CATapDescription?
        var outputUID = ""

        func destroy() {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            if aggregateID != .unknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
            if tapID != .unknown { AudioHardwareDestroyProcessTap(tapID) }
        }
    }

    private var session: Session?
    private let ioQueue = DispatchQueue(label: "AppAudioRouterMC.io", qos: .userInteractive)

    var isRunning: Bool { session != nil }
    var outputUID: String? { session?.outputUID }

    /// Software gain (0...1), used only when the speaker has no settable hardware volume.
    private let gainBox = GainBox()
    var gain: Float {
        get { gainBox.value }
        set { gainBox.value = min(max(newValue, 0), 1) }
    }

    /// Starts routing. If already running, the new route is fully started before the old one
    /// is removed, so the apps never fall back to the Mac speakers in between.
    func start(processes: [AudioObjectID], outputUID: String) throws {
        var new = Session(outputUID: outputUID)
        do {
            try createTap(processes: processes, into: &new)
            try createAggregate(outputUID: outputUID, into: &new)
            try startIO(&new)
        } catch {
            new.destroy()
            throw error
        }
        session?.destroy()
        session = new
    }

    /// Changes which processes are captured without rebuilding anything (no gap, no blip).
    /// Returns false if the change could not be applied in place.
    func updateProcesses(_ processes: [AudioObjectID]) -> Bool {
        guard let session, let description = session.description else { return false }
        description.processes = processes
        var addr = CA.address(kAudioTapPropertyDescription)
        var value: CATapDescription = description
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(session.tapID, &addr, 0, nil,
                                       UInt32(MemoryLayout<CATapDescription>.size), $0)
        }
        return status == noErr
    }

    func stop() {
        session?.destroy()
        session = nil
    }

    deinit { stop() }

    // MARK: - Setup

    private func createTap(processes: [AudioObjectID], into session: inout Session) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "AppAudioRouterMC Tap"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var id = AudioObjectID.unknown
        try check(AudioHardwareCreateProcessTap(description, &id), "Create process tap")
        session.tapID = id
        session.description = description
    }

    private func createAggregate(outputUID: String, into session: inout Session) throws {
        let tapUID = session.description?.uuid.uuidString ?? ""
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AppAudioRouterMC",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]

        var id = AudioObjectID.unknown
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id), "Create aggregate device")
        session.aggregateID = id
    }

    private func startIO(_ session: inout Session) throws {
        let format = try CA.read(session.tapID, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
        let tapChannels = max(Int(format.mChannelsPerFrame), 1)

        let gainBox = self.gainBox
        var procID: AudioDeviceIOProcID?
        try check(
            AudioDeviceCreateIOProcIDWithBlock(&procID, session.aggregateID, ioQueue) { _, input, _, output, _ in
                TapRouter.render(input: input, output: output, tapChannels: tapChannels, gain: gainBox.value)
            },
            "Create IOProc"
        )
        session.ioProcID = procID
        try check(AudioDeviceStart(session.aggregateID, procID), "Start audio")
    }

    // MARK: - Real-time copy

    /// Copies tap audio (float32) into the output buffers, mapping channels round-robin.
    /// Handles interleaved and non-interleaved layouts on either side. No allocations.
    private static func render(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>,
        tapChannels: Int,
        gain: Float
    ) {
        let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outBuffers = UnsafeMutableAudioBufferListPointer(output)

        for buffer in outBuffers {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }

        // Taps come after any input streams of the speaker itself, so use the trailing buffers.
        var firstTapBuffer = inBuffers.count
        var channelsFound = 0
        while firstTapBuffer > 0 && channelsFound < tapChannels {
            firstTapBuffer -= 1
            channelsFound += Int(inBuffers[firstTapBuffer].mNumberChannels)
        }
        guard channelsFound > 0 else { return }

        var outChannelBase = 0
        for outBuffer in outBuffers {
            let outChannels = Int(outBuffer.mNumberChannels)
            guard outChannels > 0, let outData = outBuffer.mData else { continue }
            let out = outData.assumingMemoryBound(to: Float.self)
            let outFrames = Int(outBuffer.mDataByteSize) / (MemoryLayout<Float>.size * outChannels)

            for c in 0..<outChannels {
                // Find which input buffer and offset holds the source channel.
                var source = (outChannelBase + c) % channelsFound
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
                    out[frame * outChannels + c] = src[frame * inChannels + source] * gain
                }
            }
            outChannelBase += outChannels
        }
    }
}

/// Shared between the main thread (writes) and the audio thread (reads). A single
/// aligned Float store/load is safe enough for a gain value.
final class GainBox: @unchecked Sendable {
    var value: Float = 1
}
