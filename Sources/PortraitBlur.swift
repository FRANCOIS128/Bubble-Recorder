import Foundation
import CoreImage
import CoreVideo
import Metal
import Vision

/// Process a camera frame once, before it is shared by the preview and encoder.
/// At most one frame is in Vision and one (the newest) is waiting for it.
final class PortraitBlur {
    typealias Segmenter = (CVPixelBuffer) -> CVPixelBuffer?
    typealias Delivery = (CVPixelBuffer, Double, String) -> Void
    private struct Frame {
        let buffer: CVPixelBuffer
        let time: Double
        let session: Session
        let deliver: Delivery
    }

    // The queue initializes and uses these resources. Retiring a session
    // invalidates its frames and isolates the next camera from Vision's
    // temporal history, even when a worker is about to dequeue a new frame.
    private final class Session {
        let cameraID: String
        var segment: Segmenter?
        var renderer: PortraitRenderer?

        init(_ cameraID: String) { self.cameraID = cameraID }
    }

    private let queue = DispatchQueue(label: "studio.bubble.portrait", qos: .userInitiated)
    private let lock = NSRecursiveLock()
    private var enabled = false
    private var session: Session?
    private var pending: Frame?
    private var running = false
    private let makeSegmenter: () -> Segmenter

    init(makeSegmenter: @escaping () -> Segmenter = PortraitBlur.vision) {
        self.makeSegmenter = makeSegmenter
    }

    func setEnabled(_ value: Bool) {
        lock.withLock {
            guard value != enabled else { return }
            enabled = value
            reset()
        }
    }

    func reset() {
        lock.withLock {
            session = nil
            pending = nil
        }
    }

    /// Deliveries should only publish the buffer and dispatch any UI work.
    func submit(_ buffer: CVPixelBuffer, time: Double, id: String, completion: @escaping Delivery) {
        lock.withLock {
            guard enabled else { completion(buffer, time, id); return }
            // A queued callback from the previous input may arrive after reset().
            if session?.cameraID != id { session = Session(id) }
            guard let session else { return }
            pending = Frame(buffer: buffer, time: time, session: session, deliver: completion)
            if !running {
                running = true
                queue.async { [weak self] in self?.consume() }
            }
        }
    }

    private func consume() {
        let frame = lock.withLock { () -> Frame? in
            defer { pending = nil }
            if pending == nil { running = false }
            return pending
        }
        guard let frame else { return }
        let output = autoreleasepool { () -> CVPixelBuffer in
            let state = frame.session
            if state.segment == nil { state.segment = makeSegmenter() }
            guard let mask = state.segment?(frame.buffer), PortraitRenderer.hasPerson(mask) else { return frame.buffer }
            if state.renderer == nil { state.renderer = PortraitRenderer() }
            return state.renderer?.apply(frame.buffer, matte: mask) ?? frame.buffer
        }
        lock.withLock {
            if frame.session === session { frame.deliver(output, frame.time, frame.session.cameraID) }
            running = pending != nil
            if running { queue.async { [weak self] in self?.consume() } }
        }
    }

    private static func vision() -> Segmenter {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNSequenceRequestHandler()
        return { buffer in
            do {
                try handler.perform([request], on: buffer, orientation: .up)
                return request.results?.first?.pixelBuffer
            } catch { return nil }
        }
    }
}

private final class PortraitRenderer {
    private let context: CIContext
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private var pool: CVPixelBufferPool?
    private var dimensions = CGSize.zero

    init() {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false, .workingColorSpace: NSNull()]
        if let gpu = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: gpu, options: options)
        } else {
            context = CIContext(options: options)
        }
    }

    // An empty mask would blur the entire image, including an undetected face.
    static func hasPerson(_ mask: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return false }
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask)
        var needed = max(1, width * height / (16 * 100))
        for y in stride(from: 0, to: height, by: 4) {
            let row = (base + y * CVPixelBufferGetBytesPerRow(mask)).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: width, by: 4) where row[x] > 128 {
                needed -= 1
                if needed == 0 { return true }
            }
        }
        return false
    }

    func apply(_ input: CVPixelBuffer, matte: CVPixelBuffer) -> CVPixelBuffer? {
        let source = CIImage(cvPixelBuffer: input)
        let bounds = source.extent
        guard let output = buffer(size: bounds.size) else { return nil }
        let mask = CIImage(cvPixelBuffer: matte, options: [.colorSpace: NSNull()])
        let scale = CGAffineTransform(scaleX: bounds.width / mask.extent.width,
                                      y: bounds.height / mask.extent.height)
        let side = min(bounds.width, bounds.height)
        let feathered = mask.transformed(by: scale).clampedToExtent()
            .applyingGaussianBlur(sigma: max(1, side * 0.003)).cropped(to: bounds)
        let background = source.clampedToExtent().applyingGaussianBlur(sigma: side * 0.014).cropped(to: bounds)
        let result = source.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: background, kCIInputMaskImageKey: feathered
        ])
        context.render(result, to: output, bounds: bounds, colorSpace: rgb)
        return output
    }

    private func buffer(size: CGSize) -> CVPixelBuffer? {
        if pool == nil || dimensions != size {
            let attributes: [String: Any] = [
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess else {
                return nil
            }
            dimensions = size
        }
        guard let pool else { return nil }
        let limit = [kCVPixelBufferPoolAllocationThresholdKey as String: 8] as CFDictionary
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &output) == kCVReturnSuccess else {
            return nil
        }
        return output
    }
}
