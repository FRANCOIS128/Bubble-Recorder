import AppKit
import Combine
import Speech

/// Derived solely from the edited recording clock and the current script word.
/// Pausing freezes the clock. A retake immediately replaces both inputs.
struct PromptPace {
    enum Advice { case faster, slower, steady, overtime, complete }
    let neededWPM: Int
    let secondsLeft: Int
    let advice: Advice
    let percent: Int

    init(elapsed:Int, target:Int, completed:Int, total:Int, wpm:Double) {
        let done = min(max(0,completed),max(0,total))
        let wordsLeft = max(0,total-done)
        secondsLeft = max(0,target) - max(0,elapsed)
        percent = Int(100 * Double(done) / Double(max(1,total)))
        neededWPM = secondsLeft > 0 ? Int(ceil(Double(wordsLeft)*60/Double(secondsLeft))) : 0
        // Avoid unstable estimates in the first few seconds of speech.
        let pace = elapsed >= 8 && done >= 6 ? Double(done)*60/Double(elapsed) : max(1,wpm)
        let margin = Double(secondsLeft) - Double(wordsLeft)*60/pace
        let tolerance = min(12,max(2,Double(secondsLeft)*0.08))
        if secondsLeft < 0 || (secondsLeft == 0 && wordsLeft > 0) { advice = .overtime }
        else if wordsLeft == 0 { advice = .complete }
        else if margin < -tolerance { advice = .faster }
        else if margin > tolerance { advice = .slower }
        else { advice = .steady }
    }

    var time: String {
        let seconds = abs(secondsLeft)
        let clock = String(format:"%d:%02d",seconds/60,seconds%60)
        return secondsLeft < 0 ? "+" + clock : clock
    }
    var cue: String {
        switch advice {
        case .faster: return L("Speed up", "加快")
        case .slower: return L("Slow down", "放慢")
        case .steady: return L("On pace", "保持")
        case .overtime: return L("Over time", "已超时")
        case .complete: return L("Done", "已读完")
        }
    }
    var short: String { time + "  ·  " + cue }
    var full: String {
        guard secondsLeft > 0, neededWPM > 0 else { return short }
        let rate = neededWPM > 999 ? "999+" : String(neededWPM)
        return L("\(time) left  ·  \(cue)  ·  Aim \(rate) wpm","余 \(time)  ·  \(cue)  ·  建议 \(rate) 词/分")
    }
}

@MainActor
final class Teleprompter: ObservableObject {
    let voice = VoiceTracker()
    let panel = PromptPanel()
    @Published private(set) var script = ScriptText("")
    @Published private(set) var currentPageIndex = 0
    var currentPage: ScriptPage? {
        script.pages.indices.contains(currentPageIndex) ? script.pages[currentPageIndex] : nil
    }
    var hasPages: Bool { !script.pages.isEmpty }
    var onPageChange: ((Int) -> Void)?
    private var activeWords: Range<Int> { currentPage?.wordRange ?? script.words.indices }
    var trackingWords: [String] { hasPages ? Array(script.words[activeWords]) : script.words }
    private var timing: (elapsed:Int,target:Int)?
    // Browser demos can interrupt a slide. Remember the two reading positions
    // separately so a round trip neither skips nor double-counts the demo.
    private struct DemoVisit {
        let slide, demo: Int
        var slideWords, demoWords: Int
    }
    private var visit: DemoVisit?
    private var linearWords: Int {
        progress.index + (status == .end || status == .stillListening ? 1 : 0)
    }
    var pacedWords: Int {
        guard let visit else { return linearWords }
        if currentPageIndex == visit.slide { return linearWords + visit.demoWords }
        if currentPageIndex == visit.demo { return visit.slideWords + linearWords - activeWords.lowerBound }
        return linearWords
    }
    @Published private(set) var visible = false
    @Published private(set) var playing = false
    @Published private var issue: VoiceTracker.Failure?
    var notice: String? { issue?.message }
    @Published var editing = false {
        didSet {
            guard editing != oldValue else { return }
            if editing { pause(); panel.hide() }
            else if visible { show() }
        }
    }
    @Published var voiceMode = false {
        didSet {
            if oldValue != voiceMode {
                pause()
                issue = nil
                if status != .end { status = .normal }
                render()
            }
        }
    }
    @Published var startWithRecording = true
    @Published var fontSize: Double = 27 { didSet { reconfigure() } }
    @Published var opacity: Double = 0.55 { didSet { reconfigure() } }
    @Published var wpm: Double = 135 { didSet { render() } }
    private var progress = PromptProgress()
    private var timer: Timer?
    private var resumeOnRecord = false
    private var resumeAfterPause = false
    private var recordPaused = false
    private enum Status { case normal, end, stillListening, voiceOff, micOff, micChanged }
    private var status = Status.normal
    var microphoneAvailable: () -> Bool = { false }
    var screen: () -> NSScreen? = { NSScreen.screens.first }
    var currentIndex: Int { progress.index }
    var loaded: Bool { !script.words.isEmpty }
    var protectedID: CGWindowID? { visible ? panel.windowID : nil }
    var snapshot: Data? { panel.snapshot() }

