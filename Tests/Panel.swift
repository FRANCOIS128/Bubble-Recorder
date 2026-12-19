
// Appended to a temporary copy of Bubble.swift by panel-test.sh so the test can
// exercise the file-private drag handlers without expanding the production API.
@MainActor
private func runPanelChecks() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let previous = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let screen = NSScreen.screens[0]
    var style = BubbleStyle()
    let bubble = BubbleController()
    var last = CGRect.zero
    bubble.onMove = { last = $0 }
    bubble.onResize = { style.diameter = $0; bubble.update(screen:screen,style:style) }
    bubble.update(screen:screen,style:style)
    let panel = app.windows.first { $0 is CameraPanel }!
    let geo = BubbleGeometry(screen:screen.frame.size,diameter:176)
    precondition(panel.isVisible && !panel.canBecomeKey && !panel.canBecomeMain)
    precondition(panel.collectionBehavior.contains([.canJoinAllSpaces,.fullScreenAuxiliary,.canJoinAllApplications]))
    func check(_ r: CGRect) {
        precondition(bubble.rect == r && last == r)
        precondition(panel.frame == r.offsetBy(dx:screen.frame.minX,dy:screen.frame.minY))
    }
    for k in 0..<4 {
        let p = CGPoint(x:k%2 == 0 ? screen.frame.minX+2 : screen.frame.maxX-177,
                        y:k<2 ? screen.frame.maxY-177 : screen.frame.minY+2)
        bubble.drag(to:p)
        bubble.endDrag(allowSnap:true)
        check(geo.corner(k))
    }
    bubble.drag(to:CGPoint(x:screen.frame.minX+5,y:screen.frame.minY+8))
    bubble.endDrag(allowSnap:false)
    check(CGRect(x:5,y:8,width:176,height:176))
    bubble.drag(to:CGPoint(x:screen.frame.minX+250,y:screen.frame.minY+230))
    bubble.endDrag(allowSnap:true)
    check(CGRect(x:250,y:230,width:176,height:176))
    for d in [120,176,240,303] {
        bubble.resize(to:CGFloat(d))
        precondition(panel.frame.width == CGFloat(d) && panel.frame.height == CGFloat(d))
        check(bubble.rect)
    }
    let expected = bubble.rect
    style.visible = false
    bubble.update(screen:screen,style:style)
    precondition(!panel.isVisible)
    bubble.close()
    let next = BubbleController()
    style.visible = true
    next.update(screen:screen,style:style)
    precondition(next.active && next.rect == expected)
    precondition(NSWorkspace.shared.frontmostApplication?.processIdentifier == previous)
    next.close()
    print("PASS. Real NSPanel, four corner snaps, free movement, bypass snap, 4 sizes, hide and restore, persistent position, no focus change.")
}
MainActor.assumeIsolated { runPanelChecks() }
