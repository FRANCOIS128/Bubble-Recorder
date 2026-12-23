import AppKit
import CoreImage

/// Coordinates are normalized inside the recorded display, bottom-left origin.
/// A focus stores the crop as a translation in units of output width and height.
struct PointerEffects {
    struct Pulse {
        let position: CGPoint
        let age: CGFloat
    }
    struct Frame {
        var scale: CGFloat = 1
        var shift: CGPoint = .zero
        var pulses: [Pulse] = []

        func transform(_ bounds: CGRect) -> CGAffineTransform {
            CGAffineTransform(a:scale,b:0,c:0,d:scale,tx:-shift.x*bounds.width,ty:-shift.y*bounds.height)
        }

        func applying(to screen: CIImage, in bounds: CGRect) -> CIImage {
            let map = transform(bounds)
            var result = map.isIdentity ? screen : screen.clampedToExtent().transformed(by:map).cropped(to:bounds)
            let unit = max(0.6, min(bounds.width,bounds.height)/1080)
            for pulse in pulses {
                let p = pulse.position
                let center = CGPoint(x:p.x*bounds.width,y:p.y*bounds.height).applying(map)
                let radius = (9 + 32 * (1 - pow(1-pulse.age, 2))) * unit
                let opacity = 0.95 * (1-pulse.age*pulse.age)
                let box = CGRect(x:center.x-radius-6*unit,y:center.y-radius-6*unit,
                                 width:2*radius+12*unit,height:2*radius+12*unit)
                func disk(_ r: CGFloat, _ color: CIColor) -> CIImage {
                    let clear = CIColor(red:color.red,green:color.green,blue:color.blue,alpha:0)
                    return CIFilter(name:"CIRadialGradient",parameters:[
                        "inputCenter":CIVector(cgPoint:center), "inputRadius0":r-0.8,"inputRadius1":r+0.8,
                        "inputColor0":color,"inputColor1":clear
                    ])!.outputImage!.cropped(to:box)
                }
                func ring(_ width:CGFloat, _ color:CIColor) -> CIImage {
                    disk(radius+width*unit,color).applyingFilter("CISourceOutCompositing",parameters:[
                        kCIInputBackgroundImageKey:disk(radius-width*unit,.white)])
                }
                let halo = ring(3.1,CIColor(red:0.02,green:0.07,blue:0.17,alpha:0.43*opacity))
                let stroke = ring(1.7,CIColor(red:0.55,green:0.86,blue:1,alpha:opacity))
                result = stroke.composited(over:halo).composited(over:result)
            }
            return result
        }
    }

    static func normalized(_ location:CGPoint, mainTop:CGFloat, display:CGRect) -> CGPoint? {
        let point = CGPoint(x:location.x,y:mainTop-location.y)
        guard display.width > 0, display.height > 0, point.x >= display.minX, point.x < display.maxX,
              point.y > display.minY, point.y <= display.maxY else { return nil }
        return CGPoint(x:(point.x-display.minX)/display.width,y:(point.y-display.minY)/display.height)
    }

    private let zoom: CGFloat
    private let rings: Bool
    private var taps: [(CGPoint,Double)] = []
    private var last: Double?
    private var from = Frame(), to = Frame()

    init(zoom:CGFloat = 1, rings:Bool = false) {
        self.zoom = min(2,max(1,zoom))
        self.rings = rings
    }
    mutating func reset() {
        taps.removeAll()
        last = nil
        from = Frame()
        to = Frame()
    }
    mutating func click(_ point:CGPoint, at time:Double) {
        if rings {
            taps.removeAll { time-$0.1 >= 0.5 }
            if taps.count >= 5 { taps.removeFirst() }
            taps.append((point,time))
        }
        guard zoom > 1 else { return }
        func offset(_ coordinate:CGFloat) -> CGFloat { min(zoom-1,max(0,coordinate*zoom-0.5)) }
        from = sample(at:time)
        from.pulses = []
        to = Frame(scale:zoom,shift:CGPoint(x:offset(point.x),y:offset(point.y)))
        last = time
    }
    func sample(at time:Double) -> Frame {
        func smooth(_ value:Double) -> CGFloat {
            let v = min(1,max(0,value))
            return CGFloat(v*v*(3-2*v))
        }
        var frame = Frame()
        if let last {
            let age = time-last
            let into = smooth(age/0.38)
            let hold = 1-smooth((age-1.8)/0.52)
            frame.scale = 1 + ((from.scale-1)*(1-into) + (to.scale-1)*into)*hold
            frame.shift = CGPoint(x:(from.shift.x*(1-into)+to.shift.x*into)*hold,
                                  y:(from.shift.y*(1-into)+to.shift.y*into)*hold)
        }
        for (point,start) in taps where time >= start && time-start < 0.5 {
            frame.pulses.append(Pulse(position:point,age:CGFloat((time-start)*2)))
        }
        return frame
    }
}
