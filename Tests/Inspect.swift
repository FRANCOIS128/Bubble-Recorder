// Independent black-box checks for the synthetic MP4s produced by MovieTest.
// Build with swiftc -O Tests/Inspect.swift -o /private/tmp/BubbleInspect
import AVFoundation

struct CheckError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
func require(_ ok: Bool, _ message: String) throws {
    if !ok { throw CheckError(message) }
}
func number(_ sec: Double) -> String { String(format: "%.5f", sec) }

func samples(_ asset: AVAsset, _ track: AVAssetTrack, settings: [String: Any]? = nil,
             range: CMTimeRange? = nil, visit: (CMSampleBuffer,Double) throws -> Void) throws {
    let reader = try AVAssetReader(asset: asset)
    if let range { reader.timeRange = range }
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    out.alwaysCopiesSampleData = false
    try require(reader.canAdd(out), "Unsupported track format")
    reader.add(out)
    try require(reader.startReading(), "Reader did not start: \(String(describing: reader.error))")
    while let sample = out.copyNextSampleBuffer() {
        // Skip AVAssetReader zero-sample boundary markers.
        guard sample.numSamples > 0 else { continue }
        try autoreleasepool { try visit(sample, sample.presentationTimeStamp.seconds) }
    }
    try require(reader.status == .completed, "Cannot read entire track: \(String(describing: reader.error))")
}

func videoTiming(_ asset: AVAsset, _ track: AVAssetTrack, duration: Double, fps: Float) throws -> Bool {
    var frames = 0, previous = -1.0, gaps = 0, maxGap = 0.0, end = 0.0
    try samples(asset, track) { sample, pts in
        try require(sample.numSamples == 1 && pts.isFinite && pts > previous, "Invalid frame PTS \(pts)")
        if frames == 0 { try require(abs(pts) < 0.001, "Initial frame PTS \(pts)") }
        else {
            let gap = pts - previous
            maxGap = max(gap, maxGap)
            if gap > 0.05 {
                gaps += 1
                if gaps <= 5 { print("Frame held from \(number(previous)) to \(number(pts))") }
            }
        }
        previous = pts
        end = pts + sample.duration.seconds
        frames += 1
    }
    let expected = Int((duration * 30).rounded())
    print("H.264 1920x1080, nominal fps \(fps), frames \(frames)/\(expected), gaps >50 ms \(gaps), max interval \(number(maxGap)), end \(number(end))")
    try require(abs(fps - 30) < 1.0 && maxGap < 0.20, "Irregular frame pacing")
    try require(abs(end - duration) <= 0.04, "Unexpected video end timestamp")
    return abs(frames - expected) <= max(2,expected / 100)
}

func audioTiming(_ asset: AVAsset, _ track: AVAssetTrack, duration: Double) throws -> [Double] {
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
    var total = 0, end = 0.0, peakGap = 0.0, windows: [Double] = [], energy = 0.0
    // Decode every sample. Each RMS bin covers 240 stereo frames, or 5 ms.
    try samples(asset, track, settings: settings) { sample, pts in
        let n = sample.numSamples
        guard let desc = sample.formatDescription, n > 0 else { throw CheckError("Missing audio data") }
        let f = AVAudioFormat(cmAudioFormatDescription: desc)
        guard f.sampleRate == 48000, f.channelCount == 2, f.isInterleaved,
              let buffer = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: UInt32(n)),
              let data = buffer.floatChannelData?[0] else { throw CheckError("Unexpected PCM format \(f)") }
        buffer.frameLength = UInt32(n)
        try require(CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0,
                    frameCount: Int32(n), into: buffer.mutableAudioBufferList) == noErr, "PCM copy failed")
        peakGap = max(peakGap,abs(pts - end))
        end = pts + Double(n) / 48000
        for i in 0..<n {
            let a = Double(data[2*i]), b = Double(data[2*i+1])
            energy += a*a + b*b
            total += 1
            if total % 240 == 0 {
                windows.append(sqrt(energy / 480))
                energy = 0
            }
        }
    }
    print("AAC stereo 48 kHz, decoded PCM frames \(total), max PTS discontinuity \(number(peakGap)), end \(number(end))")
    try require(peakGap < 0.001 && abs(end - duration) < 0.04, "Audio discontinuity or length mismatch")
    try require(windows.count >= 400, "Missing decoded audio")
    let quiet = windows.indices.filter { windows[$0] < 0.03 }
    let times = quiet.map { Double($0) / 200 }
    guard let start = times.first(where: { $0 > 0.50 }),
          let stop = times.last(where: { $0 < 2.50 }) else { throw CheckError("Silence missing") }
    let unexpected = times.filter { ($0 > 0.05 && $0 < 0.95) || ($0 > 2.05 && $0 < end - 0.05) }
    let leaked = windows[210..<390].filter { $0 > 0.005 }
    print("Mute \(number(start)) to \(number(stop + 0.005)), unexpected quiet bins \(unexpected.count), non-silent mute bins \(leaked.count)")
    try require(unexpected.isEmpty && leaked.isEmpty, "Audio dropout or mute leakage")
    try require(abs(start - 1) < 0.03 && abs(stop + 0.005 - 2) < 0.03, "Audio transitions mistimed")
    return [start,stop + 0.005]
}

