import AppKit
import CoreMedia

struct BubbleStyle: Equatable {
    var diameter: CGFloat = 176
    var mirror = true
    var border: CGFloat = 3
    var color: NSColor = .white
    var shadow = true
    var visible = true
}

struct Placement {
    var rect: CGRect = .zero
    var style = BubbleStyle()
}

func hostSeconds() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
struct RecorderError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct MovieSize {
    let width: Int
    let height: Int
    let points: CGSize
    init(points: CGSize, pixels: CGSize, native: Bool) {
        self.points = points
        let cap: CGFloat = pixels.width >= pixels.height ? 1080 / pixels.height : 1080 / pixels.width
        let scale = native ? 1 : min(1, cap)
        width = max(2, Int((pixels.width * scale / 2).rounded()) * 2)
        height = max(2, Int((pixels.height * scale / 2).rounded()) * 2)
    }
    var videoBitrate: Int { min(95_000_000, max(4_000_000, width * height * 5)) }
    func project(_ rect: CGRect) -> CGRect {
        let sx = CGFloat(width) / points.width, sy = CGFloat(height) / points.height
        let d = (rect.width * min(sx, sy)).rounded()
        return CGRect(x: (rect.midX * sx - d/2).rounded(), y: (rect.midY * sy - d/2).rounded(), width: d, height: d)
    }
}

struct MoviePaths {
    let partial: URL
    let final: URL
    init(directory: URL, now: Date = Date()) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = "Recording " + df.string(from: now)
        var i = 1
        for _ in 0..<100000 {
            let name = base + (i == 1 ? "" : " (\(i))")
            let dest = directory.appendingPathComponent(name + ".mp4")
            let work = directory.appendingPathComponent(name + ".partial.mp4")
            if !fm.fileExists(atPath: dest.path) && !fm.fileExists(atPath: work.path) {
                partial = work
                final = dest
                return
            }
            i += 1
        }
        throw RecorderError(L("No available filename found.", "找不到可用的文件名。"))
    }
}
