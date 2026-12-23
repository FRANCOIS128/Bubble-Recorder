import CoreImage
import CoreVideo
import Foundation

@main struct EyeContactTest {
    static func frame(width: Int, height: Int) -> CVPixelBuffer {
        var image: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        precondition(CVPixelBufferCreate(nil,width,height,kCVPixelFormatType_32BGRA,
                                         attrs as CFDictionary,&image) == kCVReturnSuccess)
        return image!
    }

    static func submit(_ effect: PortraitBlur, _ camera: CVPixelBuffer, at t: Double = 1) -> CVPixelBuffer {
        let signal = DispatchSemaphore(value:0)
        var image: CVPixelBuffer?
        effect.submit(camera,time:t,id:"test") { result, time, id in
            precondition(time == t && id == "test")
            image = result
            signal.signal()
        }
        precondition(signal.wait(timeout:.now()+15) == .success)
        return image!
    }

    // Vision coordinates are bottom left. Pixel rows run down from the top.
    static func sample() -> CVPixelBuffer {
        let image = frame(width:320,height:192)
        CVPixelBufferLockBaseAddress(image,[])
        defer { CVPixelBufferUnlockBaseAddress(image,[]) }
        for y in 0..<192 {
            let row = (CVPixelBufferGetBaseAddress(image)! + y*CVPixelBufferGetBytesPerRow(image))
                .assumingMemoryBound(to:UInt32.self)
            for x in 0..<320 {
                let dx = x - (x < 160 ? 111 : 231), dy = y - 67
                row[x] = dx*dx + dy*dy <= 16 ? 0xff141414 : 0xffeeeeee
            }
        }
        return image
    }

