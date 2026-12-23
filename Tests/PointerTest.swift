import AppKit
import CoreImage

@main
struct PointerTest {
    static func main() {
        let display = CGRect(x:-1440, y:160, width:1440, height:900)
        let bounds = CGRect(x:0,y:0,width:1920,height:1200)
        // Global Quartz mouse coordinates use a different origin from AppKit.
        let p = PointerEffects.normalized(CGPoint(x:-1080, y:305), mainTop:1140, display:display)!
        precondition(p == CGPoint(x:0.25,y:0.75))
        precondition(PointerEffects.normalized(CGPoint(x:70,y:500),mainTop:1140,display:display) == nil)
        var effect = PointerEffects(zoom:1.5,rings:true)
        effect.click(p,at:1)
        precondition(effect.sample(at:1).scale == 1)
        let a = effect.sample(at:1.19)
        precondition(a.scale > 1.1 && a.scale < 1.5 && a.pulses.count == 1)
        let b = effect.sample(at:1.6)
        precondition(b.scale == 1.5 && b.pulses.isEmpty)
        let edge = CGPoint(x:0.99,y:0.01)
        effect.click(edge,at:1.6)
        precondition(b.transform(bounds) == effect.sample(at:1.6).transform(bounds))
        for i in 0...120 {
            let t = 1.6 + Double(i)/30
            let out = bounds.applying(effect.sample(at:t).transform(bounds))
            precondition(out.insetBy(dx:-0.001,dy:-0.001).contains(bounds))
        }
        precondition(effect.sample(at:5.6).transform(bounds).isIdentity)
        for _ in 0..<100 { effect.click(edge,at:6) }
        precondition(effect.sample(at:6.1).pulses.count <= 5)
        effect.reset()
        precondition(effect.sample(at:6.15).pulses.isEmpty && effect.sample(at:6.15).scale == 1)
        var ring = PointerEffects(zoom:1,rings:true)
        ring.click(p,at:0)
        precondition(ring.sample(at:0.2).scale == 1 && ring.sample(at:0.2).pulses.count == 1)
        print("PASS pointer geometry, negative origins, zoom edges, rapid clicks, easing and reset")
    }
}
