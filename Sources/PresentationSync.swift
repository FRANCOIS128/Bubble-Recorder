import AppKit
import Carbon

/// Only route changes. Builds on the same slide must not rewind the script
/// or override a manual correction.
struct PresentationRoute {
    enum Input { case slide(Int), browser, other }
    enum Selection: Equatable { case slide(Int), demo }
    private var last: Selection?
    mutating func consume(_ input: Input) -> Selection? {
        let selection: Selection
        switch input {
        case .slide(let n) where n > 0: selection = .slide(n)
        case .browser: selection = .demo
        default: return nil
        }
        guard last != selection else { return nil }
        last = selection
        return selection
    }
    static func isBrowser(_ id: String) -> Bool {
        switch id.lowercased() {
        case "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome",
             "com.google.chrome.beta", "com.google.chrome.canary", "com.microsoft.edgemac",
             "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "company.thebrowser.browser",
             "com.brave.browser", "com.vivaldi.vivaldi", "com.operasoftware.opera",
             "app.zen-browser.zen", "com.openai.atlas", "com.openai.chatgptatlas": return true
        default: return false
        }
    }
}

/// Read the numeric slide index, never document contents. A running PID target
/// prevents requests from launching PowerPoint or changing its active window.
enum SlideReader {
    static let bundleID = "com.microsoft.Powerpoint"
    typealias AED = NSAppleEventDescriptor
    enum Reading: Equatable { case slide(Int), waiting, blocked, needsPermission }
    private static func code(_ string:String) -> OSType {
        string.utf8.reduce(0) { ($0 << 8) | OSType($1) }
    }
    private static func object(_ want:String, form:String, data:AED, in parent:AED) -> AED {
        let fields = AED.record()
        fields.setDescriptor(AED(typeCode:code(want)),forKeyword:code("want"))
        fields.setDescriptor(AED(enumCode:code(form)),forKeyword:code("form"))
        fields.setDescriptor(data,forKeyword:code("seld"))
        fields.setDescriptor(parent,forKeyword:code("from"))
        return fields.coerce(toDescriptorType:code("obj ")) ?? AED.null()
    }
    static func slideIndex(position:Bool = false, active:Bool = false) -> AED {
        let window = object("pSSw",form:"indx",data:AED(int32:1),in:AED.null())
        let path = (active ? ["AAPr","pSSw"] : []) + ["PSSv"] + (position ? ["ScSp"] : ["pSLD","SIdX"])
        return path.reduce(active ? AED.null() : window) { parent,key in
            object("prop",form:"prop",data:AED(typeCode:code(key)),in:parent)
        }
    }
    static func access(pid:pid_t, request:Bool) -> Reading {
        let target = AED(processIdentifier:pid)
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc,code("core"),code("getd"),request)
        switch status {
        case noErr: return .waiting
        case OSStatus(errAEEventWouldRequireUserConsent): return .needsPermission
        case OSStatus(errAEEventNotPermitted): return .blocked
        default: return .needsPermission
        }
    }
    static func read(pid:pid_t) -> Reading {
        let address = AED(processIdentifier:pid)
        for (position,active) in [(false,false),(true,false),(false,true)] {
            let event = AED(eventClass:code("core"),eventID:code("getd"),targetDescriptor:address,
                            returnID:AEReturnID(kAutoGenerateReturnID),transactionID:AETransactionID(kAnyTransactionID))
            event.setParam(slideIndex(position:position,active:active),forKeyword:code("----"))
            do {
                let reply = try event.sendEvent(options:[.waitForReply,.neverInteract,.dontRecord],timeout:0.45)
                let error = reply.paramDescriptor(forKeyword:code("errn"))?.int32Value ?? 0
                if error == errAEEventNotPermitted { return .blocked }
                if error == 0, let index = reply.paramDescriptor(forKeyword:code("----"))?.int32Value, index > 0 {
                    return .slide(Int(index))
                }
            } catch {
                let number = (error as NSError).code
                if number == errAEEventNotPermitted { return .blocked }
                if number == errAETimeout || number == procNotFound { return .waiting }
            }
        }
        return .waiting
    }
}

@MainActor
final class PresentationSync: ObservableObject {
    @Published private(set) var status: SlideReader.Reading = .waiting
    @Published private(set) var missingSlide: Int?
    var onSelection: ((PresentationRoute.Selection) -> Bool)?
    var canPoll: () -> Bool = { true }
    var allowRequest: () -> Bool = { false }
    private var route = PresentationRoute()
    private var loop: Task<Void,Never>?
    private var generation = 0
    private var authorizedPID: pid_t?
    private var requestedPID: pid_t?
    private var shownPID: pid_t?

    var message: String {
        if let n = missingSlide { return L("No script for slide \(n)","第 \(n) 页没有对应讲稿") }
        switch status {
        case .slide(let n): return L("Following PowerPoint · Slide \(n)","正在跟随 PowerPoint · 第 \(n) 页")
        case .waiting: return L("Waiting for a PowerPoint slide show","等待 PowerPoint 开始放映")
        case .needsPermission: return L("Allow PowerPoint access before recording","请先允许读取 PowerPoint 页码")
        case .blocked: return L("PowerPoint access is off · use manual cues","未授权 PowerPoint · 可手动切页")
        }
    }

    func setActive(_ enabled: Bool) {
        guard enabled != (loop != nil) else { return }
        generation += 1
        loop?.cancel()
        loop = nil
        authorizedPID = nil
        shownPID = nil
        route = PresentationRoute()
        missingSlide = nil
        status = .waiting
        guard enabled else { return }
        let token = generation
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll(token)
                try? await Task.sleep(nanoseconds:300_000_000)
            }
        }
    }

    func prepare() async {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier:SlideReader.bundleID).first else { return }
        let pid = app.processIdentifier
        requestedPID = pid
        status = await Task.detached(priority:.utility) { SlideReader.access(pid:pid,request:true) }.value
    }

    private func select(_ input: PresentationRoute.Input) {
        guard let next = route.consume(input) else { return }
        if onSelection?(next) == false, case .slide(let n) = next { missingSlide = n }
        else { missingSlide = nil }
    }

    private func poll(_ token: Int) async {
        guard canPoll(), let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else { return }
        if PresentationRoute.isBrowser(id) { select(.browser); return }
        guard id.caseInsensitiveCompare(SlideReader.bundleID) == .orderedSame else { return }
        let pid = app.processIdentifier
        if shownPID != pid { route = PresentationRoute(); shownPID = pid }
        if pid != authorizedPID {
            let ask = requestedPID != pid && allowRequest()
            if ask { requestedPID = pid }
            let access = await Task.detached(priority:.utility) { SlideReader.access(pid:pid,request:ask) }.value
            guard token == generation else { return }
            if status != access { status = access }
            guard access == .waiting else {
                try? await Task.sleep(nanoseconds:1_500_000_000)
                return
            }
            authorizedPID = pid
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        let reading = await Task.detached(priority:.userInitiated) { SlideReader.read(pid:pid) }.value
        guard token == generation, canPoll(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        if status != reading { status = reading }
        switch reading {
        case .slide(let number): select(.slide(number))
        case .blocked: authorizedPID = nil
        default: break
        }
    }
}
