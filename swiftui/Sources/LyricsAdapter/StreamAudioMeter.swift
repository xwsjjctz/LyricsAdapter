// SPDX-License-Identifier: GPL-3.0-only
import Accelerate
import AVFoundation
import Darwin
import MediaToolbox
import Synchronization

/// Inspect the decoder's PCM in place. Only the two atomic values cross from
/// the audio callback to the player. No audio buffers outlive the callback.
final class StreamAudioMeter {
    private let meanSquare = Atomic<Float>(0)
    private let updated = Atomic<UInt64>(0)
    private var format = AudioStreamBasicDescription()

    var level: Double {
        let stamp = updated.load(ordering: .acquiring)
        guard stamp != 0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- stamp < 200_000_000 else { return 0 }
        let power = meanSquare.load(ordering: .relaxed)
        // dBFS = 10 * log10(mean square). Match the local player's 10^(dBFS / 32).
        return power.isFinite && power > 0 ? min(1, pow(Double(power), 10.0 / 32)) : 0
    }

    func reset() {
        updated.store(0, ordering: .releasing)
    }

    @MainActor func attach(to item: AVPlayerItem) {
        // The ready item already has its tracks. Do not start another load,
        // replace an existing mix, or delay playback if no tap is available.
        guard item.audioMix == nil,
              let track = item.tracks.first(where: { $0.isEnabled && $0.assetTrack?.mediaType == .audio })?.assetTrack,
              let tap = makeTap() else { return }
        let input = AVMutableAudioMixInputParameters(track: track)
        input.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [input]
        item.audioMix = mix
    }

    private func makeTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(self).toOpaque(),
            init: { _, info, storage in
                // The tap may finish draining after the player has switched songs.
                if let info { storage.pointee = Unmanaged<StreamAudioMeter>.fromOpaque(info).retain().toOpaque() }
            },
            finalize: { tap in
                Unmanaged<StreamAudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, description in
                StreamAudioMeter.storage(tap).format = description.pointee
            },
            unprepare: { tap in StreamAudioMeter.storage(tap).reset() },
            process: { tap, count, _, audio, frames, flags in
                // Forward the decoder's buffer pointers, actual frame count and
                // stream flags even when the PCM format cannot be metered.
                let meter = StreamAudioMeter.storage(tap)
                guard MTAudioProcessingTapGetSourceAudio(tap, count, audio, flags, nil, frames) == noErr else {
                    frames.pointee = 0
                    meter.reset()
                    return
                }
                meter.measure(audio, frames: frames.pointee)
            }
        )
        let flags = kMTAudioProcessingTapCreationFlag_PreEffects
        // The macOS 26 SDK imports the retained output parameter directly.
        #if compiler(>=6.2)
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(nil, &callbacks, flags, &tap) == noErr else { return nil }
        return tap
        #else
        var tap: Unmanaged<MTAudioProcessingTap>?
        guard MTAudioProcessingTapCreate(nil, &callbacks, flags, &tap) == noErr else { return nil }
        return tap?.takeRetainedValue()
        #endif
    }

    private static func storage(_ tap: MTAudioProcessingTap) -> StreamAudioMeter {
        Unmanaged<StreamAudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    private func measure(_ audio: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let flags = format.mFormatFlags
        let floatPCM = flags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
        let intPCM = flags & kAudioFormatFlagIsSignedInteger != 0 && format.mBitsPerChannel == 16
        guard frames > 0, format.mFormatID == kAudioFormatLinearPCM,
              flags & kAudioFormatFlagIsBigEndian == 0, format.mBytesPerFrame > 0,
              floatPCM || intPCM else { reset(); return }

        // Match the local meter even when only the right channel is audible.
        // Planar PCM has a separate buffer per channel, interleaved PCM a stride.
        var power: Float = 0
        for buffer in UnsafeMutableAudioBufferListPointer(audio) {
            let count = min(frames, Int(buffer.mDataByteSize / format.mBytesPerFrame))
            let channels = Int(buffer.mNumberChannels)
            guard let data = buffer.mData, count > 0, channels > 0,
                  Int(format.mBytesPerFrame) * 8 == channels * Int(format.mBitsPerChannel) else { continue }
            for channel in 0..<channels {
                var square: Float = 0
                if floatPCM {
                    let samples = data.assumingMemoryBound(to: Float.self).advanced(by: channel)
                    vDSP_measqv(samples, channels, &square, vDSP_Length(count))
                } else {
                    let samples = data.assumingMemoryBound(to: Int16.self).advanced(by: channel)
                    for i in 0..<count {
                        let value = Float(samples[i * channels]) / 32768
                        square += value * value
                    }
                    square /= Float(count)
                }
                power = max(power, square)
            }
        }
        meanSquare.store(power, ordering: .relaxed)
        updated.store(clock_gettime_nsec_np(CLOCK_UPTIME_RAW), ordering: .releasing)
    }
}
