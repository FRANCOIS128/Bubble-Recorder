
// Appended to a private copy of Studio.swift by review-test.sh. Drive the real
// stop/finish/review path with a local color frame and silent AAC, without TCC.
extension Studio {
    func exerciseChecks() async throws {
        precondition(uiCheck && canChange)
        phase = .preparing
        pendingCheck = PendingCheck(signal:CaptureCheck(), time:hostSeconds(), enabled:true, muted:false, lowSpace:true)
        let saved = LanguageSettings.shared.selection
        LanguageSettings.shared.selection = .chinese
        precondition(preflightWarning?.contains("麦克风") == true && preflightWarning?.contains("空间") == true)
        LanguageSettings.shared.selection = .english
        precondition(preflightWarning?.contains("microphone") == true && preflightWarning?.contains("Space") == true)
        LanguageSettings.shared.selection = saved
        present?()
        try await Task.sleep(nanoseconds:250_000_000)
        resolveCheck(false)
        for _ in 0..<40 where !canChange { try await Task.sleep(nanoseconds:25_000_000) }
        precondition(preflightWarning == nil && canChange && recorder == nil)
        phase = .preparing
        pendingCheck = PendingCheck(signal:CaptureCheck(), time:hostSeconds(), enabled:true, muted:true, lowSpace:false)
        present?()
        try await Task.sleep(nanoseconds:250_000_000)
        resolveCheck(true)
        precondition(preflightWarning == nil && phase == .preparing)
        phase = .setup
        print("PASS preflight warning, cancel and explicit override")
    }
    func exerciseStop(in directory: URL, cycle: Int) async throws {
        precondition(uiCheck && phase == .setup)
        let size = MovieSize(points:CGSize(width:640,height:360),pixels:CGSize(width:640,height:360),native:true)
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String:Any]]
        precondition(CVPixelBufferCreate(nil,640,360,kCVPixelFormatType_32BGRA,attributes as CFDictionary,&buffer) == kCVReturnSuccess)
        let pixel = buffer!
        CVPixelBufferLockBaseAddress(pixel,[])
        let ptr = CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to: UInt32.self)
        ptr.initialize(repeating:0xff427396,count:CVPixelBufferGetBytesPerRow(pixel)*360/4)
        CVPixelBufferUnlockBaseAddress(pixel,[])
        frames.set(screen:pixel)
        let r = try Recorder(directory:directory,size:size,frames:frames,audio:true)
        recorder = r
        let t = try r.start(muted:false)
        clock = RecordingClock(start:t)
        phase = .recording
        dismiss?()
        var expectedLength = 0.0
        if cycle > 4 {
            prompt.load("First slide. Another explanation. A better ending.")
            bookmarks.note(prompt.currentIndex,at:0)
            try await Task.sleep(nanoseconds:1_300_000_000)
            prompt.action(2)
            let secondSentence = hostSeconds()-t
            bookmarks.note(prompt.currentIndex,at:secondSentence)
            try await Task.sleep(nanoseconds:4_500_000_000)
            if cycle == 6 { pause() }
            action(8)
            // A sleeping task can wake late on a loaded Mac. Check the full
            // five-second cut against the actual pause time, to the frame.
            let pausedFrames = Int((clock!.time(at:hostSeconds()) * 30).rounded())
            let kept = pausedFrames - 150
            precondition(kept > 0 && phase == .paused && elapsed == kept / 30 && canUndoRetake && edited)
            precondition(timeline.cuts == [kept..<pausedFrames])
            precondition(prompt.currentIndex == (kept < Int((secondSentence * 30).rounded()) ? 0 : 2))
            action(7)
            precondition(phase == .paused && elapsed == pausedFrames / 30 && !canUndoRetake && !edited)
            precondition(prompt.currentIndex == 2)
            retakeSeconds = 5
            action(6)
            if cycle == 5 {
                action(1)
                precondition(phase == .recording && !canUndoRetake)
                try await Task.sleep(nanoseconds:950_000_000)
            }
            expectedLength = clock!.time(at:hostSeconds()) - 5
        } else {
            try await Task.sleep(nanoseconds:850_000_000)
            if cycle % 2 == 0 { pause() }
        }
        print("STOP",cycle); fflush(stdout)
        stop()
        for _ in 0..<160 {
            if phase == .review { break }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        guard phase == .review, let player = video, let file, file == r.paths.final,
              FileManager.default.fileExists(atPath:file.path) else { throw RecorderError(issue ?? "No saved preview") }
        if cycle > 4 {
            let length = try await AVURLAsset(url:file).load(.duration).seconds
            precondition(abs(length - expectedLength) < 0.15 && edited, "Bad splice duration")
            print("RETAKE",cycle,length)
        }
        player.isMuted = true
        player.play()
        for _ in 0..<100 {
            if player.currentTime().seconds > 0.15 { break }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        precondition(player.currentItem?.status == .readyToPlay && player.currentTime().seconds > 0.15)
        print("PLAY",cycle,player.currentTime().seconds); fflush(stdout)
    }
}

extension Studio {
    func exercisePresentation() throws {
        guard uiCheck else { throw RecorderError("Synthetic mode required") }
        let settings = (sceneFollowsPage, camera, style)
        defer {
            prompt.finish()
            selectScene(nil)
            camera = settings.1
            sceneFollowsPage = settings.0
            style = settings.2
        }
        camera = "synthetic"
        sceneFollowsPage = true
        style.visible = true
        prompt.load("""
        [Slide 1 – Start]
        Hello everyone. Welcome to our show.
        [Slide 2 – Methods]
        First step. Second step. Third step.
        [Demo]
        Watch this.
        [Slide 3 – Results]
        Thank you.
        """)
        prompt.show()
        guard followSelection(.slide(2)), prompt.currentPageIndex == 1, bubble.scene == .ppt else {
            throw RecorderError("Slide did not select the right script and camera")
        }
        prompt.action(2)
        let checkpoint = prompt.currentIndex
        guard followSelection(.demo), prompt.currentPage?.isDemo == true, bubble.scene == .demo,
              followSelection(.slide(2)), prompt.currentIndex == checkpoint, bubble.scene == .ppt else {
            throw RecorderError("Did not resume the exact word after Demo")
        }
        guard !followSelection(.slide(19)), prompt.currentIndex == checkpoint else {
            throw RecorderError("Missing slides should not rewind the script")
        }
        action(14)
        action(16)
        guard prompt.currentPage?.isDemo == true, !style.visible, bubble.scene == .screenOnly else {
            throw RecorderError("Changing script pages must not reveal a hidden camera")
        }
        action(2)
        guard style.visible, bubble.scene != .screenOnly, followSelection(.slide(2)), bubble.scene == .ppt else {
            throw RecorderError("Explicitly showing the camera must exit screen-only and restore scene following")
        }
        action(11)
        action(2)
        guard followSelection(.slide(3)), !style.visible else { throw RecorderError("Manual hide was lost") }
        phase = .paused
        action(17)
        phase = .setup
        guard prompt.currentPage?.isDemo == true else { throw RecorderError("Manual Demo jump failed while paused") }
        print("PASS slide and scene sync, exact return word, missing page, hidden camera and paused Demo jump")
    }
}
