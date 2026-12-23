import AppKit
import QuartzCore

private final class ReadingWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class ReadingButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
}

private struct ReadingGuide: Equatable {
    var title = ""
    var index = 0
    var count = 0
    var time = ""
    var compact = ""
    var warning = false
    var isVisible: Bool { count > 0 || !time.isEmpty }
}

/// TextKit drawing rather than NSTextView/NSScrollView: no insertion point, selection,
/// find panel, context menu or other windows, even when the presenter clicks the text.
private final class ScriptSurface: NSView {
    override var isFlipped: Bool { true }
    weak var owner: PromptPanel?
    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let container = NSTextContainer(size: CGSize(width: 500, height: CGFloat.greatestFiniteMagnitude))
    private var fontSize: CGFloat = 26
    private var opacity = 0.55
    private var sentence = NSRange()
    private var word = NSRange()
    private var status = ""
    private var guide = ReadingGuide()
    private var playing = false
    private var offset: CGFloat = 0
    private var animation: Timer?
    private var scrollDelta: CGFloat = 0
    private var buttons = [Int: ReadingButton]()
    private var gesture: (point: CGPoint, frame: CGRect, edges: Set<NSRectEdge>)?
    private var page: CGRect {
        let top: CGFloat = guide.isVisible ? 36 : 14
        return CGRect(x:22,y:top,width:max(1,bounds.width-44),height:max(1,bounds.height-top-50))
    }
    private let accent = NSColor(srgbRed: 1, green: 0.87, blue: 0.53, alpha: 1)

    override init(frame: NSRect) {
        super.init(frame: frame)
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        setAccessibilityRole(.group)
        addButtons(0...6)
        refreshLanguage()
    }

