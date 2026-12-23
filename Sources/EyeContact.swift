import CoreVideo
import Foundation
import Vision
import simd

/// Mild redirection toward the camera, for reading slightly below the lens.
/// Geometry uses Vision's upright, bottom-left coordinates. Only the camera
/// worker uses this state, and no image or face descriptors are retained.
final class EyeContact {
    struct Eye {
        let outline: [CGPoint]
        let pupil: CGPoint
    }
    struct Face {
        let left, right: Eye
        let confidence, yaw, pitch: Double
    }
    typealias Detector = (CVPixelBuffer) -> Face?
    fileprivate typealias Point = SIMD2<Double>

    private let detect: Detector
    private var previous: (center: Point, distance: Double, shift: Point, time: Double)?

    init(detect: Detector? = nil) { self.detect = detect ?? Self.vision() }

    static func vision() -> Detector {
        let request = VNDetectFaceLandmarksRequest()
        request.constellation = .constellation76Points
        let handler = VNSequenceRequestHandler()
        return { image in
            guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA else { return nil }
            do { try handler.perform([request], on:image, orientation:.up) }
            catch { return nil }
            guard let faces = request.results, faces.count == 1, let face = faces.first,
                  let points = face.landmarks, let yaw = face.yaw?.doubleValue else { return nil }
            let size = CGSize(width:CVPixelBufferGetWidth(image),height:CVPixelBufferGetHeight(image))
            func eye(_ lid: VNFaceLandmarkRegion2D?, _ pupil: VNFaceLandmarkRegion2D?) -> Eye? {
                guard let lid, let p = pupil?.pointsInImage(imageSize:size).first else { return nil }
                return Eye(outline:lid.pointsInImage(imageSize:size),pupil:p)
            }
            guard let left = eye(points.leftEye,points.leftPupil),
                  let right = eye(points.rightEye,points.rightPupil) else { return nil }
            return Face(left:left,right:right,confidence:Double(min(face.confidence,points.confidence)),
                        yaw:yaw,pitch:face.pitch?.doubleValue ?? 0)
        }
    }

    fileprivate struct Window {
        let center, size, gaze: Point
    }