    init() {
        panel.onAction = { [weak self] in self?.action($0) }
        panel.onOpacityChange = { [weak self] delta in
            guard let self else { return }
            self.opacity = min(1,max(0.1,self.opacity + delta))
        }
        panel.onSeek = { [weak self] offset in self?.seekCharacter(offset) }
        voice.onWord = { [weak self] index in
            guard let self, self.voiceMode, self.playing, self.loaded else { return }
            let page = self.activeWords
            guard index >= 0, index < page.count else { return }
            self.progress.seek(page.lowerBound+index,count:page.upperBound,now:hostSeconds())
            // Keep listening so the presenter can repeat the last sentence.
            self.status = index == page.count - 1 ? .stillListening : .normal
            self.render()
        }
        voice.onError = { [weak self] _ in
            guard let self else { return }
            self.pause()
            self.issue = self.voice.lastFailure
            self.status = .voiceOff
            self.render()
        }
    }

    func load(_ text:String) {
        guard text != script.text else { return }
        pause()
        visit = nil
        script = ScriptText(text)
        currentPageIndex = 0
        progress.seek(0,count:script.words.count,now:hostSeconds())
        issue = nil
        status = .normal
        if !loaded { hide() } else { reconfigure() }
    }
    func show() {
        guard loaded, let display = screen() else { return }
        visible = true
        configurePage()
        panel.show(on:display)
        render()
    }
    func relocate() {
        if !editing, visible, let display = screen() { panel.show(on:display); render() }
    }
    func hide() {
        pause()
        resumeAfterPause = false
        resumeOnRecord = false
        visible = false
        panel.hide()
    }
    func toggle() { if visible { hide() } else { show() } }
    func action(_ id: Int) {
        guard loaded else { return }
        let sentence = script.sentence(atWord:progress.index)
        switch id {
        case 0:
            if playing { pause() } else { play() }
        case 1,2:
            let next = script.firstWord(inSentence:sentence + (id == 1 ? -1 : 1))
            if activeWords.contains(next) { seek(next) }
        case 3: seek(activeWords.lowerBound)
        case 4: hide()
        case 5: fontSize = max(16,fontSize-2)
        case 6: fontSize = min(60,fontSize+2)
        case 7: previousPage()
        case 8: nextPage()
        default: break
        }
    }
    func play() {
        guard !playing, visible, loaded, !recordPaused else { return }
        if progress.finished || status == .end {
            progress.seek(activeWords.lowerBound,count:activeWords.upperBound,now:hostSeconds())
        }
        status = .normal
        issue = nil
        progress.rebase(at:hostSeconds())
        if voiceMode {
            guard microphoneAvailable() else {
                status = .micOff; issue = .noMic; render(); return
            }
            playing = true
            voice.start(words:trackingWords,at:progress.index-activeWords.lowerBound)
        } else {
            playing = true
            let timer = Timer(timeInterval:1/30,repeats:true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = 0.005
            RunLoop.main.add(timer,forMode:.common)
            self.timer = timer
        }
        render()
    }
    func pause() {
        timer?.invalidate()
        timer = nil
        if playing { voice.stop() }
        playing = false
        render()
    }
    func prepare() {
        visit = nil
        resumeOnRecord = playing || (visible && startWithRecording)
        pause()
    }
    func didStart() {
        recordPaused = false
        if resumeOnRecord { play() }
        resumeOnRecord = false
    }
    func setRecordingPaused(_ paused:Bool) {
        guard paused != recordPaused else { return }
        recordPaused = paused
        if paused { resumeAfterPause = playing; pause() }
        else {
            if resumeAfterPause { play() }
            resumeAfterPause = false
            render()
        }
    }
    func returnToWord(_ index: Int) {
        guard loaded else { return }
        let word = min(max(0,index),script.words.count-1)
        if !activeWords.contains(word), let page = script.pages.firstIndex(where:{ $0.wordRange.contains(word) }) {
            visit = nil
            currentPageIndex = page
            if visible { configurePage() }
        }
        if recordPaused && status == .end { resumeAfterPause = true }
        seek(word)
    }
    func finish() {
        recordPaused = false
        timing = nil
        visit = nil
        hide()
        currentPageIndex = 0
        seek(0)
    }
    func setTiming(elapsed:Int, target:Int) {
        if timing?.elapsed == elapsed && timing?.target == target { return }
        if let timing, elapsed < timing.elapsed { visit = nil }
        if target <= 0, timing == nil { return }
        timing = target > 0 ? (elapsed,target) : nil
        render()
    }

    @discardableResult func previousPage() -> Bool { goToPage(currentPageIndex-1) }
    @discardableResult func nextPage() -> Bool { goToPage(currentPageIndex+1) }
    @discardableResult func goToPage(_ index:Int) -> Bool { navigate(index,manual:true) }
    @discardableResult func syncSlide(_ number:Int) -> Bool {
        if currentPage?.slideNumber == number { return true }
        guard let page = script.pages.firstIndex(where:{ $0.slideNumber == number }) else { return false }
        return navigate(page,manual:false)
    }
    @discardableResult func syncDemo() -> Bool {
        if currentPage?.isDemo == true { return true }
        let pages = script.pages.indices.filter { script.pages[$0].isDemo }
        guard let page = pages.first(where:{ $0 > currentPageIndex }) ?? pages.last else { return false }
        return navigate(page,manual:false)
    }
    private func navigate(_ index:Int, manual:Bool) -> Bool {
        guard script.pages.indices.contains(index) else { return false }
        guard currentPageIndex != index else { return true }
        var offset = 0
        if !manual, let previous = visit, currentPageIndex == previous.demo, index == previous.slide {
            visit?.demoWords = linearWords - activeWords.lowerBound
        } else if !manual, script.pages[index].isDemo, index > currentPageIndex, currentPage?.slideNumber != nil {
            if let previous = visit, previous.slide == currentPageIndex, previous.demo == index {
                offset = min(previous.demoWords, script.pages[index].wordRange.count - 1)
            }
            visit = DemoVisit(slide:currentPageIndex, demo:index, slideWords:linearWords, demoWords:offset)
        } else { visit = nil }
        let continueAfterEnd = status == .end && visible && !editing
        currentPageIndex = index
        if visible { configurePage() }
        seek(activeWords.lowerBound + offset)
        if continueAfterEnd {
            if recordPaused { resumeAfterPause = true }
            else { play() }
        }
        if manual { onPageChange?(index) }
        return true
    }
    func microphoneChanged() {
        if playing && voiceMode { pause(); status = .micChanged; render() }
    }
    private func tick() {
        guard playing, !voiceMode else { return }
        let last = progress.index
        progress.advance(now:hostSeconds(), wpm:wpm, count:activeWords.upperBound)
        if progress.finished { pause(); status = .end; render() }
        else if progress.index != last { render() }
    }
    private func seekCharacter(_ offset:Int) {
        let ranges = script.wordRanges
        let position = min(max(0,offset),currentPage?.textRange.length ?? script.text.utf16.count) +
            (currentPage?.textRange.location ?? 0)
        var lo = activeWords.lowerBound, hi = activeWords.upperBound
        while lo < hi {
            let m = (lo+hi)/2
            if NSMaxRange(ranges[m]) <= position { lo = m+1 } else { hi = m }
        }
        seek(lo)
    }
    private func seek(_ index:Int) {
        status = .normal
        progress.seek(max(activeWords.lowerBound,index),count:activeWords.upperBound,now:hostSeconds())
        if playing && voiceMode { voice.start(words:trackingWords,at:progress.index-activeWords.lowerBound) }
        render()
    }
    private func reconfigure() {
        guard visible else { return }
        configurePage()
        render()
    }
    private func configurePage() {
        let text = currentPage.map { (script.text as NSString).substring(with:$0.textRange) } ?? script.text
        panel.configure(text:text,fontSize:fontSize,opacity:opacity)
    }
    func refreshLanguage() {
        panel.refreshLanguage()
        render()
    }
    private var statusLabel: String {
        if recordPaused { return L("Paused", "已暂停") }
        switch status {
        case .end: return hasPages ? L("Page end", "本页结束") : L("End", "已结束")
        case .stillListening: return hasPages ? L("Page · Listening", "页末 · 聆听中") : L("End · Listening", "稿末 · 聆听中")
        case .voiceOff: return L("Voice off", "跟读已停")
        case .micOff: return L("Mic off", "麦克风已关")
        case .micChanged: return L("Mic changed", "麦克风已切换")
        case .normal:
            if voiceMode { return playing ? L("Listening", "聆听中") : L("Voice", "语音跟读") }
            return L("\(Int(wpm)) wpm", "\(Int(wpm)) 词/分")
        }
    }
    private func render() {
        guard visible, loaded else { return }
        let i = progress.index
        let sentence = script.sentences[script.sentence(atWord:i)]
        let page = currentPage
        let base = page?.textRange.location ?? 0
        func local(_ range:NSRange) -> NSRange { NSRange(location:range.location-base,length:range.length) }
        let pace = timing.map {
            PromptPace(elapsed:$0.elapsed,target:$0.target,
                       completed:pacedWords,
                       total:script.words.count,wpm:wpm)
        }
        let title = page.map { $0.title.isEmpty ? L("Opening", "开场") : $0.title }
            ?? pace.map { L("Script \($0.percent)%", "讲稿 \($0.percent)%") } ?? ""
        panel.guide(title:title,index:currentPageIndex,count:script.pages.count,
                    time:pace?.full ?? "",compact:pace?.short ?? "",
                    warning:pace?.advice == .faster || pace?.advice == .overtime)
        panel.display(sentence:local(sentence),word:local(script.wordRanges[i]),playing:playing,status:statusLabel)
    }
}
