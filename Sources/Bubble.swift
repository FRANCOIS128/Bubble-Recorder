import AppKit
import AVFoundation
import SwiftUI

/// Points, relative to the selected display's lower left. Do not mix CGDisplayBounds
/// (top-left coordinates) with AppKit global coordinates, even on Retina displays.
struct BubbleGeometry {
    let screen: CGSize
    let diameter: CGFloat

    init(screen: CGSize, diameter: CGFloat) {
        self.screen = screen
        self.diameter = min(screen.width, screen.height, max(1, diameter.rounded()))
    }

    var travel: CGSize {
        CGSize(width: screen.width - diameter, height: screen.height - diameter)
    }

    func clamped(_ point: CGPoint) -> CGRect {
        CGRect(x: min(travel.width, max(0, point.x.rounded())),
               y: min(travel.height, max(0, point.y.rounded())),
               width: diameter, height: diameter)
    }

    // Top left, top right, bottom left, bottom right.
    func corner(_ index: Int) -> CGRect {
        let dx = min(24, travel.width / 2)
        let dy = min(index < 2 ? 48 : 24, travel.height / 2)
        return clamped(CGPoint(x: index % 2 == 0 ? dx : travel.width - dx,
                               y: index < 2 ? travel.height - dy : dy))
    }

    func snap(at origin: CGPoint) -> Int? {
        let point = clamped(origin).origin
        let column = point.x > travel.width / 2 ? 1 : 0
        let row = point.y > travel.height / 2 ? 0 : 2
        guard min(point.x, travel.width - point.x) <= 56,
              min(point.y, travel.height - point.y) <= 64 else { return nil }
        return row + column
    }

    func normalized(_ origin: CGPoint) -> CGPoint {
        let point = clamped(origin).origin
        return CGPoint(x: point.x / max(1, travel.width), y: point.y / max(1, travel.height))
    }

    func restored(_ position: CGPoint) -> CGRect {
        clamped(CGPoint(x: position.x * travel.width, y: position.y * travel.height))
    }
}

/// Automatic positions never enter the user's saved layout. All coordinates here
/// are points relative to the selected display, as in BubbleGeometry.
struct BubbleAvoidance {
    private var corner: Int?
    private var flight: (from: CGPoint, start: Double)?
    private var hoveredSince: Double?
    private var nextAllowed = 0.0
    private var waitForExit = false
    private(set) var temporary: CGRect?
    var moving: Bool { flight != nil }

    mutating func manualChange(keepCorner: Bool = false) {
        if !keepCorner { self = BubbleAvoidance() }
        hoveredSince = nil
        waitForExit = true
    }

    mutating func resize(in geometry: BubbleGeometry) {
        flight = nil
        temporary = corner.map(geometry.corner)
    }

    mutating func sample(pointer: CGPoint, time: Double, rect: CGRect, geometry: BubbleGeometry,
                         manual: Bool, reduceMotion: Bool) {
        if let flight, let corner {
            let end = geometry.corner(corner)
            let t = reduceMotion ? 1 : min(1, max(0, (time - flight.start) / 0.28))
            let eased = t * t * (3 - 2 * t)
            temporary = geometry.clamped(CGPoint(
                x: flight.from.x + (end.minX - flight.from.x) * eased,
                y: flight.from.y + (end.minY - flight.from.y) * eased))
            if t == 1 { self.flight = nil }
            return
        }
        // Require a deliberate hover, then leave the bubble in its new corner
        // instead of repeatedly crossing the presentation to return home.
        let onScreen = CGRect(origin: .zero, size: geometry.screen).contains(pointer)
        if !onScreen || !rect.insetBy(dx: -52, dy: -52).contains(pointer) { waitForExit = false }
        guard onScreen, !manual, !waitForExit, time >= nextAllowed,
              rect.insetBy(dx: -28, dy: -28).contains(pointer) else {
            hoveredSince = nil
            return
        }
        guard let entered = hoveredSince else { hoveredSince = time; return }
        guard time - entered >= 0.15 else { return }
        hoveredSince = nil
        nextAllowed = time + 0.8
        // Prefer a short move along the same edge. On a tiny display there
        // might be no safe alternative, in which case keep the panel still.
        func distance(_ index: Int) -> CGFloat {
            let target = geometry.corner(index)
            return hypot(target.midX - rect.midX, target.midY - rect.midY)
        }
        guard let target = (0..<4).filter({
            !geometry.corner($0).insetBy(dx: -52, dy: -52).contains(pointer)
        }).min(by: { distance($0) < distance($1) }) else { return }
        corner = target
        if reduceMotion {
            temporary = geometry.corner(target)
        } else {
            flight = (rect.origin, time)
        }
    }
}

