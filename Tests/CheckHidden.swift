// xcrun swiftc -parse-as-library -O -target arm64-apple-macosx14.0 Tests/CheckHidden.swift -o /tmp/CheckHidden
// /tmp/CheckHidden rehearsal.mp4 [optional-new-proof.png]   or   /tmp/CheckHidden --self-test
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

private struct Scan {
    var minR = 255, minG = 255, minB = 255, maxR = 0, maxG = 0, maxB = 0
    var dark = 0, unexpected = 0, pixels = 0
    var spread: Int { max(maxR-minR, maxG-minG, maxB-minB) }
    var clean: Bool { dark == 0 && unexpected == 0 && spread <= 16 }
    var marker: Double?

    init(_ bytes: UnsafePointer<UInt8>, _ width: Int, _ height: Int, _ stride: Int) {
        // BGRA memory starts at the top left. Check every pixel in the prompt area.
        let xs = (width * 15 / 100)..<(width * 85 / 100)
        let ys = (height * 5 / 100)..<(height * 57 / 100)
        pixels = xs.count * ys.count
        for y in ys {
            let row = bytes + y * stride
            for x in xs {
                let offset = 4*x
                let b = Int(row[offset]), g = Int(row[offset+1]), r = Int(row[offset+2])
                minR = min(r,minR); maxR = max(r,maxR)
                minG = min(g,minG); maxG = max(g,maxG)
                minB = min(b,minB); maxB = max(b,maxB)
                // Tolerate normal sRGB / Rec. 709 shifts around #C9F3E2, but
                // reject both white controls and darker text or panel shadows.
                if r + 2*g + b < 4*170 { dark += 1 }
                if abs(r-201) > 29 || abs(g-243) > 25 || abs(b-226) > 29 || g-r < 19 {
                    unexpected += 1
                }
            }
        }
        var sum = 0, hit = 0
        for y in (height * 87 / 100)..<(height * 93 / 100) {
            let row = bytes + y * stride
            for x in (width * 12 / 100)..<(width * 88 / 100) {
                let p = row + 4*x
                if p[2] > 205 && p[1] > 145 && p[1] < 245 && p[0] < 145 {
                    sum += x
                    hit += 1
                }
            }
        }
        let unit = min(height, width * 69 / 100)
        if hit > max(3, unit*unit / 6500), hit < unit*unit / 600 {
            marker = Double(sum) / Double(hit)
        }
    }
}

private struct Stats {
    var count = 0, width = 0, height = 0, checked = 0, unexpected = 0, dark = 0, failed = 0, spread = 0
    var minR = 255, minG = 255, minB = 255, maxR = 0, maxG = 0, maxB = 0
    var first = -1.0, last = -1.0, maxGap = 0.0
    var markerHits = 0, reversals = 0, firstX = -1.0, lastX = -1.0
    var positions = Set<Int>()
    mutating func add(_ sample: CMSampleBuffer) throws {
        guard let image = sample.imageBuffer, sample.numSamples == 1,
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else {
            throw Failure("Missing decoded frame or incompatible pixel format.")
        }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let pts = sample.presentationTimeStamp.seconds
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        if count == 0 {
            first = pts
            width = w
            height = h
        } else {
            maxGap = max(maxGap, pts-last)
        }
        guard let bytes = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self),
              w == width, h == height, w >= 320, h >= 240, pts.isFinite, pts > last else {
            throw Failure("Inconsistent frame dimensions, memory, or timestamps.")
        }
        let scan = Scan(bytes, w, h, CVPixelBufferGetBytesPerRow(image))
        count += 1
        last = pts
        checked += scan.pixels
        unexpected += scan.unexpected
        dark += scan.dark
        spread = max(spread, scan.spread)
        minR = min(minR,scan.minR); maxR = max(maxR,scan.maxR)
        minG = min(minG,scan.minG); maxG = max(maxG,scan.maxG)
        minB = min(minB,scan.minB); maxB = max(maxB,scan.maxB)
        if !scan.clean {
            failed += 1
            if failed <= 4 { print("Possible leak at \(pts)s, non-mint \(scan.unexpected), dark \(scan.dark), spread \(scan.spread)") }
        }
        if let x = scan.marker {
            if firstX < 0 { firstX = x }
            if x < lastX-2 { reversals += 1 }
            lastX = x
            positions.insert(Int(x.rounded()))
            markerHits += 1
        }
    }

    func validate(duration: Double) throws {
        let movement = lastX - firstX
        let expected = (last-first) * Double(width) * 0.7 / 30
        print("Duration \(duration)s, \(width)x\(height), decoded and checked \(count) frames, PTS \(first)...\(last)s, max gap \(maxGap)s")
        print("Region x 15–85%, y 5–57% from top, \(checked) pixels. R \(minR)...\(maxR) G \(minG)...\(maxG) B \(minB)...\(maxB), worst per-frame channel spread \(spread)")
        print("Dark pixels \(dark), non-mint pixels \(unexpected), suspicious frames \(failed)")
        print("Amber marker found in \(markerHits)/\(count) frames, \(positions.count) positions, movement \(movement) px, expected ≈\(expected) px, reversals \(reversals)")
        guard count >= 15, duration >= 1, abs(first) < 0.1, duration-last <= 0.20,
              last <= duration+0.1, maxGap <= 0.25 else { throw Failure("Insufficient video coverage.") }
        guard failed == 0 else { throw Failure("Foreground contamination in the expected mint area.") }
        guard markerHits * 100 >= 95 * count, positions.count >= 6, movement >= expected * 0.65, reversals == 0 else {
            throw Failure("The moving rehearsal marker is missing, obscured or frozen.")
        }
    }
}

