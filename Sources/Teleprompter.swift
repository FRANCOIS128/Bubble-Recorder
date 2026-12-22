import AppKit
import Combine
import Speech

@MainActor
final class Teleprompter: ObservableObject {
    let voice = VoiceTracker()
    let panel = PromptPanel()
    @Published private(set) var script = ScriptText("")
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
            self.progress.seek(index,count:self.script.words.count,now:hostSeconds())
            // Keep listening so the presenter can repeat the last sentence.
            self.status = index == self.script.words.count - 1 ? .stillListening : .normal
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
        script = ScriptText(text)
        progress.seek(0,count:script.words.count,now:hostSeconds())
        issue = nil
        status = .normal
        if !loaded { hide() } else { reconfigure() }
    }
    func show() {
        guard loaded, let display = screen() else { return }
        visible = true
        panel.configure(text:script.text,fontSize:fontSize,opacity:opacity)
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
        case 1: seek(script.firstWord(inSentence:sentence-1))
        case 2: seek(script.firstWord(inSentence:sentence+1))
        case 3: seek(0)
        case 4: hide()
        case 5: fontSize = max(16,fontSize-2)
        case 6: fontSize = min(60,fontSize+2)
        default: break
        }
    }
    func play() {
        guard !playing, visible, loaded, !recordPaused else { return }
        if progress.finished || status == .end { progress.seek(0,count:script.words.count,now:hostSeconds()) }
        status = .normal
        issue = nil
        progress.rebase(at:hostSeconds())
        if voiceMode {
            guard microphoneAvailable() else {
                status = .micOff; issue = .noMic; render(); return
            }
            playing = true
            voice.start(words:script.words,at:progress.index)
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
        resumeOnRecord = playing || (visible && startWithRecording)
        pause()
    }
    func didStart() {
        recordPaused = false
        if resumeOnRecord { play() }
        resumeOnRecord = false
    }
    func setRecordingPaused(_ paused:Bool) {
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
        if recordPaused && status == .end { resumeAfterPause = true }
        seek(index)
    }
    func finish() {
        recordPaused = false
        hide()
        seek(0)
    }
    func microphoneChanged() {
        if playing && voiceMode { pause(); status = .micChanged; render() }
    }
    private func tick() {
        guard playing, !voiceMode else { return }
        let last = progress.index
        progress.advance(now:hostSeconds(), wpm:wpm, count:script.words.count)
        if progress.finished { pause(); status = .end; render() }
        else if progress.index != last { render() }
    }
    private func seekCharacter(_ offset:Int) {
        let ranges = script.wordRanges
        var lo = 0, hi = ranges.count
        while lo < hi {
            let m = (lo+hi)/2
            if NSMaxRange(ranges[m]) <= offset { lo = m+1 } else { hi = m }
        }
        seek(lo)
    }
    private func seek(_ index:Int) {
        status = .normal
        progress.seek(index,count:script.words.count,now:hostSeconds())
        if playing && voiceMode { voice.start(words:script.words,at:progress.index) }
        render()
    }
    private func reconfigure() {
        guard visible else { return }
        panel.configure(text:script.text,fontSize:fontSize,opacity:opacity)
        render()
    }
    func refreshLanguage() {
        panel.refreshLanguage()
        render()
    }
    private var statusLabel: String {
        if recordPaused { return L("Paused", "已暂停") }
        switch status {
        case .end: return L("End", "已结束")
        case .stillListening: return L("End · Listening", "稿末 · 聆听中")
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
        panel.display(sentence:sentence,word:script.wordRanges[i],playing:playing,status:statusLabel)
    }
}
