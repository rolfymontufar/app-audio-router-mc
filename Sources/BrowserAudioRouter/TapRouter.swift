import CoreAudio
import Foundation

/// Captures audio from a set of processes (muting them on their normal output)
/// and plays it on a chosen output device.
///
/// Pipeline: process tap -> private aggregate device (tap as input, speaker as output) -> IOProc copies input to output.
final class TapRouter {
    private var tapID = AudioObjectID.unknown
    private var aggregateID = AudioObjectID.unknown
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "BrowserAudioRouter.io", qos: .userInteractive)

    var isRunning: Bool { ioProcID != nil }

    /// Software gain (0...1), used only when the speaker has no settable hardware volume.
    private let gainBox = GainBox()
    var gain: Float {
        get { gainBox.value }
        set { gainBox.value = min(max(newValue, 0), 1) }
    }

    func start(processes: [AudioObjectID], outputUID: String) throws {
        stop()
        do {
            try createTap(processes: processes)
            try createAggregate(outputUID: outputUID)
            try startIO()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            self.ioProcID = nil
        }
        if aggregateID != .unknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = .unknown
        }
        if tapID != .unknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = .unknown
        }
    }

    deinit { stop() }

    // MARK: - Setup

    private var tapUID = ""

    private func createTap(processes: [AudioObjectID]) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "BrowserAudioRouter Tap"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var id = AudioObjectID.unknown
        try check(AudioHardwareCreateProcessTap(description, &id), "Create process tap")
        tapID = id
        tapUID = description.uuid.uuidString
    }

    private func createAggregate(outputUID: String) throws {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "BrowserAudioRouter",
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
        aggregateID = id
    }

    private func startIO() throws {
        let format = try CA.read(tapID, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
        let tapChannels = max(Int(format.mChannelsPerFrame), 1)

        let gainBox = self.gainBox
        var procID: AudioDeviceIOProcID?
        try check(
            AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue) { _, input, _, output, _ in
                TapRouter.render(input: input, output: output, tapChannels: tapChannels, gain: gainBox.value)
            },
            "Create IOProc"
        )
        ioProcID = procID
        try check(AudioDeviceStart(aggregateID, procID), "Start audio")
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
