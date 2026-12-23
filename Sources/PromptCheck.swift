import AppKit
import AVFoundation
import Speech

/// Local diagnostics only. The capture test requires the standalone, opaque
/// PromptStage window in a separate process covering the selected display.
/// Neither diagnostic configures a camera nor a microphone.
@MainActor
enum PromptCheck {
    static let testText = """
    Good morning everyone. Today we will compare two models.
    Let us begin with a short demonstration.
    Notice how the second model learns from new examples.
    First we collect the data. Then we test the result.
    The final chart shows how our method performs.
    Thank you for listening to our presentation.
    """
    static let pages = """
    [Slide 1 – Introduction]
    Good morning everyone. Today we will compare two models.
    First we collect the data. Then we test the result.

    [Slide 2 – Methodology]
    Our approach consists of three stages. Let us begin with a short demonstration.

    [Demo]
    Now let me demonstrate how it works. Notice how the model learns from new examples.

    [Slide 3 – Results]
    The final chart shows how our method performs. Thank you for listening to our presentation.
    """

    static func run(studio:Studio, window:NSWindow) async {
        let args = CommandLine.arguments
        do {
            if let i = args.firstIndex(of:"--voice-fixture"), args.indices.contains(i+1) {
                try await voice(URL(fileURLWithPath:args[i+1]))
            } else if let i = args.firstIndex(of:"--verify-prompt"), args.indices.contains(i+1) {
                switch args[i+1] {
                case "ppt-access":
                    await studio.follow.prepare()
                    print("PowerPoint access",studio.follow.status)
                case "ppt-follow":
                    window.orderOut(nil)
                    let prompt = studio.prompt
                    prompt.load(pages)
                    prompt.show()
                    prompt.setTiming(elapsed:0,target:300)
                    studio.follow.setActive(true)
                    var last = -1
                    for step in 0..<200 {
                        if prompt.currentPageIndex != last {
                            last = prompt.currentPageIndex
                            print("Script page",last,"at",step,"status",studio.follow.status)
                            fflush(stdout)
                        }
                        prompt.setTiming(elapsed:step/10,target:300)
                        try await Task.sleep(nanoseconds:100_000_000)
                    }
                    studio.follow.setActive(false)
                case "editor":
                    studio.prompt.load(pages)
                    studio.prompt.editing = true
                    try await Task.sleep(nanoseconds:850_000_000)
                    if let view = window.attachedSheet?.contentView,
                       let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                        view.cacheDisplay(in:view.bounds,to:bitmap)
                        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Editor-\(UUID().uuidString).png")
                        try bitmap.representation(using:.png,properties:[:])?.write(to:file)
                        print("Editor",view.bounds,file.path)
                    }
                    studio.prompt.editing = false
                case "captions":
                    guard args.indices.contains(i+2) else { throw Captions.missingAudio }
                    let file = URL(fileURLWithPath:args[i+2])
                    if args.contains("--ask-speech"), SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                        await withCheckedContinuation { (c:CheckedContinuation<Void,Never>) in
                            SFSpeechRecognizer.requestAuthorization { _ in c.resume() }
                        }
                    }
                    let cues = try await Captions.transcribe(source:file) { _ in }
                    print("Caption count",cues.count,"end",cues.last?.end ?? 0)
                    if args.contains("--export-fixture") {
                        _ = try Captions.saveSRT(source:file,cues:cues)
                        _ = try await Captions.burn(source:file,cues:cues) { _ in }
                        print("PASS on-device recognition, SRT and MP4")
                    }
                case "status":
                    print("Capture permission",CGPreflightScreenCaptureAccess())
                    let speech = SFSpeechRecognizer.authorizationStatus()
                    print("Speech permission",speech == .authorized,"unrequested",speech == .notDetermined)
                    print("Camera permission",Access.camera.allowed,"Microphone permission",Access.microphone.allowed)
                case "request":
                    if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
                    print("Capture permission",CGPreflightScreenCaptureAccess())
                default:
                    window.orderOut(nil)
                    try await capture(studio:studio, directory:URL(fileURLWithPath:args[i+1],isDirectory:true))
                }
            }
        } catch { print("FAIL",error.localizedDescription) }
        studio.prompt.finish()
        fflush(stdout)
        NSApp.terminate(nil)
    }

    private static func capture(studio:Studio,directory:URL) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw RecorderError("Screen access is not enabled. No capture started.") }
        let marker = directory.appendingPathComponent("stage.txt")
        let fields = try String(contentsOf:marker,encoding:.utf8).split(whereSeparator: { $0.isWhitespace })
        guard fields.count == 2, let id = CGWindowID(fields[0]), let pid = pid_t(fields[1]),
              let stage = NSRunningApplication(processIdentifier:pid),
              stage.executableURL?.lastPathComponent == "PromptStage",
              let display = NSScreen.screens.first else { throw RecorderError("Test stage missing.") }
        let prompt = studio.prompt
        prompt.screen = { display }
        prompt.load(pages)
        prompt.setTiming(elapsed:0,target:30)
        prompt.wpm = 180
        prompt.show()
        guard let number = prompt.protectedID, let panel = NSApp.windows.first(where: { $0.windowNumber == Int(number) }) else {
            throw RecorderError("The prompter was not visible.")
        }
        let bounds = display.frame
        func position(_ fraction:CGFloat) {
            let width = min(bounds.width * 0.60, CGFloat(fraction > 0.15 ? 620 : 550))
            let height = min(bounds.height * 0.25, CGFloat(214))
            panel.setFrame(CGRect(x:bounds.midX-width/2,y:bounds.maxY-bounds.height*fraction-height,
                                  width:width,height:height),display:true)
        }
        position(0.10)
        let inputs = Inputs(), frames = Frames()
        inputs.onScreen = { image, _ in frames.set(screen:image) }
        var failure: String?
        inputs.onError = { failure = $0 }
        let size = MovieSize(points:bounds.size,pixels:display.pixelSize,native:false)
        do {
            try await inputs.startScreen(display:display.displayID,width:size.width,height:size.height,
                                         cursor:false,systemAudio:false,promptWindow:number,testStage:(id,pid))
            for _ in 0..<60 {
                if frames.latest.0 != nil { break }
                try await Task.sleep(nanoseconds:50_000_000)
            }
            guard !stage.isTerminated, panel.isVisible, frames.latest.0 != nil else { throw RecorderError("Missing stage or display frame.") }
            let movie = try Recorder(directory:directory,size:size,frames:frames,audio:false)
            let t = try movie.start(muted:true)
            prompt.play()
            var seen = 0
            print("Recording live display",display.displayID,"panel",panel.frame,"screen",bounds)
            for step in 0..<80 {
                if stage.isTerminated || failure != nil { break }
                prompt.setTiming(elapsed:step/10,target:30)
                if step == 15 { prompt.syncSlide(2) }
                if step == 20 { prompt.pause() }
                if step == 27 { prompt.play() }
                if step == 35 { prompt.syncDemo(); position(0.20); prompt.action(6) }
                if step == 55 { prompt.hide() }
                if step == 62 { prompt.syncSlide(3); prompt.show(); position(0.10); prompt.play() }
                if panel.isVisible && panel.isOnActiveSpace { seen += 1 }
                if [10,24,46,58,70].contains(step) {
                    print("At",step,"page",prompt.currentPageIndex,"visible",panel.isVisible,"word",prompt.currentIndex,"playing",prompt.playing,"panel",panel.frame)
                    if panel.isVisible, let png = prompt.snapshot {
                        try png.write(to:directory.appendingPathComponent("Prompt-\(step).png"),options:.withoutOverwriting)
                    }
                    fflush(stdout)
                }
                let wait = t + Double(step+1)/10 - hostSeconds()
                if wait > 0 { try await Task.sleep(nanoseconds:UInt64(wait*1_000_000_000)) }
            }
            let url: URL = try await withCheckedThrowingContinuation { continuation in
                movie.finish(at:hostSeconds()) { continuation.resume(with:$0) }
            }
            await inputs.stopScreen()
            guard failure == nil, !stage.isTerminated, seen >= 70, prompt.currentIndex > 8
            else { throw RecorderError(failure ?? "Insufficient overlay or test background coverage.") }
            print("PASS overlay on active Space",seen,"of 80 samples including deliberate hide, saved",url.path)
        } catch {
            await inputs.stopScreen()
            throw error
        }
    }

    // Feed a local synthesized English test file through the same CMSampleBuffer path as the microphone.
    private static func voice(_ file: URL) async throws {
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            await withCheckedContinuation { (c:CheckedContinuation<Void,Never>) in
                SFSpeechRecognizer.requestAuthorization { _ in c.resume() }
            }
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw RecorderError("Speech Recognition not authorized.") }
        let doc = ScriptText(testText), tracker = VoiceTracker()
        let asset = AVURLAsset(url:file)
        let reader = try AVAssetReader(asset:asset)
        guard let track = try await asset.loadTracks(withMediaType:.audio).first else { throw RecorderError("Missing test audio.") }
        let out = AVAssetReaderTrackOutput(track:track,outputSettings:[AVFormatIDKey:kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey:32, AVLinearPCMIsFloatKey:true, AVLinearPCMIsNonInterleaved:false])
        reader.add(out)
        var last = -1, failure: String?
        tracker.onWord = { last = $0 }
        tracker.onError = { failure = $0 }
        tracker.start(words:doc.words,at:0)
        defer { tracker.stop() }
        guard reader.startReading() else { throw RecorderError("Cannot read test audio.") }
        let start = hostSeconds()
        while let sample = out.copyNextSampleBuffer(), failure == nil {
            let wait = start + sample.presentationTimeStamp.seconds - hostSeconds()
            if wait > 0 { try await Task.sleep(nanoseconds:UInt64(wait*1e9)) }
            tracker.append(sample)
        }
        guard reader.status == .completed else { throw reader.error ?? RecorderError("Incomplete local audio read.") }
        try await Task.sleep(nanoseconds:1_500_000_000)
        print("Local English speech reached word",last+1,"sentence",doc.sentence(atWord:last)+1)
        if let failure { throw RecorderError(failure) }
        guard last >= 21 else { throw RecorderError("Did not recognize enough of the spoken test.") }
        print("PASS on-device speech fixture")
    }
}
