import AppKit
import ScreenCaptureKit

/// Regression check against the WindowServer output, not NSView.cacheDisplay.
/// Only this test's synthetic prompter window is eligible for capture.
@MainActor @main
final class PromptDisplayTest: NSObject, NSApplicationDelegate {
    private let prompt = PromptPanel()
    private var failures = [String]()
    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let delegate = PromptDisplayTest()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {try await check()}
            catch { print("FAILED:",error.localizedDescription); failures.append("capture") }
            prompt.hide()
            print(failures.isEmpty ? "PASS visible current line in all WindowServer samples" : "FAIL missing or misplaced highlighted text: \(failures)")
            fflush(stdout)
            exit(failures.isEmpty ? 0 : 1)
        }
    }
    private func check() async throws {
        guard CGPreflightScreenCaptureAccess() else { print("No screen access for test");exit(2) }
        guard CommandLine.arguments.count == 2 else {print("Usage: PromptDisplayTest fresh-output-directory");exit(2)}
        let text=(0..<50).map { i in "Example \(i+1) describes a result from our experiment." + (i%3==2 ? "\n" : "") }.joined(separator:"\n")
        let doc = ScriptText(text)
        guard let screen=NSScreen.screens.first, let win=NSApp.windows.first(where:{$0.windowNumber==Int(prompt.windowID)}) else { exit(3) }
        // This is a separate synthetic-only test process. Never change the app's sharing policy.
        win.sharingType = .readOnly
        prompt.configure(text:text,fontSize:16,opacity:0.55)
        prompt.show(on: screen)
        defer { prompt.hide() }
        win.setFrame(NSRect(x:screen.frame.midX-275,y:screen.frame.midY-101,width:550,height:202),display:true)
        try await Task.sleep(nanoseconds:150_000_000)
        let all = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        guard let fixture = all.windows.first(where:{$0.windowID==prompt.windowID && $0.owningApplication?.processID==getpid()}) else { print("Missing fixture"); exit(4) }
        let filter=SCContentFilter(desktopIndependentWindow:fixture)
        let config=SCStreamConfiguration()
        config.width=1100; config.height=404; config.showsCursor=false
        config.ignoreShadowsSingleWindow=true
        config.shouldBeOpaque=false
        let output = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        var current = 0
        prompt.onSeek = { [weak self] offset in
            current = doc.wordRanges.firstIndex { NSMaxRange($0) > offset } ?? doc.words.count-1
            self?.prompt.display(sentence:doc.sentences[doc.sentence(atWord:current)],word:doc.wordRanges[current],playing:false,status:"135 wpm")
        }
        let steps = [(16,0),(16,1),(16,5),(16,24),(16,49),(16,0),(27,4),(42,19),(60,48),(16,0)]
        for (step, pair) in steps.enumerated() {
            let (font,sentence) = pair
            let index=doc.firstWord(inSentence:sentence)
            prompt.configure(text:text,fontSize:CGFloat(font),opacity:0.55)
            prompt.display(sentence:doc.sentences[sentence],word:doc.wordRanges[index],playing:false,status:"135 wpm")
            if step == steps.count-1 {
                try await Task.sleep(nanoseconds:300_000_000)
                for delta: Int32 in [-1,-1,-1,-1,-1,-1,-1,1,1] {
                    guard let event=CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:delta,wheel2:0,wheel3:0),
                          let view=win.contentView else { exit(5) }
                    event.flags = []
                    let prior = current
                    view.scrollWheel(with:NSEvent(cgEvent:event)!)
                    if delta < 0 ? current <= prior : current >= prior { failures.append("wheel direction") }
                    try await Task.sleep(nanoseconds:50_000_000)
                }
            }
            try await Task.sleep(nanoseconds:360_000_000)
            let frame=try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
            let rep=NSBitmapImageRep(cgImage:frame)
            let tag="\(step)-\(font)-\(sentence)"
            try rep.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent(tag+".png"))
            var ink=0, topInk=0, accent=0
            for y in stride(from:28,to:302,by:2) {
                for x in stride(from:44,to:1056,by:3) {
                    guard let c=rep.colorAt(x:x,y:y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.8, c.redComponent > 0.73, c.greenComponent > 0.65 else {continue}
                    ink += 1
                    if y < 208 {topInk += 1; if c.redComponent-c.blueComponent > 0.21 {accent += 1} }
                }
            }
            print(tag,"all",ink,"top",topInk,"current word",accent)
            if topInk < 65 || accent < 7 {failures.append(tag)}
        }
    }
}