func checkPicture(_ pixels: UnsafePointer<UInt8>, stride: Int, pts: Double) throws {
    // Source fixture has a split red/green camera, a 4px white rim and two blue backgrounds.
    let visible = pts < 3 || pts >= 4
    let cx = pts < 2 ? 1720 : 200, cy = pts < 2 ? 200 : 880
    let bg = Int(pts) % 2 == 0 ? (25,53,102) : (51,89,132)
    var area = 0, outside = 0, wrong = 0, white = 0, clutter = 0
    for y in 0..<1080 {
        let row = pixels + y * stride
        for x in 0..<1920 {
            let p = row + 4*x
            let r = Int(p[2]), g = Int(p[1]), b = Int(p[0])
            let isRed = r > 160 && g < 100 && b < 100
            let isGreen = r < 100 && g > 160 && b < 120
            let d2 = (x-cx)*(x-cx) + (y-cy)*(y-cy)
            if isRed || isGreen {
                area += 1
                if d2 > 120*120 { outside += 1 }
            }
            if visible && d2 < 110*110 && abs(x-cx) > 3 {
                let expectRed = (x < cx) != (pts < 1)
                if !(expectRed ? isRed : isGreen) { wrong += 1 }
            }
            if d2 > 115*115 && d2 < 121*121 && r > 200 && g > 200 && b > 200 { white += 1 }
            if !visible || d2 > 160*160 {
                if max(abs(r - bg.0), abs(g - bg.1), abs(b - bg.2)) > 18 { clutter += 1 }
            }
        }
    }
    print("Frame \(number(pts)) pixels: camera \(area), outside \(outside), wrong half \(wrong), rim \(white), background errors \(clutter)")
    try require(outside == 0 && wrong == 0 && clutter == 0, "Wrong placement, reflection, background or extra overlay at \(pts)")
    try require(visible ? ((39500...44500).contains(area) && white > 1000) : area == 0,
                "Unexpected circle coverage or hidden camera at \(pts)")
}

func pictures(_ asset: AVAsset, _ track: AVAssetTrack, edges: [Double], duration: Double) throws {
    var checkpoints = [0.5,1.5,2.5,3.5,4.5,duration - 0.10]
    var transitions: [Double] = []
    var light = false
    let settings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    func decode(_ start: Double,_ length: Double) throws {
        let range = CMTimeRange(start: CMTime(seconds: start,preferredTimescale: 600),
                                duration: CMTime(seconds: length,preferredTimescale: 600))
        try samples(asset, track, settings: settings, range: range) { sample, pts in
            guard let image = sample.imageBuffer, CVPixelBufferGetWidth(image) == 1920,
                  CVPixelBufferGetHeight(image) == 1080 else { throw CheckError("Invalid decoded image") }
            CVPixelBufferLockBaseAddress(image,.readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
            let stride = CVPixelBufferGetBytesPerRow(image)
            let pixels = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
            let current = pixels[100*stride + 4*100 + 1] > 70
            if pts < 2.8 && current != light {
                transitions.append(pts)
                light = current
            }
            if let next = checkpoints.first, pts >= next - 0.001 {
                try require(pts - next < 0.09, "Missing frame near \(next)")
                try checkPicture(pixels, stride: stride, pts: pts)
                checkpoints.removeFirst()
            }
        }
    }
    try decode(0,min(5.5,duration))
    if !checkpoints.isEmpty { try decode(duration - 0.5,0.5) }
    try require(checkpoints.isEmpty && transitions.count == 2, "Missing frames or video transitions")
    let differences = zip(transitions,edges).map { abs($0-$1) }
    print("Background transitions \(transitions.map(number)), A/V deltas \(differences.map(number)) seconds")
    try require(differences.allSatisfy { $0 <= 0.05 }, "A/V offset exceeds 50 ms")
}

func inspect(_ path: String) async throws {
    let asset = AVURLAsset(url: URL(fileURLWithPath:path),
                           options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let video = try await asset.loadTracks(withMediaType:.video), audio = try await asset.loadTracks(withMediaType:.audio)
    let duration = try await asset.load(.duration).seconds
    print("\(path)\nDuration \(number(duration)), video tracks \(video.count), audio tracks \(audio.count)")
    try require(try await asset.load(.isPlayable) && video.count == 1 && audio.count == 1 && duration >= 4.9,
                "Expected one playable video + audio track of at least 4.9 s")
    let v = video[0], a = audio[0]
    guard let vd = try await v.load(.formatDescriptions).first,
          let ad = try await a.load(.formatDescriptions).first else { throw CheckError("Missing format") }
    let size = try await v.load(.naturalSize)
    try require(vd.mediaSubType.rawValue == kCMVideoCodecType_H264 &&
                size == CGSize(width:1920,height:1080), "Expected 1080p H.264")
    try require(ad.mediaSubType.rawValue == kAudioFormatMPEG4AAC, "Expected AAC")
    let skew = try await abs(v.load(.timeRange).end.seconds - a.load(.timeRange).end.seconds)
    print("Track end skew \(number(skew))")
    let pacingOK = try videoTiming(asset,v,duration: duration,fps: try await v.load(.nominalFrameRate))
    let edges = try audioTiming(asset,a,duration: duration)
    try pictures(asset,v,edges:edges,duration: duration)
    try require(pacingOK, "Video count differs from 30 fps target by >1% (minimum tolerance of two frames)")
    print("PASS synthetic MovieTest export")
}

do {
    try require(CommandLine.arguments.count >= 2, "Usage: BubbleInspect movie.mp4 [movie2.mp4 ...]")
    for path in CommandLine.arguments.dropFirst() { try await inspect(path) }
} catch {
    print("FAIL", error)
    exit(1)
}
