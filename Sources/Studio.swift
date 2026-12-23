import SwiftUI
import Combine
import AVFoundation
import ScreenCaptureKit

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
    var pixelSize: CGSize {
        let mode = CGDisplayCopyDisplayMode(displayID)
        let size = CGSize(width: mode?.pixelWidth ?? Int(frame.width * backingScaleFactor),
                          height: mode?.pixelHeight ?? Int(frame.height * backingScaleFactor))
        if (size.width > size.height) != (frame.width > frame.height) {
            return CGSize(width: size.height, height: size.width)
        }
        return size
    }
}
enum Phase { case setup, preparing, counting, recording, paused, saving, review }
private final class AudioRoute {
    private let lock = NSLock()
    private var target: Recorder?
    var current: Recorder? {
        get { lock.withLock { target } }
        set { lock.withLock { target = newValue } }
    }
}
enum Access: String {
    case screen = "ScreenCapture", camera = "Camera", microphone = "Microphone"
    var displayName: String {
        switch self {
        case .camera: return L("camera", "摄像头")
        case .microphone: return L("microphone", "麦克风")
        case .screen: return L("screen recording", "录屏")
        }
    }
    var media: AVMediaType { self == .camera ? .video : .audio }
    var allowed: Bool {
        self == .screen ? CGPreflightScreenCaptureAccess() : AVCaptureDevice.authorizationStatus(for: media) == .authorized
    }
    func settings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + rawValue) {
            NSWorkspace.shared.open(url)
        }
    }
}
func durationText(_ seconds: Int) -> String {
    let n = max(0, seconds)
    if n < 3600 { return String(format:"%02d:%02d", n/60, n%60) }
    return String(format:"%d:%02d:%02d", n/3600, n/60%60, n%60)
}

@MainActor
final class Studio: ObservableObject {
    let uiCheck = CommandLine.arguments.contains("--ui-check") || CommandLine.arguments.contains("--verify-prompt")
        || CommandLine.arguments.contains("--voice-fixture")
    let prompt = Teleprompter()
    let keys = Shortcuts()
    let bubble = BubbleController()
    private let inputs = Inputs()
    private let portrait = PortraitBlur()
    let follow = PresentationSync()
    private var promptObservation: AnyCancellable?
    private var beforeDemo: (number: Int, word: Int)?
    @Published var followSlides = true {
        didSet { prefs.set(followSlides,forKey:"followSlides"); syncFollowing() }
    }
    @Published var sceneFollowsPage = false {
        didSet { prefs.set(sceneFollowsPage,forKey:"sceneFollowsPage") }
    }
    @Published var eyeContact = false {
        didSet { prefs.set(eyeContact,forKey:"eyeContact"); updateEyes() }
    }
    @Published var eyeStrength = 0.7 {
        didSet { prefs.set(eyeStrength,forKey:"eyeStrength"); updateEyes() }
    }
    private func updateEyes() { portrait.setEyeContact(eyeContact ? eyeStrength : 0) }
    private func syncFollowing() {
        let active = !uiCheck && followSlides && prompt.visible && !prompt.editing && prompt.hasPages
        if !active { beforeDemo = nil }
        follow.setActive(active)
    }
    func selectScene(_ scene:CameraScene?) {
        guard canChange || recording else { return }
        if recording && !cameraReady && scene != .screenOnly { return }
        if let scene { style = bubble.applyScene(scene,current:style) }
        else { style = bubble.leaveScene(current:style) }
    }
    func setCameraVisible(_ visible: Bool) {
        guard wantsCamera, !visible || !recording || cameraReady else { return }
        var next = style
        if visible && bubble.scene == .screenOnly { next = bubble.leaveScene(current:next) }
        next.visible = visible
        style = next
    }
    private func matchCamera() {
        guard sceneFollowsPage, wantsCamera, style.visible, bubble.scene != .screenOnly, let page = prompt.currentPage else { return }
        let scene: CameraScene = page.isDemo ? .demo : .ppt
        if bubble.scene != scene { selectScene(scene) }
    }
    @discardableResult func followSelection(_ selection: PresentationRoute.Selection) -> Bool {
        guard prompt.hasPages, prompt.visible, !prompt.editing else { return false }
        let matched: Bool
        switch selection {
        case .demo:
            let original = prompt.currentPage?.slideNumber
            let index = prompt.currentIndex
            matched = prompt.syncDemo()
            if matched, let original { beforeDemo = (original,index) }
        case .slide(let number):
            let restore = prompt.currentPage?.isDemo == true ? beforeDemo : nil
            matched = prompt.syncSlide(number)
            if matched {
                if let restore, restore.number == number { prompt.returnToWord(restore.word) }
                beforeDemo = nil
            }
        }
        if matched { matchCamera() }
        return matched
    }
    private var mouseMonitor: Any?
    @Published var autoZoom = false { didSet { prefs.set(autoZoom,forKey:"autoZoom") } }
    @Published var clickRings = false { didSet { prefs.set(clickRings,forKey:"clickRings") } }
    @Published var zoomFactor = 1.5 { didSet { prefs.set(zoomFactor,forKey:"zoomFactor") } }
    @Published var voiceEnhancement = false { didSet { prefs.set(voiceEnhancement,forKey:"voiceEnhancement") } }
    @Published var backgroundBlur = false {
        didSet {
            prefs.set(backgroundBlur,forKey:"backgroundBlur")
            portrait.setEnabled(backgroundBlur)
        }
    }
    @Published var postProcessing = false
    var effectsEnabled: Bool { autoZoom || clickRings || (voiceEnhancement && wantsMic) || ((backgroundBlur || eyeContact) && wantsCamera) }
    private let frames = Frames()
    private let route = AudioRoute()
    private let prefs = UserDefaults.standard
    private var activity: NSObjectProtocol?
    private var clock: RecordingClock?
    private var timer: Timer?
    private var expiry = 0.0
    private var previewing = false
    private var generation = 0
    private var lastCamera = "", lastMic = ""
    private var lastRemaining = 0
    private var check = CaptureCheck()
    private var timeline = RetakeTimeline()
    private var bookmarks = WordHistory()
    private var undoPoint: (timeline:RetakeTimeline, word:Int)?
    // Freeze the conditions that triggered the warning, not the language it
    // was shown in. New microphone samples must not dismiss the pending choice.
    private struct PendingCheck {
        let signal: CaptureCheck
        let time: Double
        let enabled: Bool
        let muted: Bool
        let lowSpace: Bool

