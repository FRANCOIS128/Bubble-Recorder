import AVFoundation
import AppKit

@main struct MovieTest {
    static func buffer(_ w: Int, _ h: Int, _ color: UInt32, split: Bool = false) -> CVPixelBuffer {
        var out: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        precondition(CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &out) == 0)
        let pixel = out!
        CVPixelBufferLockBaseAddress(pixel, [])
        let p = CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to: UInt32.self)
        for y in 0..<h {
            let row = p + y * (CVPixelBufferGetBytesPerRow(pixel) / 4)
            row.initialize(repeating: color, count: w)
            if split { (row + w/2).initialize(repeating: 0xFF12EF33, count: w/2) }
        }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        return pixel
    }
    static func main() throws {
        let duration = Double(CommandLine.arguments[1])!
        let dest = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let size = MovieSize(points: CGSize(width: 1440, height: 810), pixels: CGSize(width: 2880, height: 1620), native: false)
        precondition(size.width == 1920 && size.height == 1080)
        let frames = Frames()
        let background = buffer(1920,1080,0xFF193566)
        let light = buffer(1920,1080,0xFF335984)
        let face = buffer(1280,720,0xFFEE2117,split:true)
        let mic = (0..<10).map { AudioTest.signal(2, $0) }
        let system = (0..<10).map { AudioTest.signal(0, $0) }
        let repeats = duration < 20 ? 2 : 1
        for cycle in 1...repeats {
            frames.set(screen: background)
            frames.set(face: face, at: hostSeconds())
            let movie = try Recorder(directory: dest, size: size, frames: frames, audio: true)
            movie.onError = { fatalError($0) }
            let epoch = try movie.start(muted: false)
            print("START",Date(),movie.paths.partial.path); fflush(stdout)
            let ticks = Int(duration * 100)
            for i in 0..<ticks {
                let offset = duration < 20 && i >= ticks/2 ? 1.0 : 0.0
                let t = epoch + Double(i)/100 + offset
                if duration < 20 && i == ticks/2 { movie.togglePause(at: t-1) }
                let delay = t - hostSeconds()
                if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                if duration < 20 && i == ticks/2 { movie.togglePause(at: t) }
                if i % 100 == 0 { frames.set(screen: (i/100) % 2 == 0 ? background : light) }
                var style = BubbleStyle()
                style.visible = i < 300 || i >= 400
                style.mirror = i < 100
                let rect = CGRect(x: i < 200 ? 1200 : 60, y: i < 200 ? 570 : 60, width: 180, height: 180)
                style.diameter = 180
                frames.set(placement: Placement(rect: rect, style: style))
                if i == 100 || i == 200 { movie.mute(i == 100) }
                movie.audio(mic[i%10], host: t, microphone: true)
                if i < 100 || i >= 200 { movie.audio(system[i%10], host: t, microphone: false) }
                if i % 3000 == 0 { print("elapsed",hostSeconds()-epoch); fflush(stdout) }
            }
            let done = DispatchSemaphore(value: 0)
            movie.finish(at: hostSeconds()) { result in
                switch result {
                case .success(let url): print("SAVED",cycle,url.path,Date())
                case .failure(let error): fatalError(error.localizedDescription)
                }
                done.signal()
            }
            precondition(done.wait(timeout:.now()+30) == .success)
        }
    }
}
