import AppKit

@main struct PresentationSyncTest {
    static func main() {
        var route = PresentationRoute()
        precondition(PresentationRoute.isBrowser("com.apple.Safari"))
        precondition(PresentationRoute.isBrowser("com.google.Chrome"))
        precondition(!PresentationRoute.isBrowser("com.apple.finder"))
        precondition(!PresentationRoute.isBrowser("com.google.Chrome.helper"))
        precondition(route.consume(.slide(1)) == .slide(1))
        precondition(route.consume(.slide(1)) == nil)
        precondition(route.consume(.slide(2)) == .slide(2))
        precondition(route.consume(.other) == nil)
        precondition(route.consume(.browser) == .demo)
        precondition(route.consume(.browser) == nil)
        precondition(route.consume(.other) == nil)
        precondition(route.consume(.slide(2)) == .slide(2))
        precondition(route.consume(.slide(2)) == nil)
        precondition(route.consume(.slide(5)) == .slide(5))
        precondition(route.consume(.slide(0)) == nil)
        precondition(route.consume(.slide(3)) == .slide(3))
        precondition(route.consume(.browser) == .demo)
        precondition(route.consume(.slide(4)) == .slide(4))
        // PowerPoint frame references must be read-only and bound to the intended window.
        let object = SlideReader.slideIndex()
        precondition(object.descriptorType == 0x6F626A20)
        precondition(object.forKeyword(0x73656C64)?.typeCodeValue == 0x53496458)
        print("PASS page changes, duplicates, browser transitions, backwards jump and PowerPoint index descriptor")
    }
}
