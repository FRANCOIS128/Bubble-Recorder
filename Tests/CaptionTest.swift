import AVFoundation
import Speech

@main struct CaptionTest {
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let source = directory.appendingPathComponent("Caption source.mp4")
        try await fixture(source)
        let before = try Data(contentsOf: source)
        let timings = [1.5, 41.2, 41.8, 42.2, 83.6, 83.8, 84.2, 93.0]
        var windows = [Double]()
        let grouped = try await Captions.windowedRecognition(duration:93.5,progress:{ _ in }) { first, last in
            windows.append(first)
            return timings.enumerated().compactMap { i, time in
                guard first <= time && time < last else { return nil }
                return CaptionCue(start:time-first,end:time-first+0.4,text:"Word"+String(i)+".")
            }
        }
        precondition(windows == [0,41,83] && grouped.count == timings.count)
        for (i, cue) in grouped.enumerated() {
            precondition(abs(cue.start-timings[i]) < 0.001 && cue.text == "Word"+String(i)+".")
            if i > 0 { precondition(cue.start >= grouped[i-1].end) }
        }
        print("PASS 93.5s simulated English recognition boundaries, no missing or duplicated words")
        let words = [CaptionCue(start:0.4,end:0.62,text:"A"), CaptionCue(start:0.65,end:0.95,text:"sentence."),
                     CaptionCue(start:1.6,end:2.0,text:"Second"), CaptionCue(start:2,end:2.5,text:"sentence!")]
        var cues = Captions.group(words, duration:3)
        precondition(cues.count == 2 && cues[0].text == "A sentence." && cues[1].text == "Second sentence!")
        precondition(cues[0].end < cues[1].start && cues.last!.end <= 3)
        precondition(Captions.timecode(3599.9999) == "01:00:00,000")
        cues[0].text = "Edited English\ncaption"
        let first = try Captions.saveSRT(source:source, cues:cues)
        let second = try Captions.saveSRT(source:source, cues:cues)
        let srt = try String(contentsOf: first, encoding:.utf8)
        precondition(first != second && srt.hasPrefix("1\r\n00:00:00,400 --> ") && srt.contains("Edited English caption"))
        precondition(srt.contains("\r\n\r\n2\r\n00:00:01,600 --> "))
        print("PASS phrase segmentation, SRT timestamps, editing and file collisions")
        let pcm = try await Captions.samples(source:source, from:0.5, until:2.5)
        precondition(pcm.count == 32000 && pcm[1000...31000].contains { abs($0) > 0.10 })
        let preview = try await Captions.preview(source:source,cue:cues[0])
        precondition(preview.width == 640 && preview.height == 360)
        let cancelled = Task {
            try await Captions.burn(source:source,cues:cues) { _ in }
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            preconditionFailure("Cancelled export completed")
        } catch is CancellationError {}
        if SFSpeechRecognizer.authorizationStatus() != .authorized {
            do {
                _ = try await Captions.transcribe(source:source) { _ in }
                preconditionFailure("Speech recognition must require authorization")
            } catch {
                precondition(error.localizedDescription == Captions.permissionError.localizedDescription)
            }
            print("PASS blocked unauthorized speech without prompting")
        }
        let url = try await Captions.burn(source:source, cues:cues) { _ in }
        let compressed = try await aac(source)
        let exported = try await aac(url)
        precondition(!compressed.isEmpty && compressed == exported)
        print("PASS still preview, cancellation and identical compressed AAC payload",compressed.count,"bytes")
        let original = try Data(contentsOf:source)
        precondition(url != source && before == original)
        let asset = AVURLAsset(url:url)
        let duration = try await asset.load(.duration).seconds
        let track = try await asset.loadTracks(withMediaType:.video).first!
        let size = try await track.load(.naturalSize)
        let fps = try await track.load(.nominalFrameRate)
        let format = try await track.load(.formatDescriptions)[0]
        precondition(abs(duration-3)<0.05 && size == CGSize(width:640,height:360) && abs(fps-30)<0.01)
        precondition(CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264)
        let reader = try AVAssetReader(asset:asset)
        let out = AVAssetReaderTrackOutput(track:track,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        reader.add(out)
        precondition(reader.startReading())
        var count = 0
        while let sample = out.copyNextSampleBuffer(), let p = sample.imageBuffer {
            CVPixelBufferLockBaseAddress(p,.readOnly)
            defer { CVPixelBufferUnlockBaseAddress(p,.readOnly) }
            let bytes = CVPixelBufferGetBaseAddress(p)!.assumingMemoryBound(to:UInt8.self)
            var white = 0
            for y in 220..<360 {
                let row = bytes + y*CVPixelBufferGetBytesPerRow(p)
                for x in 0..<640 where row[x*4+2] > 210 && row[x*4+1] > 210 { white += 1 }
            }
            let time = sample.presentationTimeStamp.seconds
            let active = cues.contains { $0.start <= time && time < $0.end }
            precondition(active ? white > 70 : white == 0, "At \(time)s active \(active), glyph pixels \(white)")
            count += 1
        }
        precondition(count == 90 && reader.status == .completed)
        let audio = try await Captions.samples(source:url,from:0,until:3)
        for i in 0..<30 { precondition(audio[i*1600..<(i+1)*1600].contains { abs($0)>0.1 }) }
        print("PASS H.264, 640 × 360, 30 fps, all 90 decoded frames, caption visibility and 3 seconds of audio", url.path)
        if CommandLine.arguments.count > 2 {
            guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
                print("SKIP speech recognition, no existing authorization")
                return
            }
            let input = URL(fileURLWithPath:CommandLine.arguments[2])
            let result = try await Captions.transcribe(source:input) { _ in }
            precondition(!result.isEmpty)
            print("PASS on-device speech",result.count,"captions, last end",result.last!.end)
        }
    }

    static func aac(_ url: URL) async throws -> Data {
        let asset = AVURLAsset(url:url)
        let track = try await asset.loadTracks(withMediaType:.audio)[0]
        let reader = try AVAssetReader(asset:asset)
        let out = AVAssetReaderTrackOutput(track:track,outputSettings:nil)
        reader.add(out)
        var data = Data()
        precondition(reader.startReading())
        while let buffer = out.copyNextSampleBuffer() {
            guard let block = buffer.dataBuffer else { continue }
            let count = CMBlockBufferGetDataLength(block)
            var bytes = [UInt8](repeating:0,count:count)
            precondition(CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:count,destination:&bytes) == noErr)
            data.append(contentsOf:bytes)
        }
        precondition(reader.status == .completed)
        return data
    }

    static func fixture(_ source:URL) async throws {
        let writer = try AVAssetWriter(outputURL:source,fileType:.mp4)
        let video = AVAssetWriterInput(mediaType:.video, outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:640, AVVideoHeightKey:360,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey:false, AVVideoExpectedSourceFrameRateKey:30]])
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:video, sourcePixelBufferAttributes:nil)
        writer.add(video)
        let format = AVAudioFormat(standardFormatWithSampleRate:48000, channels:2)!
        let audio = AVAssetWriterInput(mediaType:.audio, outputSettings:[
            AVFormatIDKey:kAudioFormatMPEG4AAC, AVSampleRateKey:48000, AVNumberOfChannelsKey:2,
            AVEncoderBitRateKey:128000], sourceFormatHint:format.formatDescription)
        writer.add(audio)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime:.zero)
        let deadline = Date().addingTimeInterval(10)
        let videoJob = Task {
            var p: CVPixelBuffer?
            precondition(CVPixelBufferCreate(nil,640,360,kCVPixelFormatType_32BGRA,nil,&p)==0)
            let pixel = p!
            CVPixelBufferLockBaseAddress(pixel,[])
            CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to:UInt32.self)
                .initialize(repeating:0xff205ca3,count:CVPixelBufferGetBytesPerRow(pixel)*360/4)
            CVPixelBufferUnlockBaseAddress(pixel,[])
            for idx in 0..<90 {
                while !video.isReadyForMoreMediaData {
                    precondition(Date() < deadline, "Timeout waiting for video")
                    try await Task.sleep(nanoseconds:2_000_000)
                }
                precondition(adapter.append(pixel, withPresentationTime:CMTime(value:Int64(idx),timescale:30)))
            }
            video.markAsFinished()
        }
        let pcm = AVAudioPCMBuffer(pcmFormat:format, frameCapacity:1600)!
        pcm.frameLength=1600
        for idx in 0..<90 {
            let pts = CMTime(value:Int64(idx),timescale:30)
            for i in 0..<1600 {
                let v = 0.22*sin(Double(i+idx*1600)*2*Double.pi*440/48000)
                for c in 0..<2 { pcm.floatChannelData![c][i] = Float(v) }
            }
            var buffer:CMSampleBuffer?
            precondition(CMAudioSampleBufferCreateWithPacketDescriptions(allocator:nil, dataBuffer:nil,
                dataReady:false,makeDataReadyCallback:nil,refcon:nil,formatDescription:format.formatDescription,
                sampleCount:1600,presentationTimeStamp:pts,packetDescriptions:nil,sampleBufferOut:&buffer)==0)
            precondition(CMSampleBufferSetDataBufferFromAudioBufferList(buffer!,blockBufferAllocator:nil,
                blockBufferMemoryAllocator:nil,flags:0,bufferList:pcm.audioBufferList)==0)
            CMSampleBufferSetDataReady(buffer!)
            while !audio.isReadyForMoreMediaData {
                precondition(Date() < deadline, "Timeout waiting for audio")
                try await Task.sleep(nanoseconds:2_000_000)
            }
            precondition(audio.append(buffer!))
        }
        audio.markAsFinished()
        try await videoJob.value
        writer.endSession(atSourceTime:CMTime(value:3,timescale:1))
        await writer.finishWriting()
        precondition(writer.status == .completed)
    }
}
