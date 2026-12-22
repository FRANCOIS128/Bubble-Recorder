import AVFoundation

@main struct RetakeTest {
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let size = MovieSize(points: CGSize(width: 640, height: 360), pixels: CGSize(width: 640, height: 360), native: true)
        let frames = Frames()
        let colors: [CVPixelBuffer] = [0xff1024dc, 0xffef1b0a, 0xff1ad811].map { color in
            var p: CVPixelBuffer?
            let options = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String:Any]]
            precondition(CVPixelBufferCreate(nil,640,360,kCVPixelFormatType_32BGRA,options as CFDictionary,&p) == 0)
            let pixel = p!
            CVPixelBufferLockBaseAddress(pixel, [])
            CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to: UInt32.self)
                .initialize(repeating: UInt32(color), count: CVPixelBufferGetBytesPerRow(pixel)*360/4)
            CVPixelBufferUnlockBaseAddress(pixel, [])
            return pixel
        }
        frames.set(screen:colors[0])
        let r = try Recorder(directory:directory,size:size,frames:frames,audio:true)
        let tone = (0..<10).map { AudioTest.signal(2, $0) }
        let epoch = try r.start(muted:false)
        // Blue / voice, five seconds of red / silence, green / voice, with a pause.
        for tick in 0..<750 {
            let pause: Double = tick < 620 ? 0 : 0.5
            let time = epoch + Double(tick)/100 + pause
            if tick == 620 { r.togglePause(at:time-pause) }
            let delay = time - hostSeconds()
            if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay*1e9)) }
            if tick == 620 { r.togglePause(at:time) }
            frames.set(screen:colors[tick < 120 ? 0 : tick < 620 ? 1 : 2])
            if tick < 120 || tick >= 620 { r.audio(tone[tick%10],host:time,microphone:true) }
        }
        let source: URL = try await withCheckedThrowingContinuation { cont in
            r.finish(at:epoch+8,keepSource:true) { cont.resume(with:$0) }
        }
        var plan = RetakeTimeline()
        plan.rewind(seconds:5,at:6.2)
        let result = try await RetakeExporter.finish(source:source, final:r.paths.final, timeline:plan, end:225)
        try await inspect(result)
    }
    static func inspect(_ result: URL) async throws {
        let asset = AVURLAsset(url:result)
        let video = try await asset.loadTracks(withMediaType:.video).first!
        let audio = try await asset.loadTracks(withMediaType:.audio).first!
        let duration = try await asset.load(.duration).seconds
        let audioLength = try await audio.load(.timeRange).duration.seconds
        let rate = try await video.load(.nominalFrameRate)
        let v = try await video.load(.formatDescriptions).first!
        let a = try await audio.load(.formatDescriptions).first!
        print("Output",duration, audioLength, rate, result.path); fflush(stdout)
        precondition(abs(duration - 2.5) < 0.04 && abs(audioLength-duration) < 0.04)
        precondition(CMFormatDescriptionGetMediaSubType(v) == kCMVideoCodecType_H264)
        precondition(CMFormatDescriptionGetMediaSubType(a) == kAudioFormatMPEG4AAC)
        precondition(abs(rate - 30) < 0.05)
        let reader = try AVAssetReader(asset:asset)
        let out = AVAssetReaderTrackOutput(track:video,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        reader.add(out)
        precondition(reader.startReading())
        var framesRead = 0
        while let sample = out.copyNextSampleBuffer(), let p = sample.imageBuffer {
            CVPixelBufferLockBaseAddress(p,.readOnly)
            defer { CVPixelBufferUnlockBaseAddress(p,.readOnly) }
            precondition(CVPixelBufferGetWidth(p)==640 && CVPixelBufferGetHeight(p)==360)
            let rgb = CVPixelBufferGetBaseAddress(p)!.assumingMemoryBound(to:UInt8.self)
            if framesRead < 34 { precondition(rgb[0] > 160 && rgb[2] < 80) }
            if framesRead > 37 { precondition(rgb[1] > 160 && rgb[2] < 80) }
            framesRead += 1
        }
        precondition(reader.status == .completed && framesRead == 75)
        let sound = try AVAssetReader(asset:asset)
        let decoded = AVAssetReaderTrackOutput(track:audio,outputSettings:[
            AVFormatIDKey:kAudioFormatLinearPCM, AVLinearPCMIsFloatKey:true,
            AVLinearPCMBitDepthKey:32, AVLinearPCMIsNonInterleaved:false
        ])
        sound.add(decoded)
        precondition(sound.startReading())
        var heard = Set<Int>()
        while let sample = decoded.copyNextSampleBuffer() {
            guard let buf = sample.dataBuffer, sample.numSamples > 0 else { continue }
            var data = [Float](repeating:0,count:CMBlockBufferGetDataLength(buf)/4)
            let copied = data.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(buf,atOffset:0,dataLength:bytes.count,destination:bytes.baseAddress!)
            }
            precondition(copied == 0)
            let t = sample.presentationTimeStamp.seconds
            if data.map({ abs($0) }).max()! > 0.08 { heard.insert(Int(t * 5)) }
        }
        precondition(sound.status == .completed && Set(0..<12).isSubset(of:heard))
        print("PASS 75 frames, red take excluded, AAC present on both sides of the edit")
    }
}
