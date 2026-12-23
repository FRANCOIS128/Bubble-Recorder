import AVFoundation

@main struct EditTest {
    static func main() async throws {
        let source = URL(fileURLWithPath:CommandLine.arguments[1])
        let original = try Data(contentsOf:source)
        let plan = try await EditPlan.load(source)
        precondition(plan.count == 225)
        precondition(plan.applying(0..<225,keep:false) == nil)
        precondition(plan.applying(0..<225,keep:true) == nil)
        precondition(plan.applying(20..<20,keep:false) == nil)
        precondition(plan.applying(0..<226,keep:true) == nil)
        let middle = plan.applying(36..<186,keep:false)!
        precondition(middle.segments == [0..<36,186..<225])
        let trim = middle.applying(6..<66,keep:true)!
        precondition(trim.segments == [6..<36,186..<216])
        precondition(trim.applying(23..<49,keep:false)?.segments == [6..<29,205..<216])
        let cut = try await trim.composition(from:source)
        let duration = try await cut.load(.duration)
        precondition(abs(duration.seconds-2) < 0.01)
        var first: URL?
        for _ in 0..<2 {
            let url = try await trim.export(from:source) { _ in }
            try await check(url)
            if let first { precondition(first != url && FileManager.default.fileExists(atPath:first.path)) }
            first = url
        }
        let after = try Data(contentsOf:source)
        precondition(original == after)
        print("PASS repeated cuts, preview, trim, 60 decoded frames, audio, unique exports and unchanged source")
    }
    static func check(_ url: URL) async throws {
        let asset = AVURLAsset(url:url)
        let video = try await asset.loadTracks(withMediaType:.video).first!
        let audio = try await asset.loadTracks(withMediaType:.audio).first!
        let duration = try await audio.load(.timeRange).duration.seconds
        let rate = try await video.load(.nominalFrameRate)
        precondition(abs(rate-30) < 0.01 && abs(duration-2) < 0.04)
        let reader = try AVAssetReader(asset:asset)
        let out = AVAssetReaderTrackOutput(track:video,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        reader.add(out)
        precondition(reader.startReading())
        var n = 0
        while let sample = out.copyNextSampleBuffer(), let p = sample.imageBuffer {
            CVPixelBufferLockBaseAddress(p,.readOnly)
            defer { CVPixelBufferUnlockBaseAddress(p,.readOnly) }
            let pixel = CVPixelBufferGetBaseAddress(p)!.assumingMemoryBound(to:UInt8.self)
            if n < 29 { precondition(pixel[0] > 160 && pixel[2] < 80) }
            if n > 31 { precondition(pixel[1] > 160 && pixel[2] < 80) }
            n += 1
        }
        precondition(reader.status == .completed && n == 60)
    }
}
