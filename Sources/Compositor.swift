import AppKit
import AVFoundation
import CoreImage
import Metal

/// ScreenCaptureKit supplies a clean display. AppKit and CI both use a bottom-left origin.
final class Compositor {
    let size: MovieSize
    private let context: CIContext
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private var style: BubbleStyle?
    private var diameter: CGFloat = 0
    private var mask: CIImage?
    private var rim: CIImage?
    private var shadow: CIImage?
    init(_ size: MovieSize) {
        self.size = size
        let options: [CIContextOption: Any] = [.cacheIntermediates: false, .workingColorSpace: NSNull()]
        if let gpu = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: gpu, options: options)
        } else {
            context = CIContext(options: options)
        }
    }
    private func circle(_ radius: CGFloat, _ color: CIColor) -> CIImage {
        let r = diameter / 2
        let edge = CIColor(red: color.red, green: color.green, blue: color.blue, alpha: 0)
        return CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: r, y: r), "inputRadius0": max(0, radius - 0.6),
            "inputRadius1": radius + 0.4, "inputColor0": color, "inputColor1": edge
        ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: diameter, height: diameter))
    }
    private func prepare(_ d: CGFloat, _ s: BubbleStyle) {
        guard diameter != d || style != s else { return }
        diameter = d
        style = s
        let stroke = s.border * d / max(1, s.diameter)
        let color = s.color.usingColorSpace(.sRGB) ?? .white
        mask = circle(d/2 - stroke, .white)
        rim = stroke > 0 ? circle(d/2, CIColor(cgColor: color.cgColor)) : nil
        let blur = d * 0.044
        shadow = s.shadow ? circle(d/2, CIColor(red: 0, green: 0, blue: 0, alpha: 0.35))
            .applyingGaussianBlur(sigma: blur)
            .transformed(by: CGAffineTransform(translationX: 0, y: -blur * 0.65)) : nil
    }
    func render(screen: CVPixelBuffer, camera: CVPixelBuffer?, placement: Placement,
                effects: PointerEffects.Frame = .init(), to pixel: CVPixelBuffer) {
        let bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        var frame = CIImage(cvPixelBuffer: screen)
        if frame.extent.size != bounds.size {
            let k = min(bounds.width / frame.extent.width, bounds.height / frame.extent.height)
            let fitted = frame.transformed(by: CGAffineTransform(scaleX: k, y: k))
            frame = fitted.transformed(by: CGAffineTransform(translationX: bounds.midX - fitted.extent.midX,
                      y: bounds.midY - fitted.extent.midY)).composited(over: CIImage(color: .black))
        }
        frame = effects.applying(to:frame.cropped(to:bounds), in:bounds)
        let rect = size.project(placement.rect)
        if placement.style.visible, let camera, rect.width > 2 {
            let d = rect.width
            prepare(d, placement.style)
            var face = CIImage(cvPixelBuffer: camera)
            let k = d / min(face.extent.width, face.extent.height)
            let sx = placement.style.mirror ? -k : k
            face = face.transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: k,
               tx: d/2 - sx * face.extent.midX, ty: d/2 - k * face.extent.midY))
            let move = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            if let shadow { frame = shadow.transformed(by: move).composited(over: frame) }
            if let rim { frame = rim.transformed(by: move).composited(over: frame) }
            frame = face.transformed(by: move).applyingFilter("CIBlendWithAlphaMask", parameters: [
                kCIInputBackgroundImageKey: frame, kCIInputMaskImageKey: mask!.transformed(by: move)
            ])
        }
        context.render(frame.cropped(to: bounds), to: pixel, bounds: bounds, colorSpace: rgb)
    }
}
