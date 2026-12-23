import AVFoundation

/// Synthetic mono microphone and stereo digital playback. No device access.
@main
struct VoiceEnhancerTest {
    static let rate = 48_000
    static let duration = 13
    static let delay = 3_749 // 78.1 ms, deliberately between downsampled positions

    static func packet(_ samples: [Float]) -> CMSampleBuffer {
        let format = AVAudioFormat(commonFormat:.pcmFormatFloat32, sampleRate:48_000,
                                   channels:2, interleaved:true)!
        let pcm = AVAudioPCMBuffer(pcmFormat:format, frameCapacity:UInt32(samples.count / 2))!
        pcm.frameLength = pcm.frameCapacity
        pcm.floatChannelData![0].update(from:samples, count:samples.count)
        var sample: CMSampleBuffer?
        precondition(CMAudioSampleBufferCreateWithPacketDescriptions(allocator:nil,
            dataBuffer:nil, dataReady:false, makeDataReadyCallback:nil, refcon:nil,
            formatDescription:format.formatDescription, sampleCount:Int(pcm.frameLength),
            presentationTimeStamp:.zero, packetDescriptions:nil, sampleBufferOut:&sample) == noErr)
        precondition(CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator:nil,
            blockBufferMemoryAllocator:nil, flags:0, bufferList:pcm.audioBufferList) == noErr)
        CMSampleBufferSetDataReady(sample!)
        return sample!
    }

    static func render(mic: [Float], system: [Float], enhanced: Bool) throws -> [Float] {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceTest-\(UUID().uuidString).mp4")
        let mixer = AudioMixer(enhanceVoice:enhanced)
        let writer = try AVAssetWriter(outputURL:url, fileType:.mp4)
        writer.add(mixer.input)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime:.zero)
        func drain(_ t: Double) {
            let limit = Date().addingTimeInterval(4)
            while mixer.writtenSeconds + 1.0/48000 < t {
                mixer.flush(through:t)
                precondition(mixer.failure == nil && Date() < limit)
                if !mixer.input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval:0.001) }
            }
        }
        for tick in 0..<(duration*100) {
            autoreleasepool {
                let time = Double(tick) / 100
                let p = tick * 480
                if tick == 1_100 { mixer.markDiscontinuity(at:time) }
                if !(900..<1100).contains(tick) {
                    mixer.push(packet(mic[p..<(p+480)].flatMap { [$0, $0] }), at:time, microphone:true)
                }
                if (600..<1000).contains(tick) {
                    mixer.push(packet(system[p..<(p+480)].flatMap { [1.2 * $0, 0.8 * $0] }),
                               at:time, microphone:false)
                }
                if tick % 4 == 0 { drain(time - 0.213) }
            }
        }
        drain(Double(duration))
        mixer.input.markAsFinished()
        let done = DispatchSemaphore(value:0)
        writer.finishWriting { done.signal() }
        precondition(done.wait(timeout:.now()+10) == .success && writer.status == .completed)
        let file = try AVAudioFile(forReading:url)
        precondition(file.length == rate * duration && file.processingFormat.channelCount == 2)
        let pcm = AVAudioPCMBuffer(pcmFormat:file.processingFormat, frameCapacity:UInt32(file.length))!
        try file.read(into:pcm)
        return Array(UnsafeBufferPointer(start:pcm.floatChannelData![0], count:Int(pcm.frameLength)))
    }

    static func main() throws {
        var seed: UInt32 = 173
        func white() -> Float {
            seed = seed &* 1664525 &+ 1013904223
            return Float(seed)/Float(UInt32.max)*2-1
        }
        var mic = [Float](repeating:0, count:rate * duration)
        var system = mic
        var low: Float = 0
        for i in mic.indices {
            let t = Double(i) / Double(rate)
            let speech = Float(sin(t * 314 * .pi) + 0.35 * sin(t * 942 * .pi))
            switch t {
            case 0..<1: mic[i] = white() * 0.004 + 0.006 * Float(sin(t * 100 * .pi))
            case 1..<3: mic[i] = 0.035 * speech
            case 3..<5: mic[i] = 0.38 * speech
            case 5..<6: mic[i] = 0.035 * speech * Float(exp(-(t-5) * 6))
            case 6..<10:
                low += (white() - low) * 0.17
                system[i] = 0.30 * low
                mic[i] = 0.37 * system[i-delay] + 0.003 * white()
            case 11..<13: mic[i] = 0.11 * speech
            default: break
            }
        }
        let dry = try render(mic:mic, system:system, enhanced:false)
        let wet = try render(mic:mic, system:system, enhanced:true)
        // Independent speech overlaps speaker playback. The simulated acoustic
        // path disappears abruptly halfway through an analysis period, like
        // switching to headphones while screen audio is still being recorded.
        let processor = VoiceEnhancer()
        let unplug = 2 * rate + 960
        var direct = [Float]()
        for i in 0..<(3 * rate) {
            let t = Double(i) / Double(rate)
            let nearVoice: Float = i >= rate && i < unplug ? 0.055 * Float(sin(t * 314 * .pi)) : 0
            let reference = system[6 * rate + i]
            let speaker: Float = i < unplug ? 0.37 * system[6 * rate + i - delay] : 0
            let input = nearVoice + speaker + 0.001 * white()
            let pair = processor.process(left: input, right: input, reference: reference)
            precondition(pair.0 == pair.1 && pair.0.isFinite, "linked stereo")
            direct.append(pair.0)
        }
        var sine = 0.0, cosine = 0.0
        for i in rate..<(2 * rate) {
            let phase = Double(i) * 314 * .pi / Double(rate)
            sine += Double(direct[i]) * sin(phase)
            cosine += Double(direct[i]) * cos(phase)
        }
        let retained = 2 * hypot(sine, cosine) / Double(rate)
        func rms(_ signal: [Float], _ start: Double, _ end: Double) -> Double {
            let span = Int(start * Double(rate))..<Int(end * Double(rate))
            return sqrt(span.reduce(0.0) { $0 + Double(signal[$1]*signal[$1]) } / Double(span.count))
        }
        func balance(_ signal: [Float]) -> Double {
            20*log10(rms(signal,4.1,4.9) / rms(signal,2.1,2.9))
        }
        func projection(_ signal: [Float], _ shift: Int) -> Double {
            let span = (rate*8)..<(rate*9)
            var energy = 0.0
            var dot = 0.0
            for i in span {
                let v = Double(system[i-shift])
                dot += v * Double(signal[i])
                energy += v*v
            }
            return dot / energy
        }
        func change(_ start: Double, _ end: Double) -> Double {
            20*log10(rms(wet,start,end) / rms(dry,start,end))
        }
        let echo = 20*log10(abs(projection(wet,delay) / projection(dry,delay)))
        print("AAC frames \(wet.count), noise change \(change(0.4,0.9)) dB, tail \(change(5.12,5.36)) dB")
        print("Quiet / loud gap \(balance(dry)) -> \(balance(wet)) dB")
        print("Echo change \(echo) dB, direct system \(projection(dry,0)) -> \(projection(wet,0))")
        print("Near voice amplitude 0.055 -> \(retained), headphone switch RMS \(rms(direct,2.04,2.095))")
        fflush(stdout)
        precondition(retained > 0.04, "near-end voice missing during playback")
        precondition(rms(direct,2.04,2.095) < 0.002, "stale playback injected")
        precondition(change(0.4,0.9) < -8 && change(5.12,5.36) < -4, "noise / reflected tail")
        precondition(balance(dry) > 18 && abs(balance(wet)) < 10 && change(2.1,2.9) > 3, "voice leveling")
        precondition(abs(projection(dry,delay)) > 0.25 && echo < -10, "speaker echo")
        precondition(abs(projection(dry,0) - projection(wet,0)) < 0.04, "system audio changed")
        precondition(abs(change(9.2,9.8)) < 0.15 && rms(wet,10.1,10.9) < 0.0001, "mute leaked")
        precondition((0.04...0.2).contains(rms(wet,11.7,12.9)) && wet.allSatisfy { $0.isFinite })
        print("PASS AAC noise, level, tail, playback bleed, mute, continuity and interval length")
    }
}
