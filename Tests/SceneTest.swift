
// Compiled after Bubble.swift by scene-test.sh. No real capture takes place.
@main
enum SceneTest {
    static func check(_ condition: Bool, _ message: String) {
        guard condition else { print("FAIL:", message); exit(1) }
    }

    static func pixels(_ w: Int, _ h: Int, _ color: UInt32) -> CVPixelBuffer {
        var out: CVPixelBuffer?
        let options = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        precondition(CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, options as CFDictionary, &out) == 0)
        let frame = out!
        CVPixelBufferLockBaseAddress(frame, [])
        CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to: UInt32.self)
            .initialize(repeating: color, count: h * CVPixelBufferGetBytesPerRow(frame) / 4)
        CVPixelBufferUnlockBaseAddress(frame, [])
        return frame
    }

    static func checkFrames(_ placements: [Placement], screen: CGSize) {
        let size = MovieSize(points: screen, pixels: CGSize(width: screen.width * 2, height: screen.height * 2), native: false)
        let display = pixels(size.width, size.height, 0xff000000)
        let camera = pixels(160, 120, 0xffff0000)
        let output = pixels(size.width, size.height, 0xff000000)
        let compositor = Compositor(size)
        for placement in placements {
            compositor.render(screen: display, camera: camera, placement: placement, to: output)
            let expected = size.project(placement.rect)
            CVPixelBufferLockBaseAddress(output, .readOnly)
            let samples = CVPixelBufferGetBaseAddress(output)!.assumingMemoryBound(to: UInt32.self)
            let stride = CVPixelBufferGetBytesPerRow(output) / 4
            var count = 0, cx = 0, cy = 0
            for y in 0..<size.height {
                for x in 0..<size.width where samples[y * stride + x] & 0x00ff0000 > 0x007f0000 {
                    count += 1
                    cx += x
                    cy += y
                }
            }
            CVPixelBufferUnlockBaseAddress(output, .readOnly)
            if !placement.style.visible {
                check(count == 0, "Hidden scene leaked a camera frame")
                continue
            }
            check(abs(Double(cx) / Double(count) + 0.5 - expected.midX) < 1 &&
                  abs(Double(cy) / Double(count) + 0.5 - (Double(size.height) - expected.midY)) < 1,
                  "Export and preview center differ")
            let area = Double.pi * expected.width * expected.width / 4
            check(abs(Double(count) - area) < max(12, 0.04 * area), "Wrong bubble area")
        }
        print("PASS", placements.count, "rendered placements, including the hidden camera")
    }

    struct Movie {
        let url: URL
        let history: [(time: Double, rect: CGRect?)]
    }

    @MainActor static func record(screen: NSScreen, defaults: UserDefaults) throws -> Movie {
        let points = screen.frame.size
        let scale = min(1080 / points.height, 1920 / points.width)
        let size = MovieSize(points: points, pixels: CGSize(width: points.width * scale, height: points.height * scale),
                             native: true)
        let frames = Frames()
        frames.set(screen: pixels(size.width, size.height, 0xff000000))
        frames.set(face: pixels(160, 120, 0xffff0000), at: hostSeconds())
        let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let recorder = try Recorder(directory: destination, size: size, frames: frames, audio: false)
        recorder.onError = { fatalError($0) }
        let camera = BubbleController(defaults: defaults)
        var history = [(time: Double, rect: CGRect?)]()
        camera.onMove = { [unowned camera] _ in
            let placement = camera.placement
            frames.set(placement: placement)
            let rect = size.project(placement.rect)
            history.append((hostSeconds(), placement.style.visible && rect.width > 2 ? rect : nil))
        }
        var style = BubbleStyle()
        style.shadow = false
        style.border = 0
        func show(_ scene: CameraScene) {
            style = camera.applyScene(scene, current: style)
            camera.update(screen: screen, style: style)
        }
        show(.ppt)
        let start = try recorder.start(muted: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.55))
        for scene in [CameraScene.demo, .intro, .screenOnly, .ppt] {
            show(scene)
            RunLoop.current.run(until: Date().addingTimeInterval(0.68))
        }
        let done = DispatchSemaphore(value: 0)
        recorder.finish(at: hostSeconds()) { result in
            if case .failure(let error) = result { fatalError(error.localizedDescription) }
            done.signal()
        }
        check(done.wait(timeout: .now() + 10) == .success, "Movie finalization timed out")
        camera.close()
        return Movie(url: recorder.paths.final, history: history.map { ($0.time - start, $0.rect) })
    }

    static func verify(_ movie: Movie) async throws {
        let asset = AVURLAsset(url: movie.url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let reader = try AVAssetReader(asset: asset)
        let video = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(video)
        check(reader.startReading(), "Cannot read scene MP4")
        var visible = 0, hidden = 0
        while let sample = video.copyNextSampleBuffer() {
            let time = sample.presentationTimeStamp.seconds
            let pixel = sample.imageBuffer!
            let w = CVPixelBufferGetWidth(pixel), h = CVPixelBufferGetHeight(pixel)
            CVPixelBufferLockBaseAddress(pixel, .readOnly)
            let data = CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to: UInt32.self)
            let stride = CVPixelBufferGetBytesPerRow(pixel) / 4
            var count = 0, cx = 0, cy = 0
            for y in 0..<h {
                for x in 0..<w where data[y * stride + x] & 0x00ff0000 > 0x007f0000 {
                    count += 1
                    cx += x
                    cy += y
                }
            }
            CVPixelBufferUnlockBaseAddress(pixel, .readOnly)
            // The 30 fps writer samples the latest panel frame. Allow one output
            // interval for the rounded timestamp and queue scheduling jitter.
            let matched = movie.history.indices.contains { i in
                let end = i + 1 < movie.history.count ? movie.history[i + 1].time : Double.infinity
                guard (movie.history[i].time - 1 / 30.0...end + 1 / 30.0).contains(time) else { return false }
                guard let rect = movie.history[i].rect else { return count == 0 }
                if count == 0 { return rect.width < 5 }
                return abs(Double(cx) / Double(count) + 0.5 - rect.midX) < 2 &&
                    abs(Double(cy) / Double(count) + 0.5 - (Double(h) - rect.midY)) < 2 &&
                    abs(2 * sqrt(Double(count) / .pi) - rect.width) < 3
            }
            check(matched, "Movie camera differs from panel near \(time)s")
            if count == 0 { hidden += 1 } else { visible += 1 }
        }
        check(reader.status == .completed && visible > 50 && hidden > 5, "Missing scene sections")
        print("PASS MP4", movie.url.path, "matched", visible, "visible and", hidden, "hidden camera frames")
    }

    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let initial = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let screen = NSScreen.screens[0]
        let defaults = UserDefaults(suiteName: "BubbleScenesTest." + UUID().uuidString)!
        let bubble = BubbleController(defaults: defaults)
        var style = BubbleStyle()
        style.diameter = 198
        style.shadow = false
        style.border = 0
        bubble.onResize = { style.diameter = $0; bubble.update(screen: screen, style: style) }
        let panel = app.windows.first { $0 is CameraPanel }!
        var samples = [Placement]()
        bubble.onMove = { rect in
            let placement = bubble.placement
            check(placement.rect == rect && placement.style.diameter == rect.width, "Stale size")
            check(placement.style.visible == panel.isVisible, "Stale visibility")
            check(panel.frame == rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY), "Wrong display")
            samples.append(placement)
        }
        bubble.update(screen: screen, style: style)
        bubble.place(0)
        let original = bubble.rect
        func select(_ scene: CameraScene) {
            style = bubble.applyScene(scene, current: style)
            bubble.update(screen: screen, style: style)
        }
        func finish() { bubble.stepScene(at: hostSeconds() + 1, reduceMotion: false) }
        let small = BubbleGeometry(screen: screen.frame.size, diameter: 120)
        let medium = BubbleGeometry(screen: screen.frame.size, diameter: 176)
        let large = BubbleGeometry(screen: screen.frame.size, diameter: 240)
        select(.ppt)
        finish()
        check(bubble.rect == medium.corner(1), "PPT")
        select(.demo)
        bubble.stepScene(at: hostSeconds() + 0.15, reduceMotion: false)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            check(bubble.rect.width > 120 && bubble.rect.width < 176, "Missing size transition")
        }
        let inFlight = bubble.rect
        select(.intro)
        check(bubble.rect == inFlight, "Interrupted animation jumped")
        finish()
        check(bubble.rect == large.restored(CGPoint(x: 0.5, y: 0.5)), "Intro")
        select(.screenOnly)
        bubble.stepScene(at: hostSeconds() + 0.12, reduceMotion: false)
        bubble.prepareForCapture()
        check(!panel.isVisible && !bubble.placement.style.visible, "Screen-only must be ready before start or resume")
        bubble.stepScene(at: hostSeconds() + 0.16, reduceMotion: false)
        check(!bubble.placement.style.visible, "A stale transition restored the camera")
        finish()
        check(!panel.isVisible && !bubble.placement.style.visible, "Screen only")
        select(.demo)
        bubble.stepScene(at: hostSeconds() + 0.12, reduceMotion: false)
        finish()
        check(bubble.rect == small.corner(2) && panel.isVisible, "Demo")
        bubble.resize(to: 148)
        bubble.drag(to: CGPoint(x: screen.frame.minX + 118, y: screen.frame.minY + 137))
        bubble.endDrag(allowSnap: false)
        let saved = bubble.rect
        bubble.avoidsPointer = true
        let mouse = CGPoint(x: screen.frame.minX + saved.midX, y: screen.frame.minY + saved.midY)
        for t in [0.0, 0.4] { bubble.trackPointer(at: mouse, time: t, manual: false, reduceMotion: true) }
        check(bubble.rect != saved, "Avoidance not running")
        bubble.saveScene(.demo, current: style)
        select(.intro)
        bubble.stepScene(at: hostSeconds(), reduceMotion: true)
        check(bubble.rect == large.restored(CGPoint(x: 0.5, y: 0.5)), "Reduce Motion")
        select(.demo)
        finish()
        check(bubble.rect == saved, "Temporary avoidance overwrote scene")
        let layout = CameraScene.demo.layout(in: defaults)
        let portrait = BubbleGeometry(screen: CGSize(width: 900, height: 1600), diameter: layout.diameter)
        let projected = portrait.restored(layout.position)
        let source = BubbleGeometry(screen: screen.frame.size, diameter: saved.width)
        let fraction = source.normalized(saved.origin)
        check(layout.corner == nil && abs(projected.minX - fraction.x * portrait.travel.width) < 1 &&
              abs(projected.minY - fraction.y * portrait.travel.height) < 1, "Cross-display placement changed")
        let corrupted = "Bubble.scene.v1.intro"
        defaults.set(Data([0, 255, 1]), forKey: corrupted)
        check(CameraScene.intro.layout(in: defaults) == CameraScene.intro.standard, "Bad preset did not recover")
        style = bubble.leaveScene(current: style)
        bubble.update(screen: screen, style: style)
        finish()
        check(bubble.scene == nil && bubble.rect == original && style.diameter == 198, "Daily layout lost")
        bubble.close()
        let next = BubbleController(defaults: defaults)
        next.update(screen: screen, style: style)
        check(next.rect == original, "Scene drag overwrote daily preference")
        style = next.applyScene(.demo, current: style)
        next.update(screen: screen, style: style)
        next.stepScene(at: hostSeconds() + 1, reduceMotion: false)
        check(next.rect == saved, "Saved scene lost after controller recreation")
        next.resetScene(.demo)
        style = next.applyScene(.demo, current: style)
        next.update(screen: screen, style: style)
        next.stepScene(at: hostSeconds() + 1, reduceMotion: false)
        check(next.rect == small.corner(2), "Reset failed")
        next.close()
        check(NSWorkspace.shared.frontmostApplication?.processIdentifier == initial, "Focus changed")
        print("PASS scene defaults, interruption, Reduce Motion, save, restore, avoidance and focus")
        checkFrames(samples, screen: screen.frame.size)
        let movie = try record(screen: screen, defaults: defaults)
        try await verify(movie)
    }
}