        var message: String? {
            var warnings = [String]()
            if let audio = signal.audioWarning(at:time, enabled:enabled, muted:muted) { warnings.append(audio) }
            if lowSpace {
                warnings.append(L("Space may run out before your target or while joining a retake. Consider another folder.",
                                  "可用空间可能不足以录到目标时长或合并重录片段。建议换一个文件夹。"))
            }
            return warnings.isEmpty ? nil : warnings.joined(separator:"\n\n")
        }
    }
    @Published private var pendingCheck: PendingCheck?
    var preflightWarning: String? { pendingCheck?.message }
    @Published private(set) var canUndoRetake = false
    @Published private(set) var edited = false
    @Published var avoidPointer = true {
        didSet {
            prefs.set(avoidPointer,forKey:"avoidPointer")
            bubble.avoidsPointer = recording && avoidPointer
        }
    }
    @Published var retakeSeconds = 5 { didSet { prefs.set(retakeSeconds,forKey:"retakeSeconds") } }
    private var recorder: Recorder?
    private var captureSize: MovieSize?
    private var player: AVPlayer?
    var video: AVPlayer? { player }
    var present: (() -> Void)?
    var dismiss: (() -> Void)?
    var hud: ((NSScreen?) -> Void)?
    var finished: (() -> Void)?
    @Published var phase = Phase.setup
    @Published var remaining = 3
    @Published var elapsed = 0
    @Published private var reminderSeconds: Int?
    var reminder: String {
        guard let seconds = reminderSeconds else { return "" }
        return L("\(seconds)s left", "剩余 \(seconds) 秒")
    }
    @Published var issue: String?
    @Published var permission: Access?
    @Published var file: URL?
    @Published private(set) var output = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Desktop/Bubble Recordings", isDirectory: true)
    @Published var display: CGDirectDisplayID = 0 { didSet { updateBubble(); prompt.relocate(); prefs.set(Int(display), forKey:"display") } }
    @Published var screens = NSScreen.screens
    @Published var cameras = [AVCaptureDevice]()
    @Published var mics = [AVCaptureDevice]()
    @Published var camera = "" { didSet { prefs.set(camera,forKey:"camera"); configure() } }
    @Published var mic = "" { didSet { prefs.set(mic,forKey:"mic"); configure() } }
    @Published var style = BubbleStyle() { didSet { saveStyle(); updateBubble() } }
    @Published var native = false { didSet { prefs.set(native,forKey:"native") } }
    @Published var cursor = true { didSet { prefs.set(cursor,forKey:"cursor") } }
    @Published var countdown = true { didSet { prefs.set(countdown,forKey:"countdown") } }
    @Published var system = false { didSet { prefs.set(system,forKey:"system") } }
    @Published var target = 300 { didSet { prefs.set(target,forKey:"target") } }
    @Published var muted = false { didSet { recorder?.mute(muted) } }
    @Published var level: Float = 0
    @Published var cameraReady = false
    @Published var micReady = false
    @Published var screenGranted = false
    @Published var cameraGranted = false
    @Published var micGranted = false
    @Published var showHUD = true { didSet { prefs.set(showHUD,forKey:"hud"); refreshHUD() } }