    private func addButtons(_ indices: ClosedRange<Int>) {
        for index in indices {
            let button = ReadingButton(frame: .zero)
            button.title = ""
            button.isBordered = false
            button.refusesFirstResponder = true
            button.imagePosition = .imageOnly
            button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: index == 0 ? 22 : 12, weight: .medium)
            button.contentTintColor = .white.withAlphaComponent(index == 0 ? 1 : 0.82)
            button.tag = index
            button.target = self
            button.action = #selector(pressed)
            addSubview(button)
            buttons[index] = button
        }
    }

    required init?(coder: NSCoder) { nil }
    @objc private func pressed(_ button: NSButton) { owner?.onAction?(button.tag) }

    private var controls: [(symbol: String, title: String)] {
        [
            playing ? ("pause.circle.fill", L("Pause", "暂停")) : ("play.circle.fill", L("Play", "播放")),
            ("backward.fill", L("Previous sentence", "上一句")),
            ("forward.fill", L("Next sentence", "下一句")),
            ("backward.end.fill", L("Rewind", "回到开头")),
            ("xmark", L("Hide teleprompter", "隐藏提词器")),
            ("minus", L("Decrease font size", "减小字号")),
            ("plus", L("Increase font size", "增大字号")),
            ("chevron.left", L("Previous page", "上一页")),
            ("chevron.right", L("Next page", "下一页"))
        ]
    }

    func setGuide(_ next:ReadingGuide) {
        guard guide != next else { return }
        let relayout = guide.isVisible != next.isVisible || (guide.count > 0) != (next.count > 0)
        guide = next
        if guide.count > 0 && buttons[7] == nil {
            addButtons(7...8)
            refreshLanguage()
        } else if guide.count == 0 {
            for index in 7...8 { buttons.removeValue(forKey:index)?.removeFromSuperview() }
        }
        buttons[7]?.isEnabled = guide.index > 0
        buttons[8]?.isEnabled = guide.index + 1 < guide.count
        if relayout { needsLayout = true }
        needsDisplay = true
    }

    func refreshLanguage() {
        setAccessibilityLabel(L("Teleprompter", "提词器"))
        // No separate tooltip windows over the presentation.
        for (index, control) in controls.enumerated() {
            buttons[index]?.image = NSImage(systemSymbolName: control.symbol, accessibilityDescription: control.title)
            buttons[index]?.setAccessibilityLabel(control.title)
        }
    }

    func configure(text: String, font: CGFloat, alpha: Double) {
        opacity = min(1, max(0, alpha))
        needsDisplay = true
        let changed = !storage.string.utf16.elementsEqual(text.utf16)
        guard changed || font != fontSize else { return }
        if changed {
            sentence = NSRange()
            word = NSRange()
            scrollDelta = 0
            setAccessibilityValue("")
        }
        fontSize = min(78, max(12, font))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = (fontSize * 0.18).rounded()
        paragraph.paragraphSpacing = (fontSize * 0.24).rounded()
        storage.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.56), .paragraphStyle: paragraph
        ]))
        highlight()
        align(animated: false)
    }

    // All ranges stay in NSString/TextKit UTF-16 coordinates, including for CJK and emoji.
    private func clipped(_ r: NSRange) -> NSRange {
        guard r.location >= 0, r.location < storage.length else { return NSRange() }
        return NSRange(location: r.location, length: min(max(0, r.length), storage.length-r.location))
    }
    private func highlight() {
        if sentence.length > 0 {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: NSColor.white, forCharacterRange: sentence)
        }
        if word.length > 0 {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: accent, forCharacterRange: word)
        }
    }

    func update(sentence: NSRange, word: NSRange, playing: Bool, status: String) {
        if self.playing != playing {
            self.playing = playing
            refreshLanguage()
        }
        if self.status != status {
            self.status = status
            needsDisplay = true
        }
        let next = clipped(sentence), emphasis = clipped(word)
        guard self.sentence != next || self.word != emphasis else { return }
        if self.sentence != next {
            let text = (storage.string as NSString).substring(with: next)
            setAccessibilityValue(text)
        }
        for r in [self.sentence, self.word] where r.length > 0 {
            layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: r)
        }
        self.sentence = next
        self.word = emphasis
        highlight()
        needsDisplay = true
        align(animated: window?.isVisible == true)
    }

    override func layout() {
        super.layout()
        buttons[7]?.frame = CGRect(x:12,y:7,width:26,height:26)
        buttons[8]?.frame = CGRect(x:39,y:7,width:26,height:26)
        for (index, x) in [(3, CGFloat(10)), (1, 42), (0, 76), (2, 111),
                           (5, bounds.width-135), (6, bounds.width-79), (4, bounds.width-44)] {
            buttons[index]?.frame = CGRect(x: x, y: bounds.height-38, width: 32, height: 32)
        }
        container.containerSize = CGSize(width: page.width, height: CGFloat.greatestFiniteMagnitude)
        align(animated: false)
    }

    // Draw in the already-excluded panel. Reserve time and advice first so a
    // long slide title can never displace the pace cue on a narrow display.
    private func drawGuide() {
        guard guide.isVisible else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let font = NSFont.monospacedDigitSystemFont(ofSize:12,weight:.semibold)
        var attrs: [NSAttributedString.Key:Any] = [
            .font:font, .foregroundColor:guide.warning ? accent : NSColor.white,
            .paragraphStyle:style
        ]
        let margin: CGFloat = 20
        let left: CGFloat = guide.count > 0 ? 72 : margin
        let available = bounds.width-left-margin
        let fullWidth = ceil((guide.time as NSString).size(withAttributes:attrs).width)
        let fullFits = fullWidth < available - (guide.count > 0 ? 160 : 100)
        let time = (fullFits ? guide.time : guide.compact) as NSString
        let width = min(available,ceil(time.size(withAttributes:attrs).width)+2)
        let x = bounds.width-margin-width
        time.draw(in:CGRect(x:x,y:12,width:width,height:18),withAttributes:attrs)
        let title = guide.count > 0 ? "\(guide.index+1)/\(guide.count)   \(guide.title)" : guide.title
        attrs[.foregroundColor] = NSColor.white.withAlphaComponent(0.87)
        (title as NSString).draw(in:CGRect(x:left,y:12,width:max(0,x-left-10),height:18),withAttributes:attrs)
    }

    func settle() {
        layoutSubtreeIfNeeded()
        align(animated: false)
    }

    private var position: Int { word.length > 0 ? word.location : sentence.location }
    private func readingLine() -> CGRect {
        guard storage.length > 0 else { return .zero }
        let glyph = layoutManager.glyphIndexForCharacter(at: position)
        guard glyph < layoutManager.numberOfGlyphs else { return .zero }
        return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    }

    private func align(animated: Bool) {
        let line = readingLine()
        let lead = max(0, min(line.height, (page.height-line.height) * 0.32))
        let target = max(0, (line.minY-lead).rounded())
        animation?.invalidate()
        animation = nil
        let distance = target - offset
        guard animated, abs(distance) > 0.5, abs(distance) < page.height * 1.7,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            offset = target
            needsDisplay = true
            return
        }
        let start = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0/60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let t = min(1, (CACurrentMediaTime()-start) / 0.24)
                self.offset = target - distance * (1-t) * (1-t) * (1-t)
                self.needsDisplay = true
                if t >= 1 { timer.invalidate(); self.animation = nil }
            }
        }
        animation = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    override func draw(_ dirtyRect: NSRect) {
        // Repaint the translucent background from scratch on every word update.
        NSGraphicsContext.current?.cgContext.clear(dirtyRect)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 18, yRadius: 18)
        NSColor(srgbRed: 0.028, green: 0.035, blue: 0.052, alpha: opacity).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.17).setStroke()
        shape.stroke()
        drawGuide()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: page).addClip()
        let context = NSGraphicsContext.current?.cgContext
        context?.beginTransparencyLayer(in: page, auxiliaryInfo: nil)
        let visible = CGRect(x: 0, y: offset, width: page.width, height: page.height)
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        let origin = CGPoint(x: page.minX, y: page.minY-offset)
        if word.length > 0 {
            let span = layoutManager.glyphRange(forCharacterRange: word, actualCharacterRange: nil)
            layoutManager.enumerateLineFragments(forGlyphRange: span) { [self] _, _, _, line, _ in
                let area = layoutManager.boundingRect(forGlyphRange: NSIntersectionRange(span, line), in: container)
                    .offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -2, dy: 0)
                accent.withAlphaComponent(0.15).setFill()
                NSBezierPath(roundedRect: area, xRadius: 5, yRadius: 5).fill()
            }
        }
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.7)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        layoutManager.drawGlyphs(forGlyphRange: glyphs, at: origin)
        NSGraphicsContext.restoreGraphicsState()
        // Fade only the ends of the scrolling text. The translucent background and the
        // current reading line stay legible, including at large type sizes.
        let fade = max(0, min(fontSize * 0.85, (page.height-fontSize*1.5)*0.32))
        if let context, fade > 1, let mask = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(),
                                                       colorComponents: [1, 1, 1, 0], locations: [0, 1], count: 2) {
            // The live window composites destinationIn over the entire clip.
            // Extend the opaque start of each ramp across the rest of the page,
            // otherwise the top and bottom ramps erase each other's text.
            context.setBlendMode(.destinationIn)
            let bottom = CGPoint(x: page.midX, y: page.maxY)
            context.drawLinearGradient(mask, start: CGPoint(x: bottom.x, y: bottom.y-fade), end: bottom, options: [.drawsBeforeStartLocation])
            if offset > 0 {
                let top = CGPoint(x: page.midX, y: page.minY)
                context.drawLinearGradient(mask, start: CGPoint(x: top.x, y: top.y+fade), end: top, options: [.drawsBeforeStartLocation])
            }
            context.setBlendMode(.normal)
        }
        context?.endTransparencyLayer()
        NSGraphicsContext.restoreGraphicsState()

        let y = bounds.height-44
        NSColor.white.withAlphaComponent(0.14).setFill()
        NSRect(x: 16, y: y, width: bounds.width-32, height: 1).fill()
        if storage.length > 0 {
            accent.withAlphaComponent(0.7).setFill()
            let progress = CGFloat(position + word.length) / CGFloat(storage.length)
            NSRect(x: 16, y: y, width: (bounds.width-32)*progress, height: 1).fill()
        }
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key:Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.78), .paragraphStyle: para
        ]
        (status as NSString).draw(in: NSRect(x: 144, y: y+14, width: max(0, bounds.width-280), height: 18),
                                  withAttributes: attributes)
        ("Aa" as NSString).draw(in: NSRect(x: bounds.width-103, y: y+14, width: 24, height: 18),
                                 withAttributes: attributes)
        NSColor.white.withAlphaComponent(0.34).setStroke()
        for i in [CGFloat(18), 22] {
            NSBezierPath.strokeLine(from: .init(x: bounds.width-i, y: bounds.height-7),
                                    to: .init(x: bounds.width-7, y: bounds.height-i))
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        addCursorRect(page, cursor: .openHand)
        for x in [CGFloat(0), bounds.width-8] {
            addCursorRect(NSRect(x: x, y: 0, width: 8, height: bounds.height), cursor: .resizeLeftRight)
        }
        for y in [CGFloat(0), bounds.height-8] {
            addCursorRect(NSRect(x: 0, y: y, width: bounds.width, height: 8), cursor: .resizeUpDown)
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let pt = event.locationInWindow
        var edges = Set<NSRectEdge>()
        if pt.x < 9 { edges.insert(.minX) }
        if pt.x > bounds.width-9 { edges.insert(.maxX) }
        if pt.y < 9 { edges.insert(.minY) }
        if pt.y > bounds.height-9 { edges.insert(.maxY) }
        if pt.x > bounds.width-27 && pt.y < 27 { edges = [.minY, .maxX] }
        gesture = (window.convertPoint(toScreen: pt), window.frame, edges)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let (start, frame, edges) = gesture, let window else { return }
        let current = window.convertPoint(toScreen: event.locationInWindow)
        let dx = current.x-start.x, dy = current.y-start.y
        if edges.isEmpty {
            owner?.place(frame.offsetBy(dx: dx, dy: dy))
        } else {
            let loX = edges.contains(.minX) ? min(frame.maxX-382, frame.minX+dx) : frame.minX
            let loY = edges.contains(.minY) ? min(frame.maxY-158, frame.minY+dy) : frame.minY
            let hiX = edges.contains(.maxX) ? max(frame.minX+382, frame.maxX+dx) : frame.maxX
            let hiY = edges.contains(.maxY) ? max(frame.minY+158, frame.maxY+dy) : frame.maxY
            owner?.place(CGRect(x: loX, y: loY, width: hiX-loX, height: hiY-loY))
        }
    }
    override func mouseUp(with event: NSEvent) {
        gesture = nil
        owner?.remember()
    }

    override func scrollWheel(with event: NSEvent) {
        guard storage.length > 0, event.momentumPhase.isEmpty else { return }
        if event.modifierFlags.contains(.option) {
            let unit: CGFloat = event.hasPreciseScrollingDeltas ? 0.003 : 0.05
            owner?.onOpacityChange?(Double(event.scrollingDeltaY * unit))
            scrollDelta = 0
            return
        }
        if event.phase.contains(.began) { scrollDelta = 0 }
        let h = max(1, readingLine().height)
        scrollDelta -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : h)
        let lines = Int(scrollDelta/h)
        guard lines != 0 else { return }
        scrollDelta -= CGFloat(lines)*h
        let point = CGPoint(x: 1, y: max(0, readingLine().midY + CGFloat(max(-5, min(5, lines)))*h))
        let glyph = layoutManager.glyphIndex(for: point, in: container)
        let index = glyph < layoutManager.numberOfGlyphs ? layoutManager.characterIndexForGlyph(at: glyph) : storage.length-1
        let text = storage.string as NSString
        var match = text.rangeOfCharacter(from: .alphanumerics, options: [],
                                          range: NSRange(location: index, length: storage.length-index))
        if lines < 0 && match.location >= position {
            // A blank line has no token. Find the previous word rather than
            // getting stuck when scrolling backwards through paragraph breaks.
            match = text.rangeOfCharacter(from: .alphanumerics, options: .backwards,
                                          range: NSRange(location: 0, length: index))
        }
        let target = match.location == NSNotFound ? (lines < 0 ? 0 : storage.length-1) : match.location
        owner?.onSeek?(text.rangeOfComposedCharacterSequence(at: target).location)
    }
}