private final class CameraPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Only BubbleGeometry constrains the panel. The visibleFrame changes between
    // fullscreen and ordinary Spaces as the menu bar and Dock appear.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

private final class CameraSurface: NSView {
    private let circle = CALayer()
    private let video = AVSampleBufferDisplayLayer()
    weak var owner: BubbleController?
    private var grab: NSPoint?
    private var wasDragged = false
    private var showingMenu = false
    var interacting: Bool { grab != nil || showingMenu }
    private var style = BubbleStyle()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        circle.masksToBounds = true
        circle.backgroundColor = NSColor.black.cgColor
        video.videoGravity = .resizeAspectFill
        circle.addSublayer(video)
        layer?.addSublayer(circle)
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityLabel() -> String? { L("Camera preview", "摄像头预览") }

    func apply(_ style: BubbleStyle) {
        self.style = style
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let size = CGSize(width: side, height: side)
        circle.bounds = CGRect(origin: .zero, size: size)
        circle.position = CGPoint(x: bounds.midX, y: bounds.midY)
        circle.cornerRadius = side / 2
        circle.borderWidth = style.border
        circle.borderColor = style.color.cgColor
        video.bounds = circle.bounds
        video.position = CGPoint(x: side / 2, y: side / 2)
        video.setAffineTransform(CGAffineTransform(scaleX: style.mirror ? -1 : 1, y: 1))
        if owner == nil {
            layer?.shadowPath = CGPath(ellipseIn: circle.frame, transform: nil)
            layer?.shadowRadius = 7
            layer?.shadowOffset = CGSize(width: 0, height: -2)
            layer?.shadowOpacity = style.shadow ? 0.24 : 0
        }
        CATransaction.commit()
    }

