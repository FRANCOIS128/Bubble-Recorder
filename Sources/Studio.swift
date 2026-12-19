import SwiftUI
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
    @Published var reminder = ""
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

    var recording: Bool { phase == .recording || phase == .paused }
    var screen: NSScreen? { screens.first { $0.displayID == display } }
    var size: MovieSize? {
        guard let screen else { return nil }
        return MovieSize(points: screen.frame.size, pixels: screen.pixelSize, native: native)
    }
    var wantsCamera: Bool { camera != "off" }
    var wantsMic: Bool { mic != "off" }
    var canChange: Bool { phase == .setup }
    var timeText: String { durationText(elapsed) }
    var recordLabel: String {
        switch phase {
        case .counting: return "Cancel Countdown  ·  \(remaining)"
        case .preparing: return "Preparing…"
        case .saving: return "Saving…"
        case .recording, .paused: return "Stop Recording"
        default: return "Start Recording"
        }
    }

    init() {
        prefs.register(defaults:["countdown":true,"cursor":true,"hud":true,"mirror":true,"shadow":true,
                                 "diameter":176.0,"border":3.0,"target":300])
        if let path = prefs.string(forKey:"output") { output = URL(fileURLWithPath:path, isDirectory:true) }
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
        keys.onAction = { [weak self] i in self?.action(i) }
        inputs.onScreen = { [frames] buffer, _ in frames.set(screen:buffer) }
        inputs.onCamera = { [weak self,frames] buffer, t, id in
            guard frames.receive(buffer,time:t,from:id) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.previewing, self.lastCamera == id, let latest = frames.latest.1 else { return }
                if !self.cameraReady { self.cameraReady = true; self.updateBubble() }
                self.bubble.showFrame(latest)
            }
        }
        inputs.onMic = { [weak self,frames,route,voice=prompt.voice] buffer, t, id in
            guard frames.receiveMic(time:t,from:id) else { return }
            voice.append(buffer)
            route.current?.audio(buffer,host:t,microphone:true)
            let value = AudioMixer.level(buffer)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.previewing, self.lastMic == id, self.wantsMic else { return }
                if !self.micReady { self.micReady = true }
                let shown = self.muted ? 0 : max(value, self.level * 0.90)
                if abs(self.level-shown) > 0.025 || shown == 0 && self.level > 0 { self.level = shown }
            }
        }
        inputs.onSystem = { [route] sample, t in route.current?.audio(sample,host:t,microphone:false) }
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
                failure("Display configuration changed. Recording has been stopped to protect the framing.")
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
        phase = .setup
        previewing = true
        refresh()
    }
    func releaseDevices() {
        prompt.finish()
        previewing = false
        lastCamera = ""; lastMic = ""
        inputs.configure(camera:nil,mic:nil)
        frames.select(camera:"",mic:"")
        cameraReady = false; micReady = false; level = 0
        bubble.close()
    }
    func configure() {
        guard !uiCheck, previewing, canChange else { return }
        let camID = cameraGranted && wantsCamera ? camera : ""
        let micID = micGranted && wantsMic ? mic : ""
        frames.select(camera:camID,mic:micID)
        if camID != lastCamera {
            lastCamera = camID
            cameraReady = false
            bubble.close()
        }
        if micID != lastMic {
            prompt.microphoneChanged()
            lastMic = micID
            level = 0; micReady = false
        }
        inputs.configure(camera:camID.isEmpty ? nil : camID,mic:micID.isEmpty ? nil : micID)
        updateBubble()
    }
    private func saveStyle() {
        prefs.set(Double(style.diameter), forKey:"diameter")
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
        frames.set(placement: Placement(rect:bubble.rect, style:effectiveStyle))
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
        if !allowed {
            permission = access
            issue = access == .screen ? "Allow screen recording in System Settings. If macOS asks, quit and reopen Bubble Recorder." :
                "Allow \(access.rawValue.lowercased()) access in System Settings, or select Off for this device."
        }
        if canChange { refresh() }
        return allowed
    }
    func action(_ i: Int) {
        guard !prompt.editing else { return }
        switch i {
        case 0: if recording { stop() } else if phase == .counting { cancel() } else if phase == .review { setup(); begin() } else if canChange { begin() }
        case 1: pause()
        case 2: if wantsCamera { style.visible.toggle() }
        case 3: if wantsMic { muted.toggle() }
        case 4:
            guard (canChange || recording), prompt.loaded else { return }
            if !previewing { setup() }
            prompt.toggle()
        case 5: if prompt.visible { prompt.action(0) }
        default: break
        }
    }
    func begin() {
        guard canChange, !uiCheck, !prompt.editing else { return }
        if !previewing { setup(); present?() }
        prompt.prepare()
        generation += 1
        let token = generation
        phase = .preparing
        issue = nil; permission = nil
        Task {
            guard await request(.screen),
                  token == generation else { resetIfNeeded(token); return }
            if wantsCamera, !(await request(.camera)) { resetIfNeeded(token); return }
            if wantsMic, !(await request(.microphone)) { resetIfNeeded(token); return }
            guard token == generation else { return }
            phase = .setup
            refresh()
            guard let screen, let size else { issue = "Choose an available display."; return }
            guard (!wantsCamera || !camera.isEmpty) && (!wantsMic || !mic.isEmpty) else {
                issue = "No device found. Connect it or select Off in the device menu."; return
            }
            captureSize = size
            phase = .preparing
            do {
                try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
                guard FileManager.default.isWritableFile(atPath:output.path) else { throw RecorderError("Choose a writable save folder.") }
                frames.set(screen:nil)
                try await inputs.startScreen(display:display,width:size.width,height:size.height,cursor:cursor,systemAudio:system,promptWindow:prompt.protectedID)
                for _ in 0..<150 {
                    guard token == generation else { return }
                    let t = hostSeconds(), times = frames.timestamps
                    if frames.latest.0 != nil && (!wantsCamera || (cameraReady && abs(t - times.face) < 2))
                        && (!wantsMic || (micReady && abs(t - times.mic) < 2)) { break }
                    try await Task.sleep(nanoseconds:50_000_000)
                }
                guard token == generation else { return }
                guard frames.latest.0 != nil else { throw RecorderError("No display frames. Check Screen Recording access, then reopen the app.") }
                guard !wantsCamera || (cameraReady && abs(hostSeconds() - frames.timestamps.face) < 2) else { throw RecorderError("No camera frames. Check the selected camera or choose Off.") }
                guard !wantsMic || (micReady && abs(hostSeconds() - frames.timestamps.mic) < 2) else { throw RecorderError("No microphone audio. Check your input or choose Off.") }
                if countdown {
                    phase = .counting
                    for count in [3,2,1] {
                        remaining = count
                        try await Task.sleep(nanoseconds:1_000_000_000)
                        guard generation == token else { return }
                    }
                }
                guard self.screen?.frame == screen.frame, self.size?.points == size.points else { throw RecorderError("Display changed. Try again.") }
                let movie = try Recorder(directory:output, size:size, frames:frames, audio:wantsMic || system)
                movie.onError = { [weak self] reason in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == token else { return }
                        self.failure(reason)
                    }
                }
                syncPlacement()
                let start = try movie.start(muted:muted)
                recorder = movie
                route.current = movie
                clock = RecordingClock(start:start)
                lastRemaining = target+1; reminder = ""; elapsed = 0
                phase = .recording
                activity = ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.idleDisplaySleepDisabled],reason:"Recording presentation")
                dismiss?()
                prompt.didStart()
                refreshHUD()
                let timer = Timer(timeInterval:0.2,repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
                self.timer = timer
                RunLoop.main.add(timer,forMode:.common)
            } catch {
                if token == generation { failure(error.localizedDescription) }
            }
        }
    }
    private func resetIfNeeded(_ token: Int) {
        if generation == token { phase = .setup; refresh(); present?() }
    }
    private func tick() {
        guard let clock, recording else { return }
        let t = hostSeconds()
        let times = frames.timestamps
        if wantsMic && t - times.mic > 5 { failure("Microphone input stopped. Check the device before continuing."); return }
        if wantsCamera && t - times.face > 5 { failure("Camera input stopped. Reconnect the device before continuing."); return }
        let seconds = Int(clock.time(at:t))
        if seconds != elapsed { elapsed = seconds }
        let remain = target - elapsed
        if target > 0, let threshold = [10,30].first(where: { lastRemaining > $0 && remain <= $0 }) {
            reminder = "\(threshold)s left"
            expiry = t+3
            hud?(screen)
        }
        lastRemaining = remain
        if !reminder.isEmpty && t >= expiry { reminder = ""; refreshHUD() }
    }
    func pause() {
        guard recording else { return }
        let t = hostSeconds()
        clock?.toggle(at:t)
        recorder?.togglePause(at:t)
        phase = phase == .paused ? .recording : .paused
        prompt.setRecordingPaused(phase == .paused)
    }
    func cancel(closing: Bool = false) {
        guard phase == .counting || phase == .preparing else { return }
        generation += 1
        phase = .saving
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
        route.current = nil
        prompt.finish()
        timer?.invalidate(); timer = nil
        hud?(nil)
        previewing = false
        bubble.close()
        inputs.configure(camera:nil,mic:nil)
        recorder.finish(at:t) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.inputs.stopScreen()
                self.releaseDevices()
                self.frames.set(screen:nil)
                self.recorder = nil
                if let activity = self.activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
                switch result {
                case .success(let url): self.review(url)
                case .failure(let error):
                    self.phase = .setup
                    self.issue = error.localizedDescription
                    self.present?()
                }
                self.finished?()
            }
        }
    }
    func review(_ url: URL) {
        releaseDevices()
        file = url
        player = AVPlayer(url:url)
        phase = .review
        present?()
    }
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.prompt = "Choose"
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
        panel.message = "Choose a .partial.mp4 recording. A new file will be saved alongside it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let dest = try MoviePaths(directory:url.deletingLastPathComponent())
            let asset = AVURLAsset(url:url)
            guard let export = AVAssetExportSession(asset:asset,presetName:AVAssetExportPresetPassthrough) else {
                throw RecorderError("No complete fragments found.")
            }
            export.outputFileType = .mp4
            export.outputURL = dest.final
            phase = .saving
            Task {
                await export.export()
                if export.status == .completed { review(dest.final) }
                else { phase = .setup; issue = export.error?.localizedDescription ?? "No readable video fragments." }
                finished?()
            }
        } catch { issue = error.localizedDescription }
    }
}
