import AVFoundation
import Accelerate

/// One queue owns the mixer. All incoming sample times are relative to the
/// same recording epoch as the video, with paused intervals subtracted.
final class AudioMixer {
    private static let rate = 48_000
    private static let capacity = rate * 6
    private static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                               sampleRate: Double(rate),
                                               channels: 2, interleaved: true)!
    private let voice = Lane()
    private let system = Lane()
    private var cursor = 0
    private var enhancer: VoiceEnhancer?
    private var cuts = [Int]()
    private(set) var failure: String?
    var writtenSeconds: Double { Double(cursor) / Double(Self.rate) }

    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVNumberOfChannelsKey: 2,
        AVSampleRateKey: rate,
        AVEncoderBitRateKey: 192_000
    ], sourceFormatHint: format.formatDescription)

    init(enhanceVoice: Bool = false) {
        enhancer = enhanceVoice ? VoiceEnhancer() : nil
        input.expectsMediaDataInRealTime = true
    }

    // The mixer renders behind the live clock. Reset exactly at the splice
    // so speech and echo estimates don't span a pause.
    func markDiscontinuity(at seconds: Double) {
        guard enhancer != nil, seconds.isFinite else { return }
        let cut = max(cursor, Int((seconds * Double(Self.rate)).rounded()))
        if cuts.last != cut { cuts.append(cut) }
    }

    /// Each source has its own bounded ring. Writing by timestamp means an
    /// overlapping packet replaces audio on its own lane instead of doubling it.
    private final class Lane {
        var samples = [Float](repeating: 0, count: capacity * 2)
        var converter: AVAudioConverter?
        var end: Int?

        func convert(_ pcm: AVAudioPCMBuffer, start: Int) -> AVAudioPCMBuffer? {
            if converter?.inputFormat != pcm.format {
                converter = AVAudioConverter(from: pcm.format, to: format)
                converter?.primeMethod = .none
                if pcm.format.channelCount == 1 {
                    converter?.channelMap = [0, 0]
                } else if pcm.format.channelCount > 2 {
                    converter?.downmix = true
                }
                end = nil
            }
            guard let converter else { return nil }
            if let end, abs(start - end) > 48 {
                // Discard the resampling filter history across discontinuities.
                converter.reset()
            }
            let count = ceil(Double(pcm.frameLength) * format.sampleRate / pcm.format.sampleRate)
            guard let result = AVAudioPCMBuffer(pcmFormat: format,
                                                 frameCapacity: AVAudioFrameCount(count) + 128)
            else { return nil }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: result, error: &error) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return pcm
            }
            return status == .error ? nil : result
        }

        func store(_ pcm: AVAudioPCMBuffer, at start: Int, cursor: Int) {
            let count = Int(pcm.frameLength)
            guard count > 0, let stereo = pcm.floatChannelData?[0] else { return }
            let delta = start - (end ?? start)
            // Smooth tiny hardware-clock differences by stretching or shortening
            // one buffer. Larger gaps (mute, disconnect) remain silent.
            let adjust = abs(delta) <= min(24, count / 8) ? delta : 0
            let length = count + adjust
            let first = max(0, cursor - (start - adjust))
            guard first < length else { return }
            for i in first..<length {
                let dst = (start - adjust + i) % capacity * 2
                if adjust == 0 {
                    samples[dst] = stereo[2 * i]
                    samples[dst + 1] = stereo[2 * i + 1]
                } else {
                    let x = Double(i) * Double(count - 1) / Double(length - 1)
                    let a = Int(x)
                    let b = min(a + 1, count - 1)
                    let mix = Float(x - Double(a))
                    for c in 0...1 {
                        samples[dst + c] = stereo[2 * a + c] * (1 - mix) + stereo[2 * b + c] * mix
                    }
                }
            }
            end = start + count
        }
    }

    private static func unpack(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard sample.isValid, sample.dataReadiness == .ready, sample.numSamples > 0,
              let desc = sample.formatDescription,
              CMFormatDescriptionGetMediaSubType(desc) == kAudioFormatLinearPCM else { return nil }
        let f = AVAudioFormat(cmAudioFormatDescription: desc)
        guard f.sampleRate > 0, f.channelCount > 0,
              let pcm = AVAudioPCMBuffer(pcmFormat: f,
                                         frameCapacity: AVAudioFrameCount(sample.numSamples))
        else { return nil }
        pcm.frameLength = pcm.frameCapacity
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0,
            frameCount: Int32(sample.numSamples), into: pcm.mutableAudioBufferList)
        return status == noErr ? pcm : nil
    }

    /// Voice meter with a -60 dBFS noise floor. Does not retain any audio.
    static func level(_ sample: CMSampleBuffer) -> Float {
        guard let pcm = unpack(sample) else { return 0 }
        let count = Int(pcm.frameLength)
        var peakRMS: Float = 0
        for c in 0..<Int(pcm.format.channelCount) {
            var rms: Float = 0
            if let data = pcm.floatChannelData {
                vDSP_rmsqv(data[c], pcm.stride, &rms, vDSP_Length(count))
            } else {
                var energy = 0.0
                for i in 0..<count {
                    let j = i * pcm.stride
                    let v: Double
                    if let data = pcm.int16ChannelData {
                        v = Double(data[c][j]) / 32768
                    } else if let data = pcm.int32ChannelData {
                        v = Double(data[c][j]) / 2147483648
                    } else { continue }
                    energy += v * v
                }
                rms = Float(sqrt(energy / Double(count)))
            }
            peakRMS = max(peakRMS, rms)
        }
        return min(1, max(0, 1 + log10(max(0.001, peakRMS)) / 3))
    }

    func push(_ sample: CMSampleBuffer, at seconds: Double, microphone: Bool) {
        guard failure == nil, seconds.isFinite, sample.numSamples > 0 else { return }
        let start = Int((seconds * Double(Self.rate)).rounded())
        let lane = microphone ? voice : system
        guard let source = Self.unpack(sample),
              let converted = lane.convert(source, start: start) else {
            failure = microphone ? L("Could not convert microphone audio.", "无法转换麦克风的音频格式。")
                                 : L("Could not convert system audio.", "无法转换系统声音的音频格式。")
            return
        }
        guard start + Int(converted.frameLength) <= cursor + Self.capacity else {
            failure = L("The audio writer fell more than six seconds behind the capture clock.",
                        "音频写入比采集进度落后了 6 秒以上。")
            return
        }
        lane.store(converted, at: start, cursor: cursor)
    }

    /// Leave a short safety margin while recording to accommodate independently
    /// delivered audio callbacks. At stop, drain through the exact video duration.
    func flush(through seconds: Double) {
        guard failure == nil, seconds.isFinite, seconds > 0 else { return }
        let until = Int((seconds * Double(Self.rate)).rounded())
        while cursor < until, input.isReadyForMoreMediaData {
            let frames = min(2048, until - cursor)
            guard let buffer = mixedBuffer(frames: frames), input.append(buffer) else {
                failure = L("Could not write the audio track.", "无法写入音轨。")
                return
            }
            cursor += frames
        }
    }

    private func mixedBuffer(frames: Int) -> CMSampleBuffer? {
        let bytes = frames * 2 * MemoryLayout<Float>.stride
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil,
            blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
            dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block) == noErr, let block else { return nil }
        var raw: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
            totalLengthOut: nil, dataPointerOut: &raw) == noErr, let raw else { return nil }
        let data = UnsafeMutableRawPointer(raw).assumingMemoryBound(to: Float.self)
        if var processor = enhancer {
            for i in 0..<frames {
                if let cut = cuts.first, cursor + i >= cut {
                    processor = VoiceEnhancer()
                    enhancer = processor
                    cuts.removeFirst()
                }
                let offset = (cursor + i) % Self.capacity * 2
                let enhanced = processor.process(left: voice.samples[offset], right: voice.samples[offset + 1],
                                                  reference: (system.samples[offset] + system.samples[offset + 1]) * 0.5)
                voice.samples[offset] = enhanced.0
                voice.samples[offset + 1] = enhanced.1
            }
        }
        for i in 0..<(frames * 2) {
            let offset = (cursor * 2 + i) % (Self.capacity * 2)
            let v = voice.samples[offset] + system.samples[offset]
            // Soft knee preserves speech dynamics and limits coincident peaks.
            let a = abs(v)
            data[i] = a <= 0.85 ? v : copysignf(1 - 0.0225 / (a - 0.70), v)
            voice.samples[offset] = 0
            system.samples[offset] = 0
        }
        var sample: CMSampleBuffer?
        let pts = CMTime(value: CMTimeValue(cursor), timescale: CMTimeScale(Self.rate))
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil,
            dataBuffer: block, formatDescription: Self.format.formatDescription, sampleCount: frames,
            presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sample) == noErr
        else { return nil }
        return sample
    }
}
