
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
        if cycle > 4 {
            prompt.load("First slide. Another explanation. A better ending.")
            bookmarks.note(prompt.currentIndex,at:0)
            try await Task.sleep(nanoseconds:1_300_000_000)
            prompt.action(2)
            bookmarks.note(prompt.currentIndex,at:hostSeconds()-t)
            try await Task.sleep(nanoseconds:4_500_000_000)
            if cycle == 6 { pause() }
            action(8)
            precondition(phase == .paused && elapsed == 0 && canUndoRetake && edited)
            precondition(prompt.currentIndex == 0)
            action(7)
            precondition(phase == .paused && elapsed == 5 && !canUndoRetake && !edited)
            precondition(prompt.currentIndex == 2)
            retakeSeconds = 5
            action(6)
            if cycle == 5 {
                action(1)
                precondition(phase == .recording && !canUndoRetake)
                try await Task.sleep(nanoseconds:950_000_000)
            }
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
            let expected = cycle == 5 ? 1.75 : 0.8
            precondition(abs(length - expected) < 0.25 && edited, "Bad splice duration")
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
