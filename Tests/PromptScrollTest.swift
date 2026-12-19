import AppKit

/// Exercise the real wheel handler, UTF-16 seek and renderer. The only pixels read
/// are the test window's own in-memory bitmap. No input events leave this process.
@main
@MainActor
struct PromptScrollTest {
    private static func script() -> String {
        var text = ""
        for line in 1...61 {
            text += "Model M\(100+line) compares local data against simple baseline values today."
            if line.isMultiple(of: 7) { text += " 🧑🏽‍💻" }
            text += line.isMultiple(of: 3) ? "\n\n\n" : line.isMultiple(of: 2) ? "\n" : " "
        }
        return text + "\n\nDone."
    }

    private static func fail(_ reason: String) -> Never {
        FileHandle.standardError.write(Data("FAIL: \(reason)\n".utf8))
        exit(1)
    }

    /// Only count saturated gold glyph interiors, excluding the text background,
    /// the progress bar, the footer, and all other words. A clipped first line or
    /// a blank view must fail even if all seven footer buttons are still visible.
    private static func check(_ prompt: Teleprompter, _ note: String) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.33))
        let index = prompt.currentIndex
        let word = prompt.script.words[index]
        let size = prompt.panel.frame.size
        let font = CGFloat(prompt.fontSize)
        let label = "\(Int(size.width))×\(Int(size.height)) \(Int(font))pt \(note) #\(index+1) \(word)"
        guard prompt.panel.isVisible, !prompt.playing, let data = prompt.snapshot,
              let bitmap = NSBitmapImageRep(data: data) else { fail("\(label) missing paused view") }
        let sx = CGFloat(bitmap.pixelsWide) / size.width
        let sy = CGFloat(bitmap.pixelsHigh) / size.height
        let page = CGRect(x: 22, y: 14, width: size.width-44, height: size.height-64)
        var gold = CGRect.null
        let strideX = max(1, Int(sx)), strideY = max(1, Int(sy))
        for y in stride(from: Int(page.minY*sy), to: Int(page.maxY*sy), by: strideY) {
            autoreleasepool {
                for x in stride(from: Int(page.minX*sx), to: Int(page.maxX*sx), by: strideX) {
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          c.alphaComponent > 0.68, c.redComponent > 0.7, c.greenComponent > 0.52,
                          c.redComponent - c.blueComponent > 0.22 else { continue }
                    gold = gold.union(CGRect(x: CGFloat(x)/sx, y: CGFloat(y)/sy, width: 1, height: 1))
                }
            }
        }
        let expected = (word as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: font, weight: .medium)
        ]).width
        guard !gold.isNull, gold.height >= 0.35*font, gold.width >= 0.55*expected,
              gold.minY > page.minY, gold.maxY < page.maxY,
              gold.midY < page.minY + 0.78*page.height else {
            fail("\(label) clipped or missing highlight \(gold) in \(page)")
        }
        if index == 0 && gold.midY > page.midY { fail("\(label) starts too low: \(gold)") }
        print("\(label) highlighted y=\(Int(gold.minY))…\(Int(gold.maxY)) of \(Int(page.minY))…\(Int(page.maxY))")
        fflush(stdout)
    }

    private static func traverse(_ prompt: Teleprompter, view: NSView, direction: Int) {
        let goal = direction > 0 ? prompt.script.words.count - 1 : 0
        let name = direction > 0 ? "down" : "up"
        var count = 0
        var idle = 0
        var middle = false
        while prompt.currentIndex != goal {
            let start = prompt.currentIndex
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                      wheel1: Int32(-direction), wheel2: 0, wheel3: 0)
            else { fail("Cannot create synthetic line scroll") }
            event.flags = []
            guard let wheel = NSEvent(cgEvent: event) else { fail("Cannot bridge scroll event") }
            view.scrollWheel(with: wheel)
            count += 1
            let current = prompt.currentIndex
            idle = current == start ? idle+1 : 0
            guard (current-start)*direction >= 0, idle < 5, count <= 1500 else {
                fail("Wheel \(name) stuck or reversed at word \(start+1) → \(current+1)")
            }
            if count == 1 { check(prompt, "first \(name)") }
            if !middle && (current-305)*direction >= 0 {
                middle = true
                check(prompt, "middle \(name)")
            }
        }
        guard middle, count >= 3 else { fail("Wheel \(name) skipped the body") }
        check(prompt, "end \(name) after \(count) events")
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let prompt = Teleprompter()
        prompt.load(script())
        guard prompt.script.words.count == 611, !prompt.voiceMode else { fail("Fixture mismatch") }
        prompt.show()
        defer { prompt.hide() }
        guard let window = NSApp.windows.first(where: { $0.windowNumber == Int(prompt.panel.windowID) }),
              let view = window.contentView else { fail("No test panel") }

        for (width, height, points) in [(550, 202, 16), (390, 164, 34), (720, 290, 18), (560, 218, 48)] {
            window.setContentSize(NSSize(width: width, height: height))
            prompt.fontSize = Double(points)
            view.layoutSubtreeIfNeeded()
            for index in [0, 300, 610, 0] {
                prompt.panel.onSeek?(prompt.script.wordRanges[index].location)
                guard prompt.currentIndex == index else { fail("Wrong UTF-16 seek: \(index)") }
                check(prompt, "direct")
            }
            traverse(prompt, view: view, direction: 1)
            traverse(prompt, view: view, direction: -1)
        }
        print("PASS: 611 synthetic words, blank paragraphs, UTF-16, four sizes, first/middle/last positions, wheel to end and back")
    }
}