@main
private struct CheckHidden {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--self-test"] { selfTest(); return }
        do {
            guard (1...2).contains(args.count) else { throw Failure("Usage: CheckHidden movie.mp4 [proof.png]") }
            let asset = AVURLAsset(url: URL(fileURLWithPath: args[0]))
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard tracks.count == 1 else { throw Failure("Expected one video track.") }
            let duration = try await asset.load(.duration).seconds
            let reader = try AVAssetReader(asset: asset)
            let out = AVAssetReaderTrackOutput(track: tracks[0],
                outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            out.alwaysCopiesSampleData = false
            guard reader.canAdd(out) else { throw Failure("Unsupported track.") }
            reader.add(out)
            guard reader.startReading() else { throw reader.error ?? Failure("Cannot decode recording.") }
            var stats = Stats()
            while let sample = out.copyNextSampleBuffer() {
                if sample.numSamples > 0 { try autoreleasepool { try stats.add(sample) } }
            }
            guard reader.status == .completed else { throw reader.error ?? Failure("Partial decoding.") }
            try stats.validate(duration: duration)
            print("PASS clean mint region throughout, live stage movement confirmed")
            if args.count == 2 {
                let generator = AVAssetImageGenerator(asset: asset)
                generator.maximumSize = CGSize(width: 1152, height: 864)
                let result = try await generator.image(at: CMTime(seconds: duration / 2, preferredTimescale: 600))
                let data = NSMutableData()
                guard let png = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
                    throw Failure("Could not create proof image.")
                }
                CGImageDestinationAddImage(png, result.image, nil)
                guard CGImageDestinationFinalize(png) else { throw Failure("Could not encode proof image.") }
                try (data as Data).write(to: URL(fileURLWithPath: args[1]), options: .withoutOverwriting)
            }
        } catch {
            fputs("FAIL \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    static func selfTest() {
        let w = 640, h = 480
        var frame = Array(repeating: UInt32(0xFFCAF2E3), count: w*h)
        func scan() -> Scan {
            frame.withUnsafeBytes { Scan($0.baseAddress!.assumingMemoryBound(to: UInt8.self), w,h,4*w) }
        }
        for y in 427..<437 { for x in 165..<175 { frame[y*w+x] = 0xFFFFD155 } }
        let clean = scan()
        precondition(clean.clean && clean.marker == 169.5 && clean.pixels == 448*249)
        frame[50*w+250] = 0xFF242424
        let dark = scan()
        precondition(!dark.clean && dark.dark == 1 && dark.unexpected == 1)
        frame[50*w+250] = 0xFFFFFFFF
        precondition(!scan().clean)
        frame[50*w+250] = 0xFFDEEEDF
        precondition(!scan().clean)
        print("PASS synthetic marker and single-pixel dark, white and tinted leak detection")
    }
}
