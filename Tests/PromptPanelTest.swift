import AppKit

/// Compile only with Sources/PromptPanel.swift. Does not launch Bubble Recorder, read
/// any input device, capture other windows, synthesize system-wide clicks or type text.
@main
struct PromptPanelTest {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let focus = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let screen = NSScreen.screens.first else { fatalError("Requires an AppKit desktop") }
        let panel = PromptPanel()
        let sample = """
        Today we’ll compare the two models.
        We start with a short live demo.
        现场演示时，字幕和人像彼此独立。
        Results improved by 12 percent.
        The next section covers limitations.
        A wider sample would be useful.
        Our final slide shows the live results.
        Thank you. 👋🏽
        """
        let text = sample as NSString
        let first = text.range(of: "Today we’ll compare the two models.")
        let word = text.range(of: "compare")
        panel.configure(text: sample, fontSize: 25, opacity: 0.55)
        panel.display(sentence: first, word: word, playing: true, status: "135 wpm")
        panel.show(on: screen)
        panel.resetPosition()
        let id = panel.windowID
        let initial = panel.frame
        precondition(id > 0 && panel.isVisible)
        precondition(abs(initial.midX-screen.frame.midX) <= 0.5)
        precondition(initial.maxY <= screen.frame.maxY-screen.safeAreaInsets.top)
        let window = app.windows.first { $0.windowNumber == Int(id) }!
        let view = window.contentView!
        view.layoutSubtreeIfNeeded()
        precondition(!window.canBecomeMain && !window.canBecomeKey)
        precondition(window.styleMask.contains(.nonactivatingPanel))
        precondition(window.sharingType == .none)
        precondition(window.collectionBehavior.contains([.fullScreenAuxiliary,.canJoinAllApplications,.canJoinAllSpaces]))
        precondition(window.level.rawValue > NSWindow.Level.statusBar.rawValue+3)
        let image = panel.snapshot()!
        precondition(image.count > 5000)
        if CommandLine.arguments.count > 1 {
            try image.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        var actions = [Int]()
        panel.onAction = { actions.append($0) }
        let buttons = view.subviews.compactMap { $0 as? NSButton }.sorted { $0.tag < $1.tag }
        for button in buttons {
            precondition(button.toolTip == nil && !button.isHidden && view.bounds.contains(button.frame))
            precondition(button.image != nil)
            button.performClick(nil)
        }
        precondition(actions == Array(0...6))
        var seek = -1
        panel.onSeek = { seek = $0 }
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0)!
        view.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        precondition(seek > 0 && seek < text.length)
        precondition(text.rangeOfComposedCharacterSequence(at: seek).location == seek)
        let cjk = text.range(of: "现场演示时，字幕和人像彼此独立。")
        panel.display(sentence: cjk, word: text.range(of: "演示"), playing: false, status: "Listening")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.32))
        let second = panel.snapshot()!
        precondition(image != second)
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x:x,y:y), modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: event(.leftMouseDown, 120, 100))
        view.mouseDragged(with: event(.leftMouseDragged, 160, 40))
        view.mouseUp(with: event(.leftMouseUp, 120, 100))
        precondition(panel.frame == initial.offsetBy(dx: 40, dy: -60))
        view.mouseDown(with: event(.leftMouseDown, initial.width-6, 6))
        view.mouseDragged(with: event(.leftMouseDragged, initial.width+54, -34))
        view.mouseUp(with: event(.leftMouseUp, initial.width-6, 6))
        precondition(panel.frame.size == CGSize(width: initial.width+60, height: initial.height+40))
        let saved = panel.frame
        panel.hide()
        precondition(!panel.isVisible)
        panel.show(on: screen)
        precondition(panel.frame == saved && panel.windowID == id)
        panel.hide()
        let another = PromptPanel()
        another.show(on: screen)
        precondition(another.frame == saved)
        another.resetPosition()
        precondition(another.frame == initial)
        another.hide()
        panel.show(on: screen)
        panel.configure(text: sample, fontSize: 39, opacity: 0.72)
        panel.display(sentence: text.range(of: "Thank you. 👋🏽"), word: text.range(of: "👋🏽"), playing: false, status: "Paused")
        precondition(panel.snapshot() != nil)
        let paragraph = "First.\n\n\nSecond."
        let secondRange = (paragraph as NSString).range(of: "Second")
        panel.configure(text: paragraph, fontSize: 24, opacity: 0.55)
        panel.display(sentence: secondRange, word: secondRange, playing:false, status:"Paused")
        let previous = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0)!
        view.scrollWheel(with: NSEvent(cgEvent: previous)!)
        precondition((0..<secondRange.location).contains(seek))
        panel.configure(text: "", fontSize: 55, opacity: 0.6)
        panel.display(sentence: NSRange(location:NSNotFound, length:0),
                      word:NSRange(location:1000,length:1), playing:false,status:"Ready")
        precondition(panel.snapshot() != nil)
        panel.hide()
        precondition(NSWorkspace.shared.frontmostApplication?.processIdentifier == focus)
        print("PASS: prompt panel id \(id), 7 controls, scroll seek \(seek), CJK/emoji, snapshots, drag/resize, persisted geometry, reset, focus unchanged")
    }
}
