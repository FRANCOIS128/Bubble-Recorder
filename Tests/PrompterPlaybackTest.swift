import AppKit

@main
enum PlaybackTests {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let p = Teleprompter()
        let test = "Good morning everyone. Today we will compare two models. Thank you."
        p.load(test)
        p.wpm = 300
        p.show()
        precondition(p.panel.isVisible && !p.playing && p.protectedID != nil)
        func backgroundAlpha() -> CGFloat {
            let bitmap = NSBitmapImageRep(data:p.snapshot!)!
            return bitmap.colorAt(x:bitmap.pixelsWide/2, y:14)!.alphaComponent
        }
        let initialAlpha = backgroundAlpha()
        print("Initial background alpha",initialAlpha)
        fflush(stdout)
        precondition(abs(initialAlpha - 0.55) < 0.015)
        let view = NSApp.windows.first { $0.windowNumber == Int(p.protectedID!) }!.contentView!
        for _ in 0..<5 {
            view.needsDisplay = true
            view.displayIfNeeded()
        }
        precondition(abs(backgroundAlpha() - 0.55) < 0.015)
        let wheel = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:-1,wheel2:0,wheel3:0)!
        wheel.flags = .maskAlternate
        view.scrollWheel(with:NSEvent(cgEvent:wheel)!)
        precondition(p.currentIndex == 0 && p.opacity < 0.55 && abs(backgroundAlpha() - p.opacity) < 0.015)
        p.opacity = 0.20
        precondition(abs(backgroundAlpha() - 0.20) < 0.015)
        p.opacity = 0.55
        print("PASS background alpha after repeated draws, Option + scroll, 20% manual setting")
        p.editing = true
        precondition(!p.panel.isVisible && !p.playing)
        p.editing = false
        precondition(p.panel.isVisible)
        p.prepare()
        p.didStart()
        precondition(p.playing)
        RunLoop.main.run(until: Date().addingTimeInterval(0.54))
        let point = p.currentIndex
        precondition(point >= 2 && point <= 4)
        let saved = LanguageSettings.shared.selection
        let play = view.subviews.compactMap { $0 as? NSButton }.first { $0.tag == 0 }!
        let windowID = p.protectedID
        for (option, title) in [(InterfaceLanguage.chinese,"暂停"),(.english,"Pause")] {
            LanguageSettings.shared.selection = option
            p.refreshLanguage()
            precondition(play.accessibilityLabel() == title && play.toolTip == nil)
            precondition(p.protectedID == windowID && p.playing && p.currentIndex == point && p.script.text == test)
        }
        LanguageSettings.shared.selection = saved
        p.refreshLanguage()
        print("PASS live prompter language switch without changing text, playback or window identity")
        p.setRecordingPaused(true)
        p.play()
        RunLoop.main.run(until: Date().addingTimeInterval(0.30))
        precondition(!p.playing && p.currentIndex == point)
        p.setRecordingPaused(false)
        precondition(p.playing)
        p.action(0)
        p.action(3)
        p.action(2)
        precondition(!p.playing && p.currentIndex == 3)
        p.action(1)
        precondition(p.currentIndex == 0)
        p.hide()
        precondition(!p.visible && p.protectedID == nil)
        p.startWithRecording = false
        p.show()
        p.prepare()
        p.didStart()
        precondition(!p.playing)
        p.voiceMode = true
        p.play()
        precondition(!p.playing && p.notice != nil)
        p.voiceMode = false
        p.play()
        p.finish()
        precondition(!p.playing && !p.visible && p.currentIndex == 0 && p.script.text == test)
        print("PASS editor dismissal, timed playback, recording pause/resume, manual controls, no-mic fallback, stop")
    }
}
