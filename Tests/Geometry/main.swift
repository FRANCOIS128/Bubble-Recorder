import AppKit
var count = 0
for screen in [CGSize(width:1512,height:982), CGSize(width:1920,height:1080),
               CGSize(width:1080,height:1920), CGSize(width:1280,height:720),
               CGSize(width:3008,height:1692)] {
    for d in [CGFloat(80),120,176,240,313,400] {
        let geom = BubbleGeometry(screen: screen, diameter:d)
        let other = BubbleGeometry(screen: screen, diameter:d+31)
        let bounds = CGRect(origin:.zero,size:screen)
        for i in 0..<4 {
            let rect = geom.corner(i)
            precondition(geom.snap(at:rect.origin) == i)
            precondition(bounds.contains(rect))
            precondition(geom.restored(geom.normalized(rect.origin)) == rect)
            precondition(other.snap(at:other.corner(i).origin) == i)
            precondition(other.corner(i).width == d+31)
            count += 5
        }
        let center = CGPoint(x:geom.travel.width/2,y:geom.travel.height/2)
        precondition(geom.snap(at:center) == nil)
        count += 1
        for x in stride(from:-100,to:Int(screen.width)+200,by:47) {
            for y in stride(from:-200,to:Int(screen.height)+200,by:29) {
                let point = CGPoint(x:x,y:y)
                let rect = geom.clamped(point)
                precondition(bounds.contains(rect))
                let norm = geom.normalized(point)
                precondition(geom.restored(norm) == rect)
                precondition(bounds.contains(other.restored(norm)))
                let origin = CGPoint(x:-3024,y:617)
                precondition(rect.offsetBy(dx:origin.x,dy:origin.y).offsetBy(dx:-origin.x,dy:-origin.y) == rect)
                let size = MovieSize(points:screen,pixels:CGSize(width:screen.width*2,height:screen.height*2),native:false)
                let projected = size.project(rect)
                precondition(projected.width == projected.height)
                precondition(abs(projected.midX - rect.midX * CGFloat(size.width) / screen.width) <= 0.50001)
                precondition(abs(projected.midY - rect.midY * CGFloat(size.height) / screen.height) <= 0.50001)
                count += 7
            }
        }
    }
}
print("\(count) checks passed")
let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BubbleNames-"+UUID().uuidString)
let time = Date(timeIntervalSince1970: 123456)
let a = try MoviePaths(directory:directory,now:time)
try Data([1]).write(to:a.final,options:.withoutOverwriting)
let b = try MoviePaths(directory:directory,now:time)
try Data([2]).write(to:b.partial,options:.withoutOverwriting)
let c = try MoviePaths(directory:directory,now:time)
precondition(c.final != a.final && c.final != b.final && b.final != a.final)
let original = try Data(contentsOf:a.final)
precondition(original == Data([1]))
print("Same-second final and partial file collision checks passed")
