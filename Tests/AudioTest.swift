// Standalone synthetic test. Build with Sources/AudioMixer.swift only.
import AVFoundation

#if !MOVIE_TEST
@main
#endif
struct AudioTest {
    static let lanes: [AVAudioFormat] = [
        AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!,
        AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 1, interleaved: true)!,
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: true)!
    ]

    // 10 ms, 0.2 peak. Microphone is mono 440 Hz, system is 660 / 880 Hz.
    static func signal(_ lane: Int, _ tick: Int) -> CMSampleBuffer {
        let format = lanes[lane]
        let count = Int(format.sampleRate / 100)
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(count))!
        pcm.frameLength = UInt32(count)
        for c in 0..<Int(format.channelCount) {
            let hz = lane > 0 ? 440.0 : c == 0 ? 660.0 : 880.0
            for i in 0..<count {
                let t = Double(tick * count + i) / format.sampleRate
                let v = 0.2 * sin(2 * Double.pi * hz * t)
                pcm.floatChannelData?[c][i] = Float(v)
                pcm.int16ChannelData?[c][i] = Int16(v * 32767)
            }
        }
        var sample: CMSampleBuffer?
        let pts = CMTime(value: Int64(tick), timescale: 100)
        let status = CMAudioSampleBufferCreateWithPacketDescriptions(allocator: nil,
            dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format.formatDescription, sampleCount: count,
            presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sample)
        precondition(status == noErr)
        let result = CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList)
        precondition(result == noErr)
        CMSampleBufferSetDataReady(sample!)
        return sample!
    }

    static func main() throws {
        let duration = max(10, Int(CommandLine.arguments.dropFirst().first ?? "") ?? 10)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Bubble-Audio-\(UUID().uuidString).mp4")
        let mixer = AudioMixer()
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.add(mixer.input)
        precondition(writer.startWriting(), String(describing: writer.error))
        writer.startSession(atSourceTime: .zero)
        let waves = (0..<3).map { lane in (0..<10).map { signal(lane, $0) } }
        for lane in 0..<3 {
            let level = AudioMixer.level(waves[lane][0])
            precondition(level > 0.65 && level < 0.80, "meter: \(level)")
        }
        func drain(_ seconds: Double) {
            let deadline = Date().addingTimeInterval(5)
            repeat {
                mixer.flush(through: seconds)
                precondition(mixer.failure == nil, mixer.failure ?? "unknown failure")
                if mixer.writtenSeconds >= seconds - 1.0 / 48000 { return }
                Thread.sleep(forTimeInterval: 0.002)
            } while deadline > Date()
            fatalError(String(describing: writer.error))
        }
        for tick in 0..<(duration * 100) {
            autoreleasepool {
                let t = Double(tick) / 100
                if !(100..<200).contains(tick) && !(300..<400).contains(tick) {
                    mixer.push(waves[tick < 500 ? 1 : 2][tick % 10], at: t, microphone: true)
                }
                if !(200..<400).contains(tick) {
                    mixer.push(waves[0][tick % 10], at: t, microphone: false)
                    if tick < 100 {
                        mixer.push(waves[0][tick % 10], at: t, microphone: false)
                    }
                }
                if tick % 5 == 0 { drain(t - 0.2) }
            }
        }
        drain(Double(duration))
        mixer.input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        precondition(done.wait(timeout: .now() + 10) == .success)
        precondition(writer.status == .completed, String(describing: writer.error))
        print(url.path)
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        print("AAC readback \(format), frames \(file.length), \(file.fileFormat)")
        precondition(format.sampleRate == 48000 && format.channelCount == 2)
        precondition(abs(Int(file.length) - duration * 48000) < 2048)
        // Measure amplitudes in the middle of each test region, after AAC decoding.
        for sec in [0,1,2,3,4,5,duration-1] {
            file.framePosition = Int64(sec * 48000 + 12000)
            let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24000)!
            try file.read(into: pcm)
            precondition(pcm.frameLength == 24000)
            for c in 0..<2 {
                for hz in [440,660,880] {
                    var x = 0.0, y = 0.0
                    for i in 0..<24000 {
                        let v = Double(pcm.floatChannelData![c][i])
                        let phase = 2 * Double.pi * Double(i * hz) / 48000
                        x += v * sin(phase)
                        y += v * cos(phase)
                    }
                    let amplitude = hypot(x,y) / 12000
                    let expected = hz == 440 ? (sec != 1 && sec != 3) : (sec != 2 && sec != 3 && hz == (c == 0 ? 660 : 880))
                    precondition(abs(amplitude - (expected ? 0.2 : 0)) < 0.02, "second \(sec), channel \(c), \(hz) Hz: \(amplitude)")
                }
            }
        }
        print("PASS \(duration)s synthetic mix, silence, meter, format change, lane overlap and ring reuse")
    }
}
