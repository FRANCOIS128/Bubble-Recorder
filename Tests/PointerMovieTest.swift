import AppKit
import AVFoundation

/// Record generated pixels using the actual encoder and inspect the decoded H.264
/// frames. No display, mouse, camera or microphone permission is required.
@main
struct PointerMovieTest {
    static let w = 960, h = 540

    static func surface(_ camera: Bool) -> CVPixelBuffer {
        var out: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        precondition(CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &out) == 0)
        let pixel = out!
        CVPixelBufferLockBaseAddress(pixel, [])
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        let data = CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to: UInt32.self)
        for y in 0..<h {
            let row = data + y * (CVPixelBufferGetBytesPerRow(pixel) / 4)
            row.initialize(repeating: camera ? 0xff13eb19 : 0xff121212, count: w)
            if !camera && (220..<320).contains(y) {
                (row + 320).initialize(repeating: 0xffef1414, count: 40)
            }
        }
        return pixel
    }

    static func record(_ directory: URL) throws -> (url: URL, click: Double) {
        let rect = CGSize(width: w, height: h)
        let size = MovieSize(points: rect, pixels: rect, native: true)
        let frames = Frames()
        frames.set(screen: surface(false))
        frames.set(face: surface(true), at: hostSeconds())
        var style = BubbleStyle()
        style.diameter = 120
        style.border = 0
        style.shadow = false
        frames.set(placement: Placement(rect: CGRect(x: 800, y: 380, width: 120, height: 120), style: style))
        let movie = try Recorder(directory: directory, size: size, frames: frames, audio: false,
                                 effects: PointerEffects(zoom: 1.5, rings: true))
        movie.onError = { fatalError($0) }
        let start = try movie.start(muted: true)
        Thread.sleep(forTimeInterval: 0.85)
        let event = hostSeconds()
        movie.click(CGPoint(x: 0.25, y: 0.5), at: event)
        Thread.sleep(forTimeInterval: 2.85)
        let done = DispatchSemaphore(value: 0)
        movie.finish(at: hostSeconds()) { result in
            if case .failure(let error) = result { fatalError(error.localizedDescription) }
            done.signal()
        }
        precondition(done.wait(timeout: .now() + 15) == .success)
        return (movie.paths.final, event - start)
    }

    struct Pixels {
        var minX = w, minY = h, maxX = 0, maxY = 0, count = 0
        var width: Int { maxX - minX + 1 }
        var height: Int { maxY - minY + 1 }
        mutating func add(_ x: Int, _ y: Int) {
            minX = min(x, minX)
            minY = min(y, minY)
            maxX = max(x, maxX)
            maxY = max(y, maxY)
            count += 1
        }
    }

    static func scan(_ pixel: CVPixelBuffer) -> (marker: Pixels, bubble: Pixels, ring: Pixels) {
        precondition(CVPixelBufferGetWidth(pixel) == w && CVPixelBufferGetHeight(pixel) == h)
        CVPixelBufferLockBaseAddress(pixel, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to: UInt8.self)
        var marker = Pixels(), bubble = Pixels(), ring = Pixels()
        for y in 0..<h {
            let row = base + y * CVPixelBufferGetBytesPerRow(pixel)
            for x in 0..<w {
                let b = row[4*x], g = row[4*x + 1], r = row[4*x + 2]
                if r > 140 && g < 85 && b < 85 { marker.add(x, y) }
                if g > 140 && r < 85 && b < 85 { bubble.add(x, y) }
                if b > 105 && g > 90 && b > r { ring.add(x, y) }
            }
        }
        return (marker, bubble, ring)
    }

    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let movie = try record(directory)
        let asset = AVURLAsset(url: movie.url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let reader = try AVAssetReader(asset: asset)
        let video = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(video)
        precondition(reader.startReading())
        var before = 0, during = 0, after = 0, pulses = 0, transitions = 0, total = 0
        var widths = [Int]()
        while let sample = video.copyNextSampleBuffer() {
            let age = sample.presentationTimeStamp.seconds - movie.click
            let (marker, bubble, ring) = scan(sample.imageBuffer!)
            total += 1
            precondition(abs(bubble.minX - 800) <= 2 && abs(bubble.minY - 40) <= 2 &&
                         abs(bubble.width - 120) <= 3 && abs(bubble.height - 120) <= 3 &&
                         (10900...11700).contains(bubble.count), "bubble moved or resized")
            if age < -0.10 || age > 2.45 {
                precondition(abs(marker.minX - 320) <= 2 && abs(marker.width - 40) <= 2, "identity failed")
                if age < 0 { before += 1 } else { after += 1 }
            }
            if (0.60...1.70).contains(age) {
                precondition(abs(marker.minX - 480) <= 2 && abs(marker.width - 60) <= 2, "zoom failed")
                during += 1
            }
            if age > 0 && age < 0.45 && (330...470).contains(marker.minX) { transitions += 1 }
            if ring.count > 45 {
                precondition((-0.05...0.55).contains(age) && abs(ring.minY + ring.maxY - h) < 6)
                precondition(abs(Double(ring.minX + ring.maxX) / 2 - 0.75 * Double(marker.minX)) < 6,
                             "ring detached from click")
                pulses += 1
                widths.append(ring.width)
            }
        }
        print("MP4", movie.url.path, "frames", total, "before", before, "zoom", during,
              "after", after, "ring diameters", widths)
        fflush(stdout)
        precondition(reader.status == .completed && total > 99)
        precondition(before >= 10 && during >= 20 && after >= 6 && transitions >= 3)
        precondition(pulses >= 4 && widths.max()! > widths.min()! + 6, "missing pulse animation")
        print("PASS H.264 zoom, click pulse, return and fixed camera circle in every frame")
    }
}
