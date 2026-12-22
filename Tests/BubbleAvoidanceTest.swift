// Synthetic pointer events, synthetic video. No camera, microphone or display capture.
import AppKit
import AVFoundation

@main
enum BubbleAvoidanceTest {
    static func check(_ condition: Bool, _ message: String) {
        guard condition else { print("FAIL:", message); exit(1) }
    }

    static func checkGeometry() {
        let landscape = BubbleGeometry(screen: CGSize(width: 1512, height: 982), diameter: 176)
        let home = CGRect(x: 1312, y: 758, width: 176, height: 176)
        let below = CGRect(x: 1312, y: 24, width: 176, height: 176)
        var state = BubbleAvoidance()
        func sample(_ t: Double, _ x: CGFloat, _ y: CGFloat) {
            state.sample(pointer: CGPoint(x: x, y: y), time: t, rect: state.temporary ?? home,
                         geometry: landscape, manual: false, reduceMotion: true)
        }
        sample(0, 1513, 800)
        sample(1, 1513, 800)
        check(state.temporary == nil, "Mouse on an adjacent display triggered avoidance")
        sample(2, 1400, 800)
        sample(2.1, 1400, 800)
        sample(2.2, 900, 800)
        check(state.temporary == nil, "A brief pass across the bubble moved it")
        sample(3, 1290, 810)
        sample(3.2, 1290, 810)
        check(state.temporary == below && !state.moving, "Proximity or Reduce Motion failed")
        sample(3.3, 1400, 100)
        sample(3.7, 1400, 100)
        check(state.temporary == below, "Rapid pointer movement caused oscillation")
        sample(4.7, 1400, 100)
        sample(4.9, 1400, 100)
        check(state.temporary == home, "The parked corner did not avoid a new obstruction")
        state.manualChange()
        sample(5, 1400, 800)
        sample(6, 1400, 800)
        check(state.temporary == nil, "Manual placement was immediately undone")
        sample(7, 900, 600)
        sample(8, 1400, 800)
        sample(8.2, 1400, 800)
        check(state.temporary == below, "The pointer must leave to rearm after placement")
        let enlarged = BubbleGeometry(screen: landscape.screen, diameter: 240)
        state.resize(in: enlarged)
        check(state.temporary == CGRect(x: 1248, y: 24, width: 240, height: 240), "Parked resize failed")
        state = BubbleAvoidance()
        let tiny = BubbleGeometry(screen: CGSize(width: 400, height: 400), diameter: 400)
        for t in [0.0, 0.2, 1.0] {
            state.sample(pointer: CGPoint(x: 200, y: 200), time: t, rect: tiny.corner(0),
                         geometry: tiny, manual: false, reduceMotion: false)
        }
        check(!state.moving && state.temporary == nil, "A blocked destination was selected")
        print("PASS. Adjacent display, dwell, reduced motion, cooldown, manual placement, resize and no safe corner.")
    }

