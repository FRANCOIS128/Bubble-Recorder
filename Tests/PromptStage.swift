// Build separately: xcrun swiftc -parse-as-library -O -target arm64-apple-macosx14.0 Tests/PromptStage.swift -o /tmp/PromptStage
// /tmp/PromptStage FRESH_DIRECTORY   (touch FRESH_DIRECTORY/stop for early dismissal)
import AppKit

private final class Backdrop: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class Rehearsal: NSView {
    let started = ProcessInfo.processInfo.systemUptime
    var elapsed: Double { ProcessInfo.processInfo.systemUptime - started }
    static let mint = NSColor(srgbRed: 201/255, green: 243/255, blue: 226/255, alpha: 1)
    private let navy = NSColor(srgbRed: 0.055, green: 0.119, blue: 0.217, alpha: 1)
    private let marker = NSColor(srgbRed: 1.0, green: 0.82, blue: 0.33, alpha: 1)
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let t = elapsed
        let w = bounds.width, h = bounds.height, unit = min(h, w * 0.69)
        Self.mint.setFill()
        bounds.fill()
        navy.setFill()
        CGRect(x: 0, y: 0, width: w, height: h * 0.38).fill()
        let left = w * 0.15, right = w * 0.85
        func label(_ text: String, font: NSFont, color: NSColor, y: CGFloat, alignRight: Bool = false) {
            let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
            attributed.draw(at: CGPoint(x: alignRight ? right - attributed.size().width : left,
                                         y: y - attributed.size().height / 2))
        }
        label("Presentation rehearsal", font: .systemFont(ofSize: unit * 0.052, weight: .semibold),
              color: .white, y: h * 0.224)
        let centiseconds = Int(t * 100)
        let timer = String(format: "%02d:%02d.%02d", centiseconds / 6000, centiseconds / 100 % 60, centiseconds % 100)
        label(timer, font: .monospacedDigitSystemFont(ofSize: unit * 0.05, weight: .medium),
              color: Self.mint, y: h * 0.224, alignRight: true)

        let y = h * 0.10, radius = unit * 0.014
        let x = left + (right - left) * min(t / 30, 1)
        let path = NSBezierPath()
        path.lineWidth = max(2, unit * 0.006)
        path.lineCapStyle = .round
        path.move(to: CGPoint(x: left, y: y))
        path.line(to: CGPoint(x: right, y: y))
        NSColor.white.withAlphaComponent(0.19).setStroke()
        path.stroke()
        path.removeAllPoints()
        path.move(to: CGPoint(x: left, y: y))
        path.line(to: CGPoint(x: x, y: y))
        Self.mint.setStroke()
        path.stroke()
        marker.setFill()
        NSBezierPath(ovalIn: CGRect(x: x-radius, y: y-radius, width: radius*2, height: radius*2)).fill()
    }
}

@main
private final class PromptStage: NSObject, NSApplicationDelegate {
    private var panel: Backdrop?
    private var timer: Timer?

    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = PromptStage()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard CommandLine.arguments.count == 2, let display = NSScreen.screens.first else {
            fputs("Usage: PromptStage fresh-directory (requires a display)\n", stderr)
            exit(2)
        }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let stop = folder.appendingPathComponent("stop")
        let info = folder.appendingPathComponent("stage.txt")
        let manager = FileManager.default
        guard !manager.fileExists(atPath: info.path), !manager.fileExists(atPath: stop.path) else {
            fputs("Use a fresh directory without a previous stage.txt or stop file.\n", stderr)
            exit(2)
        }
        let window = Backdrop(contentRect: display.frame, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false, screen: display)
        window.title = "Bubble Visibility Test"
        window.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isOpaque = true
        window.backgroundColor = Rehearsal.mint
        window.animationBehavior = .none
        window.setFrame(display.frame, display: false)
        let card = Rehearsal(frame: CGRect(origin: .zero, size: display.frame.size))
        window.contentView = card
        panel = window
        window.orderFrontRegardless()
        window.display()
        var announced = false
        let tick = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            if card.elapsed >= 30 || manager.fileExists(atPath: stop.path) {
                window.orderOut(nil)
                NSApp.terminate(nil)
                return
            }
            card.needsDisplay = true
            if !announced && card.elapsed > 0.25 {
                do {
                    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                    try "\(window.windowNumber) \(getpid())\n".write(to: info, atomically: true, encoding: .utf8)
                    announced = true
                } catch {
                    fputs("\(error)\n", stderr)
                    exit(2)
                }
            }
        }
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
    }
}