    // Vision's pupil and lid coordinates can drift together on a downward
    // glance. Estimate a second vertical position from the darker pixels in
    // a small strip around each pupil. Relative luminance handles exposure
    // changes and the lower percentile ignores specular reflections.
    private func pupilHeight(_ eye: Window, in image: CVPixelBuffer, u: Point, v: Point) -> Double? {
        guard CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
        guard let pixels = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to:UInt8.self) else { return nil }
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        let row = CVPixelBufferGetBytesPerRow(image)
        var samples = [Double]()
        samples.reserveCapacity(169)
        for j in -6...6 {
            for i in -6...6 {
                let x = eye.size.x * (eye.gaze.x + Double(i)*0.025)
                let y = eye.size.y * Double(j) / 12
                let p = eye.center + u*x + v*y
                let a = Int(p.x), b = h-1-Int(p.y)
                guard (0..<w).contains(a), (0..<h).contains(b) else { return nil }
                let index = b*row+a*4
                samples.append((Double(pixels[index])+2*Double(pixels[index+1])+Double(pixels[index+2]))/4)
            }
        }
        let ordered = samples.sorted()
        let threshold = ordered[ordered.count*2/5]
        guard threshold-ordered[ordered.count/20] > 7 else { return nil }
        var total = 0.0, moment = 0.0
        for (i,value) in samples.enumerated() where value < threshold {
            total += threshold-value
            moment += Double(i/13-6)/12 * (threshold-value)
        }
        return moment/total
    }

    func correction(for image: CVPixelBuffer, at time: Double, strength: Double) -> Correction? {
        let history = previous
        previous = nil
        guard strength.isFinite, strength > 0, time.isFinite,
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              let face = detect(image), face.confidence >= 0.65,
              abs(face.yaw) < 0.40, abs(face.pitch) < 0.45 else { return nil }
        let size = Point(Double(CVPixelBufferGetWidth(image)), Double(CVPixelBufferGetHeight(image)))
        let eyes = [face.left,face.right]
        let contours = eyes.map { $0.outline.map { Point($0.x,$0.y) } }
        guard contours.allSatisfy({ $0.count >= 6 && $0.allSatisfy { p in
            p.x >= 0 && p.x < size.x && p.y >= 0 && p.y < size.y
        }}) else { return nil }
        let means = contours.map { $0.reduce(.zero,+) / Double($0.count) }
        let baseline = means[1] - means[0]
        let distance = simd_length(baseline)
        guard distance >= 40, abs(baseline.y) < 0.36 * distance else { return nil }
        let u = baseline / (baseline.x > 0 ? distance : -distance)
        let v = Point(-u.y,u.x)
        func project(_ p: Point) -> Point { Point(simd_dot(p,u),simd_dot(p,v)) }

        var windows = [Window]()
        for (eye, contour) in zip(eyes,contours) {
            let points = contour.map(project)
            let low = points.dropFirst().reduce(points[0], simd_min)
            let high = points.dropFirst().reduce(points[0], simd_max)
            let span = high-low
            // Require both lids open. A blink or weak landmark on either
            // eye immediately cancels both displacements, including history.
            guard span.x >= 16, span.x/distance > 0.24, span.x/distance < 0.64,
                  span.y >= 4.5, span.y/span.x > 0.165, span.y/span.x < 0.56 else { return nil }
            let middle = (high+low)*0.5
            let gaze = (project(Point(eye.pupil.x,eye.pupil.y))-middle)/span
            guard abs(gaze.x) <= 0.225, abs(gaze.y) <= 0.43 else { return nil }
            let center = u*middle.x+v*middle.y
            guard center.x >= 0, center.x < size.x, center.y >= 0, center.y < size.y else { return nil }
            windows.append(Window(center:center,size:span,gaze:gaze))
        }
        let a = windows[0], b = windows[1]
        guard abs(a.gaze.x-b.gaze.x) < 0.145, abs(a.gaze.y-b.gaze.y) < 0.22,
              min(a.size.y,b.size.y) > 0.59 * max(a.size.y,b.size.y) else { return nil }

        // Use the same normalized offset in both eyes to preserve vergence.
        // Leave eyes already looking near/above the camera alone vertically.
        let gaze = (a.gaze+b.gaze)*0.5
        let dx = min(0.074,max(0,abs(gaze.x)-0.014)) * (gaze.x > 0 ? -1.0 : 1.0)
        var vertical = gaze.y
        if let left = pupilHeight(a,in:image,u:u,v:v), let right = pupilHeight(b,in:image,u:u,v:v),
           abs(left-right) < 0.18, abs(left-a.gaze.y) < 0.19, abs(right-b.gaze.y) < 0.19 {
            vertical = (gaze.y+left+right)/3
        }
        let dy = min(0.18,max(0,0.05-vertical)*3)
        var shift = Point(dx,dy)
        let center = (a.center+b.center)*0.5
        if let old = history, time > old.time, time-old.time < 0.18,
           abs(distance-old.distance) < distance*0.18, simd_distance(center,old.center) < distance*0.28 {
            // Smooth the amount, never the positions. Following the current
            // lid outline keeps the effect inside the moving eye.
            let alpha = 1 - exp(-(time-old.time)/0.055)
            for i in 0..<2 {
                let smoothed = old.shift[i] + alpha * (shift[i]-old.shift[i])
                // On a reversal, never keep steering in the old direction.
                shift[i] = smoothed*shift[i] > 0 ? smoothed : 0
            }
        }
        previous = (center,distance,shift,time)
        shift *= min(1,strength)
        guard simd_length(shift*a.size) >= 0.10 else { return nil }
        return Correction(eyes:windows,u:u,v:v,shift:shift)
    }

    struct Correction {
        fileprivate let eyes: [Window]
        fileprivate let u, v, shift: Point

        /// Inverse bilinear sampling within two feathered ellipses. The
        /// displacement falls to zero before the outer edge, keeping the
        /// surrounding face and glasses still. Never mutate the input surface.
        func render(from input: CVPixelBuffer, to output: CVPixelBuffer, copyRest: Bool) -> Bool {
            let w = CVPixelBufferGetWidth(input), h = CVPixelBufferGetHeight(input)
            guard CVPixelBufferGetWidth(output) == w, CVPixelBufferGetHeight(output) == h,
                  CVPixelBufferGetPixelFormatType(input) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferGetPixelFormatType(output) == kCVPixelFormatType_32BGRA,
                  input !== output, CVPixelBufferLockBaseAddress(input,.readOnly) == kCVReturnSuccess else { return false }
            defer { CVPixelBufferUnlockBaseAddress(input,.readOnly) }
            guard CVPixelBufferLockBaseAddress(output,[]) == kCVReturnSuccess else { return false }
            defer { CVPixelBufferUnlockBaseAddress(output,[]) }
            guard let src = CVPixelBufferGetBaseAddress(input)?.assumingMemoryBound(to:UInt8.self),
                  let dst = CVPixelBufferGetBaseAddress(output)?.assumingMemoryBound(to:UInt8.self) else { return false }
            let inRow = CVPixelBufferGetBytesPerRow(input), outRow = CVPixelBufferGetBytesPerRow(output)
            if copyRest {
                for y in 0..<h { memcpy(dst+y*outRow,src+y*inRow,w*4) }
            }
            for eye in eyes {
                let radius = eye.size * Point(0.50,0.56)
                let delta = u*(shift.x*eye.size.x) + v*(shift.y*eye.size.y)
                let cx = Int(eye.center.x), cy = h - Int(eye.center.y)
                let range = Int(radius.x)+2
                for row in max(0,cy-range)..<min(h,cy+range) {
                    for x in max(0,cx-range)..<min(w,cx+range) {
                        let d = Point(Double(x)+0.5,Double(h-row)-0.5)-eye.center
                        let r = simd_length(Point(simd_dot(d,u),simd_dot(d,v))/radius)
                        guard r < 1 else { continue }
                        let t = min(1,(1-r)/0.70)
                        let offset = delta*(t*t*(3-2*t))
                        let sx = Double(x)-offset.x, sy = Double(row)+offset.y
                        guard sx >= 0, sy >= 0, sx < Double(w-1), sy < Double(h-1) else { continue }
                        let i = Int(sy)*inRow+Int(sx)*4
                        let fx = sx-Double(Int(sx)), fy = sy-Double(Int(sy))
                        for k in 0..<4 {
                            let a = Double(src[i+k])*(1-fx)+Double(src[i+k+4])*fx
                            let b = Double(src[i+k+inRow])*(1-fx)+Double(src[i+k+inRow+4])*fx
                            dst[row*outRow+x*4+k] = UInt8(clamping:Int(a*(1-fy)+b*fy+0.5))
                        }
                    }
                }
            }
            return true
        }
    }
}