    func present(_ sample: CMSampleBuffer) {
        let renderer = video.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
        }
        if renderer.isReadyForMoreMediaData {
            renderer.enqueue(sample)
        }
    }

    func clear() {
        video.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { owner != nil }

    override func resetCursorRects() {
        if owner != nil { addCursorRect(bounds, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        guard let owner else { return }
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        let mouse = NSEvent.mouseLocation
        let origin = owner.globalOrigin
        wasDragged = false
        grab = CGPoint(x: mouse.x - origin.x, y: mouse.y - origin.y)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grab else { return }
        let mouse = NSEvent.mouseLocation
        wasDragged = true
        owner?.drag(to: CGPoint(x: mouse.x - grab.x, y: mouse.y - grab.y))
    }

    override func mouseUp(with event: NSEvent) {
        guard grab != nil else { return }
        grab = nil
        guard wasDragged else { return }
        owner?.endDrag(allowSnap: !event.modifierFlags.contains(.option))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let owner else { return super.scrollWheel(with: event) }
        guard event.momentumPhase.isEmpty else { return }
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 0.6 : 8
        owner.resize(to: style.diameter + scale * event.scrollingDeltaY)
    }

    override func magnify(with event: NSEvent) {
        owner?.resize(to: style.diameter * (1 + event.magnification))
    }

    override func rightMouseDown(with event: NSEvent) {
        guard owner != nil else { return }
        showingMenu = true
        defer { showingMenu = false }
        let menu = NSMenu()
        func add(_ title: String, action: Selector, tag: Int = 0) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = tag
        }
        for (title, size) in [(L("Small", "小"), 120), (L("Medium", "中"), 176), (L("Large", "大"), 240)] {
            add(title, action: #selector(sizeSelected), tag: size)
            if CGFloat(size) == style.diameter { menu.items.last?.state = .on }
        }
        menu.addItem(.separator())
        let corners = [L("Top Left", "左上角"), L("Top Right", "右上角"), L("Bottom Left", "左下角"), L("Bottom Right", "右下角")]
        for (index, title) in corners.enumerated() {
            add(title, action: #selector(cornerSelected), tag: index)
        }
        menu.addItem(.separator())
        add(L("Hide Camera", "隐藏摄像头"), action: #selector(hideCamera))
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func sizeSelected(_ item: NSMenuItem) { owner?.resize(to: CGFloat(item.tag)) }
    @objc private func cornerSelected(_ item: NSMenuItem) { owner?.place(item.tag) }
    @objc private func hideCamera() { owner?.onHide?() }
}

@MainActor
final class BubbleController {
    var active: Bool { panel.isVisible && panel.isOnActiveSpace && !panel.canBecomeKey }
    var onResize: ((CGFloat) -> Void)?
    var onMove: ((CGRect) -> Void)?
    var onHide: (() -> Void)?
    private(set) var placement = Placement()
    var rect: CGRect { placement.rect }
    private(set) var scene: CameraScene?
    private let defaults: UserDefaults
    private var ordinary: (diameter: CGFloat, visible: Bool)?
    private var transition: SceneTransition?
    private var transitionTimer: Timer?
    private var scenePending = false
    var avoidsPointer = false {
        didSet {
            guard oldValue != avoidsPointer else { return }
            refreshTracking()
            if shouldShow { arrange() }
        }
    }

    private let panel: CameraPanel
    private var avoidance = BubbleAvoidance()
    private var pointerTimer: Timer?
    private let surface = CameraSurface(frame: .zero)
    private var style = BubbleStyle()
    private var screenFrame = CGRect.zero
    private var positionKey = ""
    private var pinned: Int? = 1
    private var position = CGPoint(x: 1, y: 1)
    private var spaceObserver: NSObjectProtocol?
    private var shouldShow = false
    private var format: CMVideoFormatDescription?
    fileprivate weak var preview: CameraSurface?
    fileprivate var globalOrigin: CGPoint { panel.frame.origin }
    private var geometry: BubbleGeometry {
        BubbleGeometry(screen: screenFrame.size, diameter: style.diameter)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        panel = CameraPanel(contentRect: NSRect(x: 0, y: 0, width: 176, height: 176),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        placement.style.visible = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isExcludedFromWindowsMenu = true
        panel.sharingType = .none
        panel.animationBehavior = .none
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications,
                                    .fullScreenAuxiliary, .stationary, .ignoresCycle]
        surface.owner = self
        panel.contentView = surface
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.placement.style.visible else { return }
                self.arrange()
                self.panel.orderFrontRegardless()
            }
        }
    }

    deinit {
        pointerTimer?.invalidate()
        transitionTimer?.invalidate()
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    }

    private func refreshTracking() {
        guard avoidsPointer && shouldShow && transition == nil else {
            pointerTimer?.invalidate()
            pointerTimer = nil
            avoidance = BubbleAvoidance()
            panel.ignoresMouseEvents = transition != nil
            return
        }
        guard pointerTimer == nil else { return }
        avoidance = BubbleAvoidance()
        // Reading the pointer position needs no event tap or key monitoring.
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.trackPointer(at: NSEvent.mouseLocation, time: hostSeconds(),
                                  manual: self.surface.interacting || NSEvent.modifierFlags.contains(.option),
                                  reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            }
        }
        pointerTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func trackPointer(at mouse: CGPoint, time: Double, manual: Bool, reduceMotion: Bool) {
        guard avoidsPointer, shouldShow, transition == nil, !rect.isEmpty else { return }
        let local = CGPoint(x: mouse.x - screenFrame.minX, y: mouse.y - screenFrame.minY)
        let previous = avoidance.temporary
        avoidance.sample(pointer: local, time: time, rect: rect, geometry: geometry,
                         manual: manual, reduceMotion: reduceMotion)
        if previous != avoidance.temporary { arrange() }
        if panel.ignoresMouseEvents != avoidance.moving { panel.ignoresMouseEvents = avoidance.moving }
    }

    // Scene changes feed the ordinary style binding once. Animation steps publish
    // placement directly, so a transient diameter never gets saved to preferences.
    func applyScene(_ selected: CameraScene, current: BubbleStyle) -> BubbleStyle {
        if scene == nil { ordinary = (current.diameter, current.visible) }
        scene = selected
        let layout = selected.layout(in: defaults)
        pinned = layout.corner
        position = layout.position
        return changeScene(current, diameter: layout.diameter, visible: layout.visible)
    }

    func leaveScene(current: BubbleStyle) -> BubbleStyle {
        guard let ordinary else { return current }
        scene = nil
        self.ordinary = nil
        loadPosition()
        return changeScene(current, diameter: ordinary.diameter, visible: ordinary.visible)
    }

    private func changeScene(_ current: BubbleStyle, diameter: CGFloat, visible: Bool) -> BubbleStyle {
        avoidance = BubbleAvoidance()
        scenePending = true
        var result = current
        result.diameter = diameter
        result.visible = visible
        return result
    }

    func saveScene(_ selected: CameraScene, current: BubbleStyle) {
        // Never use the actual panel frame here: it may be mid-flight or parked
        // temporarily while avoiding the cursor.
        selected.save(SceneLayout(diameter: current.diameter, corner: pinned, visible: current.visible,
                                  position: position), in: defaults)
    }

    func resetScene(_ selected: CameraScene) {
        selected.save(selected.standard, in: defaults)
    }

    private func loadPosition() {
        pinned = 1
        position = CGPoint(x: 1, y: 1)
        if !positionKey.isEmpty, let saved = defaults.array(forKey: positionKey) as? [Double],
           saved.count == 3, (0...1).contains(saved[0]), (0...1).contains(saved[1]) {
            position = CGPoint(x: saved[0], y: saved[1])
            pinned = (0...3).first { Double($0) == saved[2] }
        }
    }

    private var destination: CGRect {
        avoidance.temporary ?? pinned.map { geometry.corner($0) } ?? geometry.restored(position)
    }

    func update(screen: NSScreen, style: BubbleStyle) {
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let uuid = id.flatMap { CGDisplayCreateUUIDFromDisplayID($0)?.takeRetainedValue() }
        let name = uuid.map { CFUUIDCreateString(nil, $0) as String } ?? screen.localizedName
        let key = "Bubble.position." + name
        let changedDisplay = key != positionKey || screenFrame != screen.frame
        if changedDisplay { avoidance = BubbleAvoidance() }
        if key != positionKey {
            positionKey = key
            if scene == nil { loadPosition() }
        }
        screenFrame = screen.frame
        let resized = self.style.diameter != style.diameter
        let visibilityChanged = shouldShow != style.visible
        if scenePending || changedDisplay || resized || visibilityChanged { cancelTransition() }
        self.style = style
        if resized { avoidance.resize(in: geometry) }
        panel.hasShadow = style.shadow
        shouldShow = style.visible
        if scenePending {
            scenePending = false
            if !changedDisplay && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                transition = SceneTransition(from: rect, visible: placement.style.visible,
                                             to: destination, show: shouldShow, start: hostSeconds())
            }
        }
        refreshTracking()
        if let transition, transitionTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { timer.invalidate(); return }
                    self.stepScene(at: hostSeconds(),
                                   reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                }
            }
            transitionTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            stepScene(at: transition.start, reduceMotion: false)
        } else {
            arrange()
        }
    }

    private func cancelTransition() {
        guard transition != nil else { return }
        transitionTimer?.invalidate()
        transitionTimer = nil
        transition = nil
        panel.ignoresMouseEvents = false
    }

    // Do not carry a half-hidden camera across a start or resume boundary.
    func prepareForCapture() {
        if !shouldShow { stepScene(at: hostSeconds(), reduceMotion: true) }
    }

    fileprivate func stepScene(at time: Double, reduceMotion: Bool) {
        guard let transition else { return }
        if let frame = transition.frame(at: time, reduceMotion: reduceMotion) {
            display(frame, visible: true)
        } else {
            cancelTransition()
            refreshTracking()
            arrange()
        }
    }

    func place(_ corner: Int) {
        guard (0...3).contains(corner) else { return }
        cancelTransition()
        refreshTracking()
        avoidance.manualChange()
        pinned = corner
        arrange()
        persist()
    }

    private func persist() {
        guard scene == nil, !positionKey.isEmpty else { return }
        defaults.set([Double(position.x), Double(position.y), Double(pinned ?? -1)],
                     forKey: positionKey)
    }

    private func arrange() {
        guard !screenFrame.isEmpty else { return }
        if transition != nil {
            display(rect, visible: true)
        } else {
            display(destination, visible: shouldShow)
        }
    }

    private func display(_ frame: CGRect, visible: Bool) {
        if !visible && panel.isVisible {
            panel.orderOut(nil)
            surface.clear()
        }
        let target = frame.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY)
        if panel.frame != target {
            let resized = panel.frame.size != target.size
            panel.setFrame(target, display: true)
            if resized { panel.invalidateShadow() }
        }
        let actual = panel.frame.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
        var presented = style
        presented.diameter = actual.width
        presented.visible = visible
        presented.border = min(style.border, max(0, actual.width / 2 - 1))
        if presented != placement.style {
            surface.apply(presented)
            surface.layoutSubtreeIfNeeded()
        }
        if visible && !panel.isVisible { panel.orderFrontRegardless() }
        if actual != rect || presented != placement.style {
            placement = Placement(rect: actual, style: presented)
            onMove?(actual)
        }
    }

    fileprivate func drag(to origin: CGPoint) {
        cancelTransition()
        refreshTracking()
        avoidance.manualChange()
        pinned = nil
        let local = CGPoint(x: origin.x - screenFrame.minX, y: origin.y - screenFrame.minY)
        position = geometry.normalized(local)
        arrange()
    }

    fileprivate func endDrag(allowSnap: Bool) {
        if allowSnap, let corner = geometry.snap(at: rect.origin) {
            place(corner)
        } else {
            persist()
        }
    }

    fileprivate func resize(to diameter: CGFloat) {
        let updated = min(400, max(80, diameter.rounded()))
        guard updated != style.diameter else { return }
        cancelTransition()
        refreshTracking()
        style.diameter = updated
        avoidance.manualChange(keepCorner: true)
        avoidance.resize(in: geometry)
        arrange()
        onResize?(updated)
    }

    // Both previews share the same image without copying through NSImage or CGImage.
    // Use host time here, independent of the movie clock, so pausing never stalls preview.
    func showFrame(_ pixelBuffer: CVPixelBuffer) {
        let inlineVisible = preview?.window?.isVisible == true && preview?.isHiddenOrHasHiddenAncestor == false
        guard panel.isVisible || inlineVisible else { return }
        if format.map({ CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: pixelBuffer) }) != true {
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer,
                                                              formatDescriptionOut: &format) == noErr else { return }
        }
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                       presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                       decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer,
                                                        formatDescription: format, sampleTiming: &timing,
                                                        sampleBufferOut: &sample) == noErr,
              let sample else { return }
        if panel.isVisible { surface.present(sample) }
        if inlineVisible { preview?.present(sample) }
    }

    func close() {
        cancelTransition()
        scenePending = false
        placement.style.visible = false
        shouldShow = false
        avoidsPointer = false
        panel.orderOut(nil)
        surface.clear()
        preview?.clear()
        format = nil
    }
}

struct CameraPreview: NSViewRepresentable {
    let controller: BubbleController
    let style: BubbleStyle

    func makeNSView(context: Context) -> NSView {
        let view = CameraSurface(frame: .zero)
        view.apply(style)
        controller.preview = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? CameraSurface else { return }
        controller.preview = view
        view.apply(style)
    }
}