    static func buffer(_ width: Int, _ height: Int, _ color: UInt32) -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        let code = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &result)
        check(code == kCVReturnSuccess, "Cannot allocate a synthetic frame")
        let frame = result!
        CVPixelBufferLockBaseAddress(frame, [])
        CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to: UInt32.self)
            .initialize(repeating: color, count: height * CVPixelBufferGetBytesPerRow(frame) / 4)
        CVPixelBufferUnlockBaseAddress(frame, [])
        return frame
    }

    // Read back actual composited pixels, including the bottom-left to top-left conversion.
    static func checkComposite(_ samples: [CGRect], points: CGSize) {
        let size = MovieSize(points: points, pixels: CGSize(width: points.width * 2, height: points.height * 2), native: false)
        let compositor = Compositor(size)
        let screen = buffer(size.width, size.height, 0xff000000)
        let face = buffer(320, 180, 0xffff0000)
        let result = buffer(size.width, size.height, 0xff000000)
        var style = BubbleStyle()
        style.shadow = false
        style.border = 0
        let sx = Double(size.width) / points.width, sy = Double(size.height) / points.height
        for rect in samples {
            compositor.render(screen: screen, camera: face, placement: Placement(rect: rect, style: style), to: result)
            CVPixelBufferLockBaseAddress(result, .readOnly)
            let pixels = CVPixelBufferGetBaseAddress(result)!.assumingMemoryBound(to: UInt32.self)
            let stride = CVPixelBufferGetBytesPerRow(result) / 4
            var count = 0, xSum = 0, ySum = 0
            for y in 0..<size.height {
                for x in 0..<size.width where pixels[y * stride + x] & 0x00ff0000 > 0x007f0000 {
                    count += 1
                    xSum += x
                    ySum += y
                }
            }
            CVPixelBufferUnlockBaseAddress(result, .readOnly)
            let radius = Double(rect.width * min(sx, sy)) / 2
            let area = Double.pi * radius * radius
            check(abs(Double(count) / area - 1) < 0.04, "Expected one complete circular camera per frame")
            let x = Double(xSum) / Double(count) + 0.5
            let y = Double(ySum) / Double(count) + 0.5
            check(abs(x - rect.midX * sx) <= 1 && abs(y - (points.height - rect.midY) * sy) <= 1,
                  "Rendered circle is displaced from preview")
        }
        print("PASS. One camera in each of", samples.count, "composited frames, within one output pixel of preview.")
    }

    @MainActor static func main() {
        checkGeometry()
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let screen = NSScreen.screens[0]
        let bubble = BubbleController()
        var style = BubbleStyle()
        var samples = [CGRect]()
        bubble.onMove = { samples.append($0) }
        bubble.update(screen: screen, style: style)
        // A manual position chosen in setup must not suppress the first hover
        // after recording begins.
        bubble.place(1)
        samples = [bubble.rect]
        let panel = app.windows.first { $0 is NSPanel && $0.frame.size == bubble.rect.size }!
        let home = bubble.rect
        let cursor = CGPoint(x: home.midX, y: home.midY)
        func tick(_ time: Double, _ point: CGPoint, hold: Bool = false) {
            let mouse = CGPoint(x: screen.frame.minX + point.x, y: screen.frame.minY + point.y)
            bubble.trackPointer(at: mouse, time: time, manual: hold, reduceMotion: false)
            check(samples.last == bubble.rect, "Recording and preview must move together")
            let frame = bubble.rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
            check(panel.frame == frame, "Camera panel frame disagrees with selected screen")
        }
        tick(0, cursor)
        tick(1, cursor)
        check(bubble.rect == home, "An inactive feature must never move the camera")
        bubble.avoidsPointer = true
        for step in 0...30 { tick(2 + Double(step)/30, cursor) }
        check(!bubble.rect.contains(cursor), "The camera still covers the pointer after one second")
        check(samples.count > 5, "The camera jumped instead of easing to its new corner")
        check(!panel.ignoresMouseEvents, "The camera cannot be moved after avoidance")
        let movement = samples
        let parked = bubble.rect
        bubble.update(screen: screen, style: style)
        check(bubble.rect == parked, "A preview refresh lost the current temporary corner")
        bubble.avoidsPointer = false
        check(bubble.rect == home, "Disabling avoidance did not restore the user's position")
        bubble.avoidsPointer = true
        for step in 0...30 { tick(4 + Double(step)/30, cursor, hold: true) }
        check(bubble.rect == home, "Manual control did not suppress avoidance")
        tick(5.1, .init(x: screen.frame.midX - screen.frame.minX, y: 0))
        for step in 0...30 { tick(6 + Double(step)/30, cursor) }
        check(bubble.rect != home, "Avoidance did not rearm when the pointer left")
        style.visible = false
        bubble.update(screen: screen, style: style)
        check(!panel.isVisible && bubble.rect == home, "Hidden preview has a stale temporary corner")
        bubble.close()
        check(NSWorkspace.shared.frontmostApplication?.processIdentifier == front, "Keyboard focus changed")
        print("PASS. Live nonactivating panel motion, recording placement callbacks, restore, hold and hide.")
        checkComposite(movement, points: screen.frame.size)
    }
}