@MainActor
final class PromptPanel {
    var onAction: ((Int) -> Void)?
    var onSeek: ((Int) -> Void)?
    var onOpacityChange: ((Double) -> Void)?
    private let window: ReadingWindow
    private let surface: ScriptSurface
    private var spaceObserver: NSObjectProtocol?
    private var area = CGRect.zero
    private var key = ""
    private var shown = false
    var windowID: CGWindowID { CGWindowID(max(0, window.windowNumber)) }
    var frame: CGRect { window.frame }
    var isVisible: Bool { window.isVisible }

    init() {
        let initial = CGRect(x: 0, y: 0, width: 550, height: 202)
        window = ReadingWindow(contentRect: initial, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        surface = ScriptSurface(frame: initial)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.canHide = false
        window.isMovable = false
        window.becomesKeyOnlyIfNeeded = true
        window.isExcludedFromWindowsMenu = true
        window.sharingType = .none
        window.animationBehavior = .none
        window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue-2)
        window.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary,
                                     .stationary, .ignoresCycle]
        surface.owner = self
        window.contentView = surface
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.shown else { return }
                self.window.orderFrontRegardless()
            }
        }
    }

    deinit {
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    }

    func show(on screen: NSScreen) {
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let uuid = id.flatMap { CGDisplayCreateUUIDFromDisplayID($0)?.takeRetainedValue() }
        key = "Prompt.geometry." + (uuid.map { CFUUIDCreateString(nil, $0) as String } ?? screen.localizedName)
        area = screen.frame
        area.size.height -= max(32, screen.safeAreaInsets.top+8)
        if let saved = UserDefaults.standard.array(forKey: key) as? [Double],
           saved.count == 4, saved.allSatisfy({ $0.isFinite }) {
            let x = area.minX + max(0, area.width-saved[2]) * saved[0]
            let y = area.minY + max(0, area.height-saved[3]) * saved[1]
            place(CGRect(x: x, y: y, width: saved[2], height: saved[3]))
        } else {
            resetPosition()
        }
        shown = true
        window.orderFrontRegardless()
        surface.settle()
    }

    func resetPosition() {
        guard !area.isEmpty else { return }
        place(CGRect(x: area.midX-275, y: area.maxY-202, width: 550, height: 202))
        remember()
    }

    fileprivate func place(_ proposed: CGRect) {
        let w = min(area.width, max(382, proposed.width.rounded()))
        let h = min(area.height, max(158, proposed.height.rounded()))
        let x = min(area.maxX-w, max(area.minX, proposed.minX.rounded()))
        let y = min(area.maxY-h, max(area.minY, proposed.minY.rounded()))
        window.setFrame(CGRect(x: x, y: y, width: w, height: h), display: true)
    }

    fileprivate func remember() {
        guard !key.isEmpty else { return }
        let x = (frame.minX-area.minX)/max(1, area.width-frame.width)
        let y = (frame.minY-area.minY)/max(1, area.height-frame.height)
        UserDefaults.standard.set([Double(x), Double(y), Double(frame.width), Double(frame.height)], forKey: key)
    }

    /// Render only this view for local UI diagnostics. No display capture is involved.
    func snapshot() -> Data? {
        surface.layoutSubtreeIfNeeded()
        guard let image = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) else { return nil }
        surface.cacheDisplay(in: surface.bounds, to: image)
        return image.representation(using: .png, properties: [:])
    }

    func hide() {
        shown = false
        window.orderOut(nil)
        surface.settle()
    }
    func configure(text: String, fontSize: CGFloat, opacity: Double) {
        surface.configure(text: text, font: fontSize, alpha: opacity)
    }
    func refreshLanguage() {
        surface.refreshLanguage()
    }
    func display(sentence: NSRange, word: NSRange, playing: Bool, status: String) {
        surface.update(sentence: sentence, word: word, playing: playing, status: status)
    }
    func guide(title:String,index:Int,count:Int,time:String,compact:String,warning:Bool) {
        surface.setGuide(ReadingGuide(title:title,index:index,count:count,time:time,compact:compact,warning:warning))
    }
}
