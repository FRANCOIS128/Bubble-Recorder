import AppKit

// A deterministic UI fixture. Render the actual production text and buttons
// on top of a sample slide and check that both backgrounds are still visible.
@main
struct ContrastTest {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let panel = PromptPanel()
        let script = "Here is our first result.\nNotice how the second model learns from new examples.\nWe will now test it on new data."
        let sentence = "Notice how the second model learns from new examples."
        let text = script as NSString
        panel.configure(text:script,fontSize:24,opacity:Teleprompter().opacity)
        panel.display(sentence:text.range(of:sentence),word:text.range(of:"second"),playing:true,status:"135 wpm")
        panel.show(on: NSScreen.screens.first!)
        panel.resetPosition()
        defer { panel.hide() }
        let size = NSSize(width:760,height:330)
        let backing = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1520,pixelsHigh:660,bitsPerSample:8,
                         samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        backing.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:backing)
        let bounds = NSRect(origin:.zero,size:size)
        let paper = NSColor(srgbRed:0.962,green:0.97,blue:0.99,alpha:1)
        let ink = NSColor(srgbRed:0.045,green:0.13,blue:0.245,alpha:1)
        paper.setFill()
        bounds.fill()
        let axis:CGFloat = 40
        let data: [CGFloat] = [90, 120, 138, 100, 155, 170, 183, 190, 226, 245]
        for (i,height) in data.enumerated() {
            let box = NSRect(x:42+CGFloat(i)*69,y:axis,width:55,height:height)
            NSColor(srgbRed:0.045,green:0.39,blue:0.61,alpha:0.42+0.052*CGFloat(i)).setFill()
            NSBezierPath(roundedRect:box,xRadius:5,yRadius:5).fill()
            ("\(i+1)" as NSString).draw(at:NSPoint(x:box.midX-5,y:18),withAttributes:[
                .font:NSFont.monospacedDigitSystemFont(ofSize:12,weight:.medium),.foregroundColor:ink])
        }
        ("Model accuracy by epoch" as NSString).draw(at:NSPoint(x:42,y:280),withAttributes:[
            .font:NSFont.systemFont(ofSize:24,weight:.semibold),.foregroundColor:ink])
        let overlay = NSImage(data:panel.snapshot()!)!
        overlay.draw(in:NSRect(x:105,y:64,width:550,height:202),from:.zero,operation:.sourceOver,fraction:1)
        NSGraphicsContext.restoreGraphicsState()
        let left = backing.colorAt(x:232,y:200)!.usingColorSpace(.sRGB)!
        let right = backing.colorAt(x:1280,y:200)!.usingColorSpace(.sRGB)!
        precondition(left.redComponent > right.redComponent + 0.12 && right.blueComponent > right.redComponent+0.1)
        if CommandLine.arguments.count == 2 {
            try backing.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments[1]),options:.withoutOverwriting)
        }
        print("PASS sample slide colors remain distinct under the real prompter at its default opacity")
    }
}