    static func centroid(_ image: CVPixelBuffer, at x: Int) -> CGPoint {
        CVPixelBufferLockBaseAddress(image,.readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
        var total = 0.0, cx = 0.0, cy = 0.0
        for y in 45..<82 {
            let row = (CVPixelBufferGetBaseAddress(image)! + y*CVPixelBufferGetBytesPerRow(image))
                .assumingMemoryBound(to:UInt8.self)
            for i in x-28...x+28 {
                let weight = Double(238 - min(238,Int(row[i*4])))
                cx += Double(i)*weight
                cy += Double(y)*weight
                total += weight
            }
        }
        return CGPoint(x:cx / total,y:cy / total)
    }

    static func face(dx: Double = 7, dy: Double = -4, openness: Double = 20,
                     yaw: Double = 0, confidence: Double = 1) -> EyeContact.Face {
        func eye(_ x: Double, _ height: Double) -> EyeContact.Eye {
            let contour = (0..<12).map { i -> CGPoint in
                let phase = 2 * Double.pi * Double(i)/12
                return CGPoint(x:x+26*cos(phase),y:128.5+height/2*sin(phase))
            }
            return EyeContact.Eye(outline:contour, pupil:CGPoint(x:x+dx,y:128.5+dy))
        }
        return EyeContact.Face(left:eye(104.5,openness),right:eye(224.5,20),
                               confidence:confidence,yaw:yaw,pitch:0)
    }

    // Optional developer fixture. Use a local portrait, e.g. the public
    // grace_hopper.jpg bundled with Matplotlib. No image is written to disk.
    static func portrait(_ path: String) {
        let source = CIImage(contentsOf:URL(fileURLWithPath:path))!
        let context = CIContext()
        let input = frame(width:1280,height:720)
        let bounds = CGRect(x:0,y:0,width:1280,height:720)
        let scale = 720 / source.extent.height
        let transform = CGAffineTransform(a:scale,b:0,c:0,d:scale,
                                          tx:640-source.extent.midX*scale,ty:0)
        let checker = CIFilter(name:"CICheckerboardGenerator",parameters:["inputWidth":6])!.outputImage!
        context.render(source.transformed(by:transform).composited(over:checker),to:input,bounds:bounds,
                       colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!)
        let detector = EyeContact.vision()
        guard let face = detector(input) else { print("FAIL portrait detection"); exit(1) }
        print("PASS Vision located both pupils, confidence",face.confidence)
        let effect = PortraitBlur()
        effect.setEyeContact(1)
        for blur in [false,true] {
            effect.setEnabled(blur)
            let output = submit(effect,input,at:0)
            if !blur && output !== input {
                CVPixelBufferLockBaseAddress(input,.readOnly)
                CVPixelBufferLockBaseAddress(output,.readOnly)
                defer {
                    CVPixelBufferUnlockBaseAddress(input,.readOnly)
                    CVPixelBufferUnlockBaseAddress(output,.readOnly)
                }
                let regions = [face.left,face.right].map { eye in
                    eye.outline.reduce(CGRect.null) { rect,p in
                        rect.union(CGRect(x:p.x,y:p.y,width:1,height:1))
                    }.insetBy(dx:-5,dy:-5)
                }
                var changes = [0,0]
                for row in 0..<720 {
                    let a = (CVPixelBufferGetBaseAddress(input)! + row*CVPixelBufferGetBytesPerRow(input))
                        .assumingMemoryBound(to:UInt32.self)
                    let b = (CVPixelBufferGetBaseAddress(output)! + row*CVPixelBufferGetBytesPerRow(output))
                        .assumingMemoryBound(to:UInt32.self)
                    for x in 0..<1280 where a[x] != b[x] {
                        let point = CGPoint(x:x,y:720-row)
                        guard let index = regions.firstIndex(where:{ $0.contains(point) }) else {
                            print("FAIL change outside eye region",point)
                            exit(1)
                        }
                        changes[index] += 1
                    }
                }
                precondition(changes.allSatisfy { $0 > 0 })
                print("PASS pixel changes confined to eye regions",changes)
            }
            let start = ProcessInfo.processInfo.systemUptime
            var processed = 0
            for i in 1...60 {
                autoreleasepool {
                    if submit(effect,input,at:Double(i)/30) !== input { processed += 1 }
                }
            }
            print("720p blur",blur,"processed",processed,"of 60, mean ms/frame",
                  (ProcessInfo.processInfo.systemUptime-start)*1000/60)
        }
    }

    static func main() throws {
        let input = sample()
        var observation: EyeContact.Face? = face()
        var masks = 0
        let effect = PortraitBlur(makeSegmenter:{ { _ in masks += 1; return nil } },
                                  makeEyes:{ EyeContact(detect:{ _ in observation }) })
        precondition(submit(effect,input) === input)
        effect.setEyeContact(1)
        let result = submit(effect,input)
        precondition(result !== input && masks == 0)
        for x in [104,224] {
            let before = centroid(input,at:x), after = centroid(result,at:x)
            let left = before.x-after.x, up = before.y-after.y
            print("Pupil moved left/up",left,up)
            precondition(left > 1 && left <= 4.5 && up > 1 && up <= 4.5)
        }
        precondition(centroid(input,at:104) == CGPoint(x:111,y:67))
        effect.setEyeContact(0.5)
        let half = centroid(submit(effect,input),at:104)
        precondition(half.x > centroid(result,at:104).x && half.x < 111)
        for invalid: EyeContact.Face? in [nil,face(openness:3, yaw:0),face(yaw:0.7),face(confidence:0.46),
                                         face(dx:0,dy:0,openness:3),face(dy:0,openness:10),
                                         face(dx:26),face(dx:.nan),face(dx:0,dy:1)] {
            observation = invalid
            precondition(submit(effect,input) === input)
        }
        observation = face()
        effect.setEyeContact(1)
        _ = submit(effect,input,at:2)
        observation = face(dx:-7)
        let reversal = centroid(submit(effect,input,at:2+1.0/30),at:104)
        guard abs(reversal.x-111) < 1 else { print("FAIL tracking jitter",reversal); exit(1) }
        let changed = centroid(submit(effect,input,at:3),at:104)
        precondition(changed.x > 113)
        observation = face(openness:3)
        precondition(submit(effect,input,at:3.03) === input)
        observation = face()
        let reopened = centroid(submit(effect,input,at:3.07),at:104)
        precondition(reopened.x < 109)
        effect.setEnabled(true)
        precondition(submit(effect,input) !== input && masks == 1)
        effect.setEyeContact(0)
        precondition(submit(effect,input) === input && masks == 2)
        effect.setEnabled(false)
        precondition(submit(effect,input) === input && masks == 2)
        effect.setEyeContact(.nan)
        precondition(submit(effect,input) === input)
        let actual = PortraitBlur()
        actual.setEyeContact(1)
        precondition(submit(actual,input) === input)
        print("PASS binocular correction, bounded offsets, strength, blink, pose, confidence and switches")
        if CommandLine.arguments.count == 2 { portrait(CommandLine.arguments[1]) }
    }
}
