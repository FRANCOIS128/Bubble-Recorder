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
    @Published private(set) var notice: String?
    @Published var editing = false {
        didSet {
            guard editing != oldValue else { return }
            if editing { pause(); panel.hide() }
            else if visible { show() }
        }
    }
    @Published var voiceMode = false {
        didSet { if oldValue != voiceMode { pause(); notice = nil; render() } }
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
    private var status = ""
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
            self.status = index == self.script.words.count - 1 ? "End · Listening" : ""
            self.render()
        }
        voice.onError = { [weak self] message in
            self?.pause()
            self?.notice = message
            self?.status = "Voice off"
            self?.render()
        }
    }

    func load(_ text:String) {
        guard text != script.text else { return }
        pause()
        script = ScriptText(text)
        progress.seek(0,count:script.words.count,now:hostSeconds())
        notice = nil
        status = ""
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
        if progress.finished || status == "End" { progress.seek(0,count:script.words.count,now:hostSeconds()) }
        status = ""
        notice = nil
        progress.rebase(at:hostSeconds())
        if voiceMode {
            guard microphoneAvailable() else {
                status = "Mic off"; notice = "Enable a microphone to follow your speech."; render(); return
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
        if recordPaused && status == "End" { resumeAfterPause = true }
        seek(index)
    }
    func finish() {
        recordPaused = false
        hide()
        seek(0)
    }
    func microphoneChanged() {
        if playing && voiceMode { pause(); status = "Mic changed"; render() }
    }
    private func tick() {
        guard playing, !voiceMode else { return }
        let last = progress.index
        progress.advance(now:hostSeconds(), wpm:wpm, count:script.words.count)
        if progress.finished { pause(); status = "End"; render() }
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
        status = ""
        progress.seek(index,count:script.words.count,now:hostSeconds())
        if playing && voiceMode { voice.start(words:script.words,at:progress.index) }
        render()
    }
    private func reconfigure() {
        guard visible else { return }
        panel.configure(text:script.text,fontSize:fontSize,opacity:opacity)
        render()
    }
    private func render() {
        guard visible, loaded else { return }
        let i = progress.index
        let sentence = script.sentences[script.sentence(atWord:i)]
        let pace = voiceMode ? (playing ? "Listening" : "Voice") : "\(Int(wpm)) wpm"
        let label = recordPaused ? "Paused" : status.isEmpty ? pace : status
        panel.display(sentence:sentence,word:script.wordRanges[i],playing:playing,status:label)
    }
}
