import Foundation

/// Edits are represented on the source's 30 fps clock, which already excludes pauses.
/// Each retake removes the tail of the *edited* movie, even across earlier cuts.
struct RetakeTimeline {
    private(set) var cuts: [Range<Int>] = []
    private var removed = 0

    static func frame(_ time: Double) -> Int { max(0, Int((time * 30).rounded())) }
    func frames(at time: Double) -> Int { max(0, Self.frame(time) - removed) }

    @discardableResult
    mutating func rewind(seconds: Int, at time: Double) -> Int {
        let end = Self.frame(time)
        var start = max(0, end - seconds * 30)
        guard start < end, end > removed else { return end }
        while let cut = cuts.last, start <= cut.upperBound {
            start = max(0, start - cut.count)
            removed -= cut.count
            cuts.removeLast()
        }
        cuts.append(start..<end)
        removed += end - start
        return start
    }

    func kept(upTo end: Int) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var cursor = 0
        for cut in cuts {
            if cursor < min(end, cut.lowerBound) { ranges.append(cursor..<min(end, cut.lowerBound)) }
            cursor = cut.upperBound
        }
        if end > cursor { ranges.append(cursor..<end) }
        return ranges
    }
}

/// Sparse word bookmarks contain no script text and live only during the take.
struct WordHistory {
    private var marks: [(frame: Int, index: Int)] = []
    mutating func note(_ index: Int, at time: Double) {
        guard marks.last?.index != index else { return }
        marks.append((RetakeTimeline.frame(time), index))
    }
    func index(at frame: Int) -> Int? { marks.last { $0.frame <= frame }?.index }
}

struct CaptureCheck {
    enum Space { case blocked, low, ready }
    private var lastSignal: Double?
    mutating func observe(_ level: Float, at time: Double) {
        // The live meter maps -60...0 dBFS to 0...1.
        if level >= 0.23 { lastSignal = time }
    }
    func audioWarning(at time: Double, enabled: Bool, muted: Bool) -> String? {
        guard enabled else { return nil }
        if muted { return "The microphone is muted. Your voice won’t be in the movie." }
        guard let lastSignal, time - lastSignal < 30 else {
            return "No clear microphone signal in the last 30 seconds. Speak and check the input meter."
        }
        return nil
    }
    func problem(cameraMissing: Bool, microphoneMissing: Bool, displayReady: Bool) -> String? {
        if !displayReady { return "No display frames. Check Screen Recording access, then reopen the app." }
        if cameraMissing { return "No camera frames. Check your camera or choose Off." }
        if microphoneMissing { return "No microphone samples. Check your input or choose Off." }
        return nil
    }
    static func storage(free: Int64, bitrate: Int, target: Int) -> Space {
        if free < 100_000_000 { return .blocked }
        let estimate = Double(bitrate + 192_000) / 8 * Double(target > 0 ? target : 60)
        // A retake also needs room for an edited copy. This is an estimate, not a time limit.
        return Double(free) < estimate * 2.2 + 100_000_000 ? .low : .ready
    }
    static func available(at directory: URL) throws -> Int64 {
        let attrs = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        guard let bytes = attrs[.systemFreeSize] as? NSNumber else {
            throw CocoaError(.fileReadUnknown)
        }
        return bytes.int64Value
    }
}
