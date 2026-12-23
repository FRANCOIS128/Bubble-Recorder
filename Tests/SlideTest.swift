import AppKit

@main enum SlideTest {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let text = """
        [Slide 1 – Introduction]
        Hello everyone.
        [Slide 2 - Methodology]
        Here is the method. Next step!
        [Demo]
        Open the browser.
        [Slide 5 — Results]
        Here are our results.
        """
        let doc = ScriptText(text)
        precondition(doc.text == text && doc.pages.count == 4 && doc.words.count == 15)
        precondition(doc.pages.map(\.slideNumber) == [1,2,nil,5] && doc.pages[2].isDemo)
        precondition(doc.pages[0].title == "Slide 1 – Introduction" && doc.pages[1].wordRange == 2..<8)
        precondition(doc.wordRanges.map((text as NSString).substring(with:)) == doc.words)
        precondition(doc.sentences.count == 5)
        let spaced = ScriptText("Intro first.\r\n [SLIDE 4: 🎬] \r\n🎤 We’ll see.\r\n[Slide 7]\r\n[Demo - A]\r\nHello!")
        precondition(spaced.words == ["Intro","first","We’ll","see","Hello"] && spaced.pages.count == 3)
        precondition(spaced.pages[0].slideNumber == nil && spaced.pages[1].wordRange == 2..<4)
        precondition((spaced.text as NSString).substring(with:spaced.pages[1].textRange) == "🎤 We’ll see.")
        precondition(spaced.pages.last?.isDemo == true)
        precondition(ScriptText("[Slide 1]\n[Demo]").words.isEmpty)
        precondition(ScriptText("In [Slide 1] we test.\n[notes]\n[Demo] now").pages.isEmpty)
        precondition(ScriptText("Ordinary script.").pages.isEmpty)
        if CommandLine.arguments.count > 1 {
            let md = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("Slides.md")
            try text.write(to:md,atomically:true,encoding:.utf8)
            let imported = ScriptText(try ScriptText.load(md))
            precondition(imported.words == doc.words && imported.pages.map(\.title) == doc.pages.map(\.title))
        }
        print("PASS slide headers, preamble, empty sections, Unicode and original word offsets")

        let fast = PromptPace(elapsed:100,target:120,completed:100,total:200,wpm:135)
        precondition(fast.advice == .faster && fast.neededWPM == 300)
        precondition(PromptPace(elapsed:60,target:120,completed:150,total:200,wpm:135).advice == .slower)
        precondition(PromptPace(elapsed:60,target:120,completed:100,total:200,wpm:135).advice == .steady)
        precondition(PromptPace(elapsed:122,target:120,completed:195,total:200,wpm:135).advice == .overtime)
        precondition(PromptPace(elapsed:120,target:120,completed:200,total:200,wpm:135).advice == .complete)
        print("PASS target pace, ahead/behind, completion and overtime")

        let prompt = Teleprompter()
        var userPages = [Int]()
        prompt.onPageChange = { userPages.append($0) }
        prompt.load(text)
        prompt.show()
        defer { prompt.finish() }
        guard let window = NSApp.windows.first(where:{ $0.windowNumber == Int(prompt.panel.windowID) }),
              let view = window.contentView else { fatalError("Missing prompt window") }
        precondition(!window.canBecomeKey && window.sharingType == .none)
        precondition(prompt.hasPages && prompt.currentPageIndex == 0)
        prompt.wpm = 300
        prompt.setTiming(elapsed:0,target:15)
        prompt.prepare()
        prompt.didStart()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        precondition(!prompt.playing && prompt.currentIndex == 1 && !prompt.previousPage())
        precondition(prompt.nextPage() && prompt.currentPageIndex == 1 && prompt.playing)
        prompt.setRecordingPaused(true)
        prompt.setTiming(elapsed:10,target:15)
        precondition(prompt.currentIndex == 2 && !prompt.playing)
        prompt.action(2)
        precondition(prompt.currentIndex == 6 && prompt.syncSlide(2) && prompt.currentIndex == 6)
        prompt.action(2)
        precondition(prompt.currentIndex < 8 && !prompt.syncSlide(3))
        prompt.panel.onSeek?(0)
        precondition(prompt.currentIndex == 2 && prompt.trackingWords == Array(doc.words[2..<8]))
        prompt.panel.onSeek?(10000)
        precondition(prompt.currentIndex == 7 && prompt.currentPageIndex == 1)
        precondition(prompt.syncDemo() && prompt.currentIndex == 8 && !prompt.playing)
        precondition(prompt.trackingWords == ["Open","the","browser"])
        prompt.panel.onSeek?(10000)
        precondition(prompt.pacedWords == 9)
        precondition(prompt.syncSlide(2))
        prompt.returnToWord(7)
        precondition(prompt.pacedWords == 9 && prompt.currentIndex == 7)
        precondition(prompt.syncDemo())
        precondition(prompt.pacedWords == 9 && prompt.currentIndex == 10)
        print("PASS no duplicated words when returning from Demo or reopening the browser")
        var alignment = ScriptAlignment(words:prompt.trackingWords,at:0)
        precondition(alignment.consume("open the browser here are our results") == 2)
        prompt.returnToWord(1)
        prompt.setTiming(elapsed:3,target:15)
        precondition(prompt.currentPageIndex == 0 && prompt.currentIndex == 1 && !prompt.playing)
        prompt.setRecordingPaused(false)
        precondition(prompt.playing)
        prompt.pause()
        precondition(prompt.syncSlide(5) && !prompt.nextPage() && !prompt.playing)
        precondition(userPages == [1])
        let previous = view.subviews.compactMap { $0 as? NSButton }.first { $0.tag == 7 }!
        previous.performClick(nil)
        precondition(prompt.currentPageIndex == 2 && userPages == [1,2])
        print("PASS page bounds, timed stop, scoped speech vocabulary, manual navigation, sync, pause and retake")

        prompt.setTiming(elapsed:17,target:15)
        let saved = LanguageSettings.shared.selection
        for (width,height,font) in [(382,158,32),(550,202,27),(720,275,30)] {
            window.setContentSize(NSSize(width:width,height:height))
            prompt.fontSize = Double(font)
            view.layoutSubtreeIfNeeded()
            precondition(view.subviews.compactMap { $0 as? NSButton }.allSatisfy { view.bounds.contains($0.frame) })
            for lang in [InterfaceLanguage.chinese,.english] {
                LanguageSettings.shared.selection = lang
                prompt.refreshLanguage()
                precondition(previous.accessibilityLabel() == (lang == .chinese ? "上一页" : "Previous page"))
                let data = prompt.snapshot!
                if CommandLine.arguments.count > 1 {
                    let folder = URL(fileURLWithPath:CommandLine.arguments[1])
                    try data.write(to:folder.appendingPathComponent("Slide-\(width)-\(lang.rawValue).png"))
                }
            }
            prompt.setTiming(elapsed:9,target:15)
        }
        LanguageSettings.shared.selection = saved
        prompt.finish()
        prompt.load("Just an ordinary script.")
        prompt.show()
        precondition(!prompt.hasPages && prompt.currentIndex == 0)
        precondition(view.subviews.compactMap { $0 as? NSButton }.count == 7)
        print("PASS snapshots, narrow panel, nonactivating controls and ordinary script reset")
    }
}
