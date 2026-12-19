
// Appended to a private copy of Studio.swift by review-test.sh. Drive the real
// stop/finish/review path with a local color frame and silent AAC, without TCC.
extension Studio {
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
        try await Task.sleep(nanoseconds:850_000_000)
        if cycle % 2 == 0 { pause() }
        print("STOP",cycle); fflush(stdout)
        stop()
        for _ in 0..<160 {
            if phase == .review { break }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        guard phase == .review, let player = video, let file, file == r.paths.final,
              FileManager.default.fileExists(atPath:file.path) else { throw RecorderError(issue ?? "No saved preview") }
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