    var audioWarning: String? {
        check.audioWarning(at:hostSeconds(), enabled:wantsMic, muted:muted)
    }

    var recording: Bool { phase == .recording || phase == .paused }
    var screen: NSScreen? { screens.first { $0.displayID == display } }
    var size: MovieSize? {
        guard let screen else { return nil }
        return MovieSize(points: screen.frame.size, pixels: screen.pixelSize, native: native)
    }
    var wantsCamera: Bool { camera != "off" }
    private var needsCamera: Bool { wantsCamera && style.visible }
    var wantsMic: Bool { mic != "off" }
    var canChange: Bool { phase == .setup }
    var timeText: String { durationText(elapsed) }
    var recordLabel: String {
        switch phase {
        case .counting: return L("Cancel Countdown  ·  \(remaining)", "取消倒计时  ·  \(remaining)")
        case .preparing: return L("Preparing…", "正在准备…")
        case .saving: return edited ? L("Joining takes…", "正在合并重录片段…") : L("Saving…", "正在保存…")
        case .recording, .paused: return L("Stop Recording", "停止录制")
        default: return L("Start Recording", "开始录制")
        }
    }

    init() {
        prefs.register(defaults:["eyeStrength":0.7,"followSlides":true,"countdown":true,"cursor":true,"hud":true,"mirror":true,"shadow":true,
                                 "zoomFactor":1.5,"avoidPointer":true,"retakeSeconds":5,"diameter":176.0,"border":3.0,"target":300])
        if let path = prefs.string(forKey:"output") { output = URL(fileURLWithPath:path, isDirectory:true) }
        avoidPointer = prefs.bool(forKey:"avoidPointer")
        let seconds = prefs.integer(forKey:"retakeSeconds")
        retakeSeconds = [5,10,15].contains(seconds) ? seconds : 5
        eyeStrength = min(1,max(0.1,prefs.double(forKey:"eyeStrength")))
        eyeContact = prefs.bool(forKey:"eyeContact")
        followSlides = prefs.bool(forKey:"followSlides")
        sceneFollowsPage = prefs.bool(forKey:"sceneFollowsPage")
        updateEyes()
        autoZoom = prefs.bool(forKey:"autoZoom")
        clickRings = prefs.bool(forKey:"clickRings")
        zoomFactor = min(2,max(1.25,prefs.double(forKey:"zoomFactor")))
        voiceEnhancement = prefs.bool(forKey:"voiceEnhancement")
        backgroundBlur = prefs.bool(forKey:"backgroundBlur")
        portrait.setEnabled(backgroundBlur)
        cursor = prefs.bool(forKey:"cursor")
        native = prefs.bool(forKey:"native")
        countdown = prefs.bool(forKey:"countdown")
        system = prefs.bool(forKey:"system")
        target = prefs.integer(forKey:"target")
        showHUD = prefs.bool(forKey:"hud")
        var s = BubbleStyle()
        s.diameter = min(400,max(80,prefs.double(forKey:"diameter")))
        s.border = min(12,max(0,prefs.double(forKey:"border")))
        s.mirror = prefs.bool(forKey:"mirror")
        s.shadow = prefs.bool(forKey:"shadow")
        if let c = prefs.array(forKey:"color") as? [Double], c.count == 3 {
            s.color = NSColor(srgbRed:c[0], green:c[1], blue:c[2], alpha:1)
        }
        style = s
        let saved = CGDirectDisplayID(truncatingIfNeeded:prefs.integer(forKey:"display"))
        display = NSScreen.screens.first { $0.displayID == saved }?.displayID ?? CGMainDisplayID()
        camera = prefs.string(forKey:"camera") ?? ""
        mic = prefs.string(forKey:"mic") ?? ""
        prompt.screen = { [weak self] in self?.screen }
        prompt.microphoneAvailable = { [weak self] in
            guard let self else { return false }
            return self.wantsMic && self.micGranted && !self.mic.isEmpty
        }
        bubble.onMove = { [weak self] _ in self?.syncPlacement() }
        bubble.onResize = { [weak self] d in self?.style.diameter = d }
        bubble.onHide = { [weak self] in self?.style.visible = false }
        // Actions 7–10 are the legacy undo and menu-only retake commands.
        keys.onAction = { [weak self] i in self?.action(i < 7 ? i : i+4) }
        follow.onSelection = { [weak self] in self?.followSelection($0) ?? false }
        follow.allowRequest = { [weak self] in self?.canChange == true }
        follow.canPoll = { [weak self] in self?.canChange == true || self?.phase == .recording }
        prompt.onPageChange = { [weak self] _ in
            self?.beforeDemo = nil
            self?.matchCamera()
        }
        // Diagnostics own their own start/stop cycle. A queued visibility
        // notification must not cancel a manually started presentation check.
        if !uiCheck {
            promptObservation = prompt.$visible.combineLatest(prompt.$editing, prompt.$script)
                .receive(on:DispatchQueue.main).sink { [weak self] _ in self?.syncFollowing() }
        }
        inputs.onScreen = { [frames] buffer, _ in frames.set(screen:buffer) }
        inputs.onCamera = { [weak self,frames,portrait] buffer, t, id in
            portrait.submit(buffer,time:t,id:id) { [weak self,frames] image, time, cameraID in
                guard frames.receive(image,time:time,from:cameraID) else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.previewing, self.lastCamera == cameraID,
                          let latest = frames.latest.1 else { return }
                    if !self.cameraReady { self.cameraReady = true; self.updateBubble() }
                    self.bubble.showFrame(latest)
                }
            }
        }
        inputs.onMic = { [weak self,frames,route,voice=prompt.voice] buffer, t, id in
            guard frames.receiveMic(time:t,from:id) else { return }
            voice.append(buffer)
            route.current?.audio(buffer,host:t,microphone:true)
            let value = AudioMixer.level(buffer)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.previewing, self.lastMic == id, self.wantsMic else { return }
                self.check.observe(value, at:t)
                if !self.micReady { self.micReady = true }
                let shown = self.muted ? 0 : max(value, self.level * 0.90)
                if abs(self.level-shown) > 0.025 || shown == 0 && self.level > 0 { self.level = shown }
            }
        }
        inputs.onSystem = { [route] sample, t in route.current?.audio(sample,host:t,microphone:false) }
        inputs.onCameraError = { [weak self] message in
            guard let self else { return }
            self.cameraReady = false
            self.updateBubble()
            if self.needsCamera { self.failure(message) }
        }
        inputs.onError = { [weak self] message in self?.failure(message) }
    }

    var diagnostic: String {
        let ts = frames.timestamps
        return "camera=\(cameraReady) mic=\(micReady) level=\(level) sources=\(cameras.count)/\(mics.count) age=\(hostSeconds()-ts.face)/\(hostSeconds()-ts.mic) panel=\(bubble.active) issue=\(issue ?? "-")"
    }

    func refresh() {
        let previous = screens.first { $0.displayID == display }?.frame
        screens = NSScreen.screens
        if screen?.frame != previous { prompt.relocate() }
        if !canChange {
            if recording, let old = captureSize,
               size?.points != old.points || size?.width != old.width || size?.height != old.height {
                failure(L("Display configuration changed. Recording has been stopped to protect the framing.", "显示器配置已变化。为避免画面错位，录制已停止。"))
            }
            updateBubble()
            return
        }
        if screen == nil { display = screens.first?.displayID ?? 0 }
        guard !uiCheck else { return }
        screenGranted = Access.screen.allowed
        cameraGranted = Access.camera.allowed
        micGranted = Access.microphone.allowed
        cameras = Inputs.cameras
        mics = Inputs.microphones
        if wantsCamera && !cameras.contains(where: { $0.uniqueID == camera }) {
            camera = cameras.first?.uniqueID ?? ""
        }
        if wantsMic && !mics.contains(where: { $0.uniqueID == mic }) {
            mic = mics.first?.uniqueID ?? ""
        }
        configure()
    }

    func setup() {
        player?.pause()
        player = nil
        file = nil
        resetRetakes()
        phase = .setup
        previewing = true
        refresh()
    }
    func releaseDevices() {
        stopMonitoringClicks()
        portrait.reset()
        follow.setActive(false)
        prompt.finish()
        previewing = false
        lastCamera = ""; lastMic = ""
        inputs.configure(camera:nil,mic:nil)
        frames.select(camera:"",mic:"")
        check = CaptureCheck()
        cameraReady = false; micReady = false; level = 0
        bubble.close()
    }
    func configure() {
        guard !uiCheck, previewing, canChange else { return }
        let camID = cameraGranted && wantsCamera ? camera : ""
        let micID = micGranted && wantsMic ? mic : ""
        frames.select(camera:camID,mic:micID)
        if camID != lastCamera {
            portrait.reset()
            lastCamera = camID
            cameraReady = false
            bubble.close()
        }
        if micID != lastMic {
            prompt.microphoneChanged()
            check = CaptureCheck()
            lastMic = micID
            level = 0; micReady = false
        }
        inputs.configure(camera:camID.isEmpty ? nil : camID,mic:micID.isEmpty ? nil : micID)
        updateBubble()
    }
    private func saveStyle() {
        if bubble.scene == nil { prefs.set(Double(style.diameter), forKey:"diameter") }
        prefs.set(Double(style.border), forKey:"border")
        prefs.set(style.shadow, forKey:"shadow")
        prefs.set(style.mirror, forKey:"mirror")
        let c = style.color.usingColorSpace(.sRGB) ?? .white
        prefs.set([c.redComponent,c.greenComponent,c.blueComponent], forKey:"color")
    }
    private var effectiveStyle: BubbleStyle {
        var s = style
        s.visible = s.visible && wantsCamera && cameraReady && previewing
        return s
    }
    func syncPlacement() {
        frames.set(placement:bubble.placement)
    }
    func updateBubble() {
        guard let screen, previewing else { return }
        bubble.update(screen:screen,style:effectiveStyle)
        syncPlacement()
    }
    func refreshHUD() { hud?(showHUD && recording ? screen : nil) }

    @discardableResult
    func request(_ access: Access) async -> Bool {
        guard !uiCheck else { return false }
        if !access.allowed {
            if access == .screen { _ = CGRequestScreenCaptureAccess() }
            else if AVCaptureDevice.authorizationStatus(for:access.media) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for:access.media)
            }
        }
        let allowed = access.allowed
        if !allowed && !CommandLine.arguments.contains("--check-access") {
            permission = access
            issue = access == .screen ? L("Allow screen recording in System Settings. If macOS asks, quit and reopen Bubble Recorder.", "请在系统设置中允许录屏。如果 macOS 提示需要重新启动应用，请退出并重新打开 Bubble Recorder。") :
                L("Allow \(access.displayName) access in System Settings, or select Off for this device.", "请在系统设置中允许访问\(access.displayName)，或在设备菜单中选择“关闭”。")
        }
        if canChange { refresh() }
        return allowed
    }
    func action(_ i: Int) {
        guard !prompt.editing, !postProcessing else { return }
        switch i {
        case 0: if recording { stop() } else if phase == .counting { cancel() } else if phase == .review { setup(); begin() } else if canChange { begin() }
        case 1: pause()
        case 2: setCameraVisible(!style.visible)
        case 3: if wantsMic { muted.toggle() }
        case 4:
            guard (canChange || recording), prompt.loaded else { return }
            if !previewing { setup() }
            prompt.toggle()
        case 5: if prompt.visible { prompt.action(0) }
        case 6: retake(retakeSeconds)
        case 7: undoRetake()
        case 8,9,10: retake((i-7)*5)
        case 11...14:
            guard wantsCamera else { return }
            selectScene(CameraScene.allCases[i-11])
        case 15...17:
            guard prompt.visible, prompt.hasPages, canChange || recording else { return }
            if i == 15 { prompt.previousPage() }
            if i == 16 { prompt.nextPage() }
            if i == 17 { followSelection(.demo) }
        default: break
        }
    }
    func begin() {
        guard canChange, !uiCheck, !prompt.editing, !postProcessing else { return }
        if !previewing { setup(); present?() }
        resetRetakes()
        if prompt.visible { matchCamera() }
        prompt.prepare()
        generation += 1
        let token = generation
        phase = .preparing
        issue = nil; permission = nil
        Task {
            guard await request(.screen),
                  token == generation else { resetIfNeeded(token); return }
            if needsCamera, !(await request(.camera)) { resetIfNeeded(token); return }
            if wantsMic, !(await request(.microphone)) { resetIfNeeded(token); return }
            guard token == generation else { return }
            phase = .setup
            refresh()
            guard let screen, let size else { issue = L("Choose an available display.", "请选择可用的显示器。"); return }
            guard (!needsCamera || !camera.isEmpty) && (!wantsMic || !mic.isEmpty) else {
                issue = L("No device found. Connect it or select Off in the device menu.", "找不到设备。请连接设备，或在设备菜单中选择“关闭”。"); return
            }
            captureSize = size
            phase = .preparing
            do {
                try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
                guard FileManager.default.isWritableFile(atPath:output.path) else { throw RecorderError(L("Choose a writable save folder.", "请选择有写入权限的文件夹。")) }
                let space = CaptureCheck.storage(free:try CaptureCheck.available(at:output),
                                                 bitrate:size.videoBitrate,target:target)
                guard space != .blocked else {
                    throw RecorderError(L("Less than 100 MB available. Choose a folder with more free space.", "可用空间不足 100 MB。请选择空间更充足的文件夹。"))
                }
                frames.set(screen:nil)
                try await inputs.startScreen(display:display,width:size.width,height:size.height,cursor:cursor,systemAudio:system,promptWindow:prompt.protectedID)
                let waitStart = hostSeconds()
                for _ in 0..<150 {
                    guard token == generation else { return }
                    let t = hostSeconds(), times = frames.timestamps
                    if frames.latest.0 != nil && (!needsCamera || (cameraReady && abs(t - times.face) < 2))
                        && (!wantsMic || (micReady && abs(t - times.mic) < 2
                            && (muted || audioWarning == nil || t - waitStart > 1.5))) { break }
                    try await Task.sleep(nanoseconds:50_000_000)
                }
                guard token == generation else { return }
                try requireStreams()
                let pending = PendingCheck(signal:check, time:hostSeconds(), enabled:wantsMic,
                                           muted:muted, lowSpace:space == .low)
                if pending.message != nil {
                    pendingCheck = pending
                    present?()
                    while pendingCheck != nil && generation == token {
                        try await Task.sleep(nanoseconds:100_000_000)
                    }
                    guard token == generation else { return }
                }
                if countdown {
                    phase = .counting
                    for count in [3,2,1] {
                        remaining = count
                        try await Task.sleep(nanoseconds:1_000_000_000)
                        guard generation == token else { return }
                    }
                }
                guard self.screen?.frame == screen.frame, self.size?.points == size.points else { throw RecorderError(L("Display changed. Try again.", "显示器已变化，请重试。")) }
                try requireStreams()
                try monitorClicks(on:screen.displayID)
                let pointer = PointerEffects(zoom:autoZoom ? zoomFactor : 1,rings:clickRings)
                let movie = try Recorder(directory:output, size:size, frames:frames, audio:wantsMic || system,
                                         enhanceVoice:voiceEnhancement && wantsMic, effects:pointer)
                movie.onError = { [weak self] reason in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == token else { return }
                        self.failure(reason)
                    }
                }
                bubble.prepareForCapture()
                syncPlacement()
                let start = try movie.start(muted:muted)
                recorder = movie
                route.current = movie
                clock = RecordingClock(start:start)
                lastRemaining = target+1; reminderSeconds = nil; elapsed = 0
                phase = .recording
                bubble.avoidsPointer = avoidPointer
                activity = ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.idleDisplaySleepDisabled],reason:L("Recording presentation", "正在录制演示"))
                dismiss?()
                prompt.setTiming(elapsed:0,target:target)
                prompt.didStart()
                bookmarks.note(prompt.currentIndex,at:0)
                refreshHUD()
                let timer = Timer(timeInterval:0.2,repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
                self.timer = timer
                RunLoop.main.add(timer,forMode:.common)
            } catch {
                if token == generation { failure(error.localizedDescription) }
            }
        }
    }
    // A global mouse monitor only receives other apps' events. Interacting with
    // our prompter, floating controls or draggable camera cannot trigger a zoom.
    private func monitorClicks(on screenID: CGDirectDisplayID) throws {
        stopMonitoringClicks()
        guard autoZoom || clickRings else { return }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                let screens = NSScreen.screens
                guard let self, self.phase == .recording, let location = event.cgEvent?.location,
                      let top = screens.first?.frame.maxY,
                      let display = screens.first(where:{ $0.displayID == screenID })?.frame,
                      let point = PointerEffects.normalized(location,mainTop:top,display:display) else { return }
                self.recorder?.click(point,at:hostSeconds())
            }
        }
        if mouseMonitor == nil {
            throw RecorderError(L("Mouse events unavailable. Turn off click effects and try again.",
                                  "无法获取鼠标事件。请关闭鼠标效果再试。"))
        }
    }
    private func stopMonitoringClicks() {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor); self.mouseMonitor = nil }
    }
    private func requireStreams() throws {
        let now = hostSeconds(), times = frames.timestamps
        if let problem = check.problem(cameraMissing:needsCamera && (!cameraReady || abs(now - times.face) >= 2),
                                       microphoneMissing:wantsMic && (!micReady || abs(now - times.mic) >= 2),
                                       displayReady:frames.latest.0 != nil) {
            throw RecorderError(problem)
        }
    }

    func resolveCheck(_ proceed: Bool) {
        guard phase == .preparing, pendingCheck != nil else { return }
        pendingCheck = nil
        if !proceed { cancel() }
    }

    private func resetIfNeeded(_ token: Int) {
        if generation == token { phase = .setup; refresh(); present?() }
    }
    private func tick() {
        guard let clock, recording else { return }
        let t = hostSeconds()
        let times = frames.timestamps
        if wantsMic && t - times.mic > 5 { failure(L("Microphone input stopped. Check the device before continuing.", "麦克风输入已中断。请检查设备后再继续。")); return }
        if needsCamera && t - times.face > 5 { failure(L("Camera input stopped. Reconnect the device before continuing.", "摄像头输入已中断。请重新连接设备后再继续。")); return }
        let sourceTime = clock.time(at:t)
        if phase == .recording { bookmarks.note(prompt.currentIndex,at:sourceTime) }
        let seconds = timeline.frames(at:sourceTime) / 30
        if seconds != elapsed { elapsed = seconds }
        prompt.setTiming(elapsed:elapsed,target:target)
        let remain = target - elapsed
        if target > 0, let threshold = [10,30].first(where: { lastRemaining > $0 && remain <= $0 }) {
            reminderSeconds = threshold
            expiry = t+3
            hud?(screen)
        }
        lastRemaining = remain
        if reminderSeconds != nil && t >= expiry { reminderSeconds = nil; refreshHUD() }
    }
    private func resetRetakes() {
        timeline = RetakeTimeline()
        bookmarks = WordHistory()
        undoPoint = nil
        canUndoRetake = false
        edited = false
    }

    func retake(_ seconds: Int) {
        guard recording, [5,10,15].contains(seconds), let clock,
              timeline.frames(at:clock.time(at:hostSeconds())) > 0 else { return }
        if phase == .recording { pause() }
        guard let raw = self.clock?.time(at:hostSeconds()) else { return }
        if undoPoint == nil { undoPoint = (timeline, prompt.currentIndex) }
        canUndoRetake = true
        let start = timeline.rewind(seconds:seconds, at:raw)
        if let index = bookmarks.index(at:start) { prompt.returnToWord(index) }
        updateCut(at:raw)
    }

    func undoRetake() {
        guard phase == .paused, let undoPoint, let clock else { return }
        timeline = undoPoint.timeline
        prompt.returnToWord(undoPoint.word)
        self.undoPoint = nil
        canUndoRetake = false
        updateCut(at:clock.time(at:hostSeconds()))
    }

    private func updateCut(at raw: Double) {
        if prompt.visible { matchCamera() }
        edited = !timeline.cuts.isEmpty
        elapsed = timeline.frames(at:raw) / 30
        prompt.setTiming(elapsed:elapsed,target:target)
        lastRemaining = target - elapsed
        reminderSeconds = nil
        if canUndoRetake { hud?(screen) } else { refreshHUD() }
    }

    func pause() {
        guard recording else { return }
        if phase == .paused {
            bubble.prepareForCapture()
            syncPlacement()
        }
        let t = hostSeconds()
        clock?.toggle(at:t)
        recorder?.togglePause(at:t)
        phase = phase == .paused ? .recording : .paused
        prompt.setRecordingPaused(phase == .paused)
        if phase == .recording {
            undoPoint = nil
            canUndoRetake = false
            if let clock { bookmarks.note(prompt.currentIndex,at:clock.time(at:t)) }
            refreshHUD()
        }
    }
    func cancel(closing: Bool = false) {
        guard phase == .counting || phase == .preparing else { return }
        generation += 1
        pendingCheck = nil
        phase = .saving
        stopMonitoringClicks()
        Task {
            await inputs.stopScreen()
            frames.set(screen:nil)
            phase = .setup
            if closing { releaseDevices() } else { refresh(); present?() }
            finished?()
        }
    }
    func failure(_ message: String) {
        issue = message
        if recording { stop() }
        else if phase == .preparing || phase == .counting { cancel() }
        else if phase == .setup { present?() }
    }
    func stop() {
        guard recording, let recorder else { return }
        let t = hostSeconds()
        phase = .saving
        stopMonitoringClicks()
        route.current = nil
        prompt.finish()
        timer?.invalidate(); timer = nil
        hud?(nil)
        previewing = false
        bubble.close()
        inputs.configure(camera:nil,mic:nil)
        let plan = timeline
        let end = RetakeTimeline.frame(clock?.time(at:t) ?? 0)
        let hasCuts = !plan.cuts.isEmpty
        let destination = recorder.paths.final
        if hasCuts { present?() }
        recorder.finish(at:t,keepSource:hasCuts) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.inputs.stopScreen()
                self.releaseDevices()
                self.frames.set(screen:nil)
                self.recorder = nil
                do {
                    let source = try result.get()
                    let file = hasCuts ? try await RetakeExporter.finish(source:source,final:destination,timeline:plan,end:end) : source
                    self.review(file)
                } catch {
                    self.phase = .setup
                    self.issue = error.localizedDescription
                    self.present?()
                }
                if let activity = self.activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
                self.finished?()
            }
        }
    }
    func openMovie() {
        guard canChange || phase == .review, !prompt.editing, !postProcessing else { return }
        player?.pause()
        postProcessing = true
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.directoryURL = output
        panel.prompt = L("Open", "打开")
        guard panel.runModal() == .OK, let url = panel.url else { postProcessing = false; return }
        Task {
            defer { postProcessing = false }
            do {
                let asset = AVURLAsset(url:url)
                guard try await asset.load(.isPlayable), try await !asset.loadTracks(withMediaType:.video).isEmpty else {
                    throw RecorderError(L("Choose a playable MP4 video.", "请选择可播放的 MP4 视频。"))
                }
                showCopy(url)
            } catch { issue = error.localizedDescription }
        }
    }
    func showCopy(_ url: URL) {
        resetRetakes()
        review(url)
    }
    func review(_ url: URL) {
        player?.pause()
        releaseDevices()
        file = url
        player = AVPlayer(url:url)
        phase = .review
        present?()
    }
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.prompt = L("Choose", "选择")
        if panel.runModal() == .OK, let url = panel.url {
            // A launch-time override must never become the user's default folder.
            output = url
            prefs.set(url.path, forKey:"output")
        }
    }
    func recover() {
        let panel = NSOpenPanel()
        panel.directoryURL = output
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.message = L("Choose a .partial.mp4 recording. A new file will be saved alongside it.", "请选择一个 .partial.mp4 录像。恢复的文件将保存在同一文件夹。")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let dest = try MoviePaths(directory:url.deletingLastPathComponent())
            let asset = AVURLAsset(url:url)
            guard let export = AVAssetExportSession(asset:asset,presetName:AVAssetExportPresetPassthrough) else {
                throw RecorderError(L("No complete fragments found.", "找不到完整的视频片段。"))
            }
            export.outputFileType = .mp4
            export.outputURL = dest.final
            phase = .saving
            Task {
                await export.export()
                if export.status == .completed { review(dest.final) }
                else { phase = .setup; issue = export.error?.localizedDescription ?? L("No readable video fragments.", "没有可读取的视频片段。") }
                finished?()
            }
        } catch { issue = error.localizedDescription }
    }
}
