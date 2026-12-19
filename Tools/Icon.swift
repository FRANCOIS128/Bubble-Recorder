// Run from the project root. All geometry is vector-drawn in macOS points.
import AppKit
let base = URL(fileURLWithPath: "Resources/AppIcon.iconset")
try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
func ink(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16)/255, green: CGFloat((hex>>8)&255)/255,
            blue: CGFloat(hex&255)/255, alpha: alpha)
}
func render(_ n: Int, _ dest: URL) throws {
    let b = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let graphics = NSGraphicsContext(bitmapImageRep: b)!
    NSGraphicsContext.current = graphics
    let context = graphics.cgContext
    let s = CGFloat(n)/1024
    context.scaleBy(x: s, y: s)
    let tile = NSBezierPath(roundedRect:NSRect(x:100,y:100,width:824,height:824), xRadius:186, yRadius:186)
    context.saveGState()
    context.setShadow(offset: CGSize(width:0,height:-15*s), blur: 28*s, color: ink(0x000000,0.26).cgColor)
    ink(0x22242D).setFill()
    tile.fill()
    context.restoreGState()
    NSGradient(starting:ink(0x17191F), ending:ink(0x393F4D))!.draw(in:tile,angle:90)
    ink(0xFFFFFF,0.15).setStroke()
    tile.lineWidth = 4
    tile.stroke()
    func disk(_ x: CGFloat,_ y: CGFloat,_ r: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn:NSRect(x:x-r,y:y-r,width:2*r,height:2*r))
    }
    let ring = disk(492,532,260)
    ring.lineWidth = n < 48 ? 65 : 50
    ink(0xFBFBFE).setStroke()
    ring.stroke()
    let center = disk(492,532,162)
    NSGradient(starting:ink(0xED243F),ending:ink(0xFF6153))!.draw(in:center,angle:80)
    ink(0x1E222B).setFill()
    disk(705,326,146).fill()
    ink(0xF6F7FA).setFill()
    disk(705,326,116).fill()
    if n >= 32 {
        ink(0x303542).setFill()
        disk(705,356,35).fill()
        let person = NSBezierPath()
        person.move(to:NSPoint(x:638,y:281))
        person.curve(to:NSPoint(x:772,y:281),controlPoint1:NSPoint(x:647,y:332),controlPoint2:NSPoint(x:763,y:332))
        person.curve(to:NSPoint(x:638,y:281),controlPoint1:NSPoint(x:747,y:240),controlPoint2:NSPoint(x:663,y:240))
        person.fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    try b.representation(using:.png, properties:[:])!.write(to:dest)
}
for d in [16,32,128,256,512] {
    for m in [1,2] {
        try render(d*m, base.appendingPathComponent("icon_\(d)x\(d)"+(m == 2 ? "@2x" : "")+".png"))
    }
}
try render(1024, URL(fileURLWithPath:"Resources/AppIcon.png"))
