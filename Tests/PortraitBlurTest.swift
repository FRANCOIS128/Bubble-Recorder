import Foundation
import CoreVideo

/// Synthetic high-frequency camera frame and low-resolution person mask.
@main struct PortraitBlurTest {
    static func fixture(width: Int, height: Int, mask: Bool, empty: Bool = false) -> CVPixelBuffer {
        var value: CVPixelBuffer?
        let format = mask ? kCVPixelFormatType_OneComponent8 : kCVPixelFormatType_32BGRA
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        precondition(CVPixelBufferCreate(nil, width, height, format, attrs as CFDictionary, &value) == kCVReturnSuccess)
        let buffer = value!
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for y in 0..<height {
            let ptr = CVPixelBufferGetBaseAddress(buffer)! + y * CVPixelBufferGetBytesPerRow(buffer)
            for x in 0..<width {
                if mask {
                    // Asymmetric so inverted, rotated and stretched masks fail.
                    let foreground = x >= width/5 && x < width/2 && y >= height/8 && y < height/2
                    ptr.assumingMemoryBound(to: UInt8.self)[x] = foreground && !empty ? 255 : 0
                } else {
                    let dark = (x / 3 + y / 3).isMultiple(of: 2)
                    ptr.assumingMemoryBound(to: UInt32.self)[x] = dark ? 0xff141414 : 0xffeeeeee
                }
            }
        }
        return buffer
    }

    static func contrast(_ image: CVPixelBuffer, x: Int, y: Int) -> Int {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let start = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
        let row = start + y * CVPixelBufferGetBytesPerRow(image)
        return abs(Int(row[x*4]) - Int(row[(x+3)*4]))
    }

    enum Transition { case none, reset, camera, toggle }
    static func verifyQueue(_ camera: CVPixelBuffer, transition: Transition) {
        let started = DispatchSemaphore(value: 0)
        let permit = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        var deliveries = [Double]()
        var tasks = 0
        var sessions = 0
        let blur = PortraitBlur(makeSegmenter: {
            sessions += 1
            return { _ in
                tasks += 1
                if tasks == 1 {
                    started.signal()
                    precondition(permit.wait(timeout: .now() + 5) == .success)
                }
                return nil
            }
        })
        func send(_ t: Double) {
            blur.submit(camera, time: t, id: t == 100 && transition == .camera ? "new" : "old") { _, time, id in
                deliveries.append(time)
                if time == 100 {
                    precondition(id == (transition == .camera ? "new" : "old"))
                    finished.signal()
                }
            }
        }
        blur.setEnabled(true)
        send(1)
        precondition(started.wait(timeout: .now() + 5) == .success)
        for i in 2..<100 { send(Double(i)) }
        if transition == .reset { blur.reset() }
        if transition == .toggle { blur.setEnabled(false); blur.setEnabled(true) }
        send(100)
        permit.signal()
        precondition(finished.wait(timeout: .now() + 5) == .success)
        let changed = transition != .none
        guard tasks == 2, sessions == (changed ? 2 : 1), deliveries == (changed ? [100] : [1, 100]) else {
            print("FAIL queue", transition, tasks, sessions, deliveries)
            exit(1)
        }
    }

    static func main() {
        let camera = fixture(width: 640, height: 360, mask: false)
        let mask = fixture(width: 160, height: 90, mask: true)
        let blur = PortraitBlur(makeSegmenter: { { _ in mask } })
        func process(_ effect: PortraitBlur, _ buffer: CVPixelBuffer) -> CVPixelBuffer {
            let done = DispatchSemaphore(value: 0)
            var result: CVPixelBuffer?
            effect.submit(buffer, time: 2.4, id: "cam") { frame, t, id in
                precondition(t == 2.4 && id == "cam")
                result = frame
                done.signal()
            }
            precondition(done.wait(timeout: .now() + 15) == .success, "missing camera frame")
            return result!
        }
        precondition(process(blur, camera) === camera)
        blur.setEnabled(true)
        let filtered = process(blur, camera)
        let inside = contrast(filtered, x: 208, y: 92)
        let outside = contrast(filtered, x: 208, y: 268)
        print("Synthetic contrast: face \(inside), background \(outside)")
        fflush(stdout)
        guard inside >= 210, outside <= 25, contrast(filtered, x: 427, y: 92) <= 25 else {
            print("FAIL: the background should soften while the person stays sharp")
            exit(1)
        }
        precondition(contrast(camera, x: 208, y: 268) >= 210)
        precondition(CVPixelBufferGetWidth(filtered) == 640 && CVPixelBufferGetHeight(filtered) == 360)
        precondition(CVPixelBufferGetPixelFormatType(filtered) == kCVPixelFormatType_32BGRA)
        blur.setEnabled(false)
        precondition(process(blur, camera) === camera)
        let empty = fixture(width: 160, height: 90, mask: true, empty: true)
        for unavailable: CVPixelBuffer? in [nil, empty] {
            let effect = PortraitBlur(makeSegmenter: { { _ in unavailable } })
            effect.setEnabled(true)
            precondition(process(effect, camera) === camera)
        }
        let vision = PortraitBlur()
        vision.setEnabled(true)
        precondition(process(vision, camera) === camera, "no person in synthetic checkerboard")
        for transition: Transition in [.none, .reset, .camera, .toggle] {
            verifyQueue(camera, transition: transition)
        }
        print("PASS synthetic mask, orientation, timestamps, fallback, direct camera, queue and reset")
    }
}
