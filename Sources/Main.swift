import AppKit
import SwiftUI
import AVFoundation

private final class ControlsPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var studio: Studio!
    private var window: NSWindow!
    private var panel: ControlsPanel!
    private var status: NSStatusItem!
    private var quitting = false
    private var observations = [NSObjectProtocol]()
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        studio = Studio()
        let content = NSHostingController(rootView:MainView(studio:studio,keys:studio.keys))
        content.sizingOptions = []
        window = NSWindow(contentViewController:content)
        window.title = "Bubble Recorder"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled,.closable,.miniaturizable]
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.delegate = self
        window.setContentSize(MainView.windowSize)
        window.center()
        panel = ControlsPanel(contentRect:NSRect(x:0,y:0,width:318,height:46),
            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces,.canJoinAllApplications,.stationary,.ignoresCycle,.fullScreenAuxiliary]
        panel.sharingType = .none
        panel.contentView = NSHostingView(rootView:HUDView(studio:studio))
        studio.present = { [weak self] in self?.show() }
        studio.dismiss = { [weak self] in self?.window.orderOut(nil) }
        studio.hud = { [weak self] screen in self?.showHUD(screen) }
        studio.finished = { [weak self] in
            if self?.quitting == true { NSApp.reply(toApplicationShouldTerminate:true) }
        }
        installMenus()
        for name in [NSApplication.didChangeScreenParametersNotification,.AVCaptureDeviceWasConnected,.AVCaptureDeviceWasDisconnected] {
            observations.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.studio.refresh() }
            })
        }
        studio.setup()
        show()
        if CommandLine.arguments.contains("--verify-prompt") || CommandLine.arguments.contains("--voice-fixture") {
            Task { await PromptCheck.run(studio:studio,window:window) }
        } else if CommandLine.arguments.contains("--rehearsal"), !studio.uiCheck {
            Task { await rehearse() }
        } else if studio.uiCheck {
            Task { await checkWindow() }
        } else if CommandLine.arguments.contains("--check-access") {
            Task {
                for access in [Access.camera, .microphone, .screen] {
                    let value = await studio.request(access)
                    print("Access", access.rawValue, value); fflush(stdout)
                    if !value { break }
                }
                for _ in 0..<7 {
                    try? await Task.sleep(nanoseconds:1_000_000_000)
                    print(studio.diagnostic); fflush(stdout)
                }
                NSApp.terminate(nil)
            }
        }
    }

    // Opt-in diagnostic launch for local acceptance testing. Never request or grant
    // access in this mode. Normal Finder launches always wait for Start Recording.
    private func rehearse() async {
        guard Access.screen.allowed, Access.camera.allowed, Access.microphone.allowed,
              studio.wantsCamera, studio.wantsMic, !studio.system else {
            print("Missing permission or unexpected sources. No recording started."); fflush(stdout)
            NSApp.terminate(nil); return
        }
        window.titleVisibility = .visible
        window.title = "Local rehearsal • 5 minutes • Stop at any time"
        for _ in 0..<6 {
            try? await Task.sleep(nanoseconds:1_000_000_000)
            print(studio.diagnostic); fflush(stdout)
        }
        guard studio.canChange, studio.cameraReady, studio.micReady, window.isVisible else {
            print("Device check failed."); fflush(stdout); NSApp.terminate(nil); return
        }
        let space = NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.activeSpaceDidChangeNotification,
                                                   object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                print("Space changed",self.studio.timeText,self.studio.diagnostic); fflush(stdout)
            }
        }
        defer { NSWorkspace.shared.notificationCenter.removeObserver(space) }
        studio.begin()
        var pauseChecked = false
        var previous = ""
        while true {
            try? await Task.sleep(nanoseconds:500_000_000)
            if studio.preflightWarning != nil {
                studio.resolveCheck(false)
                print("Rehearsal canceled by input or storage check.")
            }
            if studio.phase == .review || studio.phase == .setup { break }
            guard studio.recording else { continue }
            if studio.elapsed % 10 == 0 || !studio.reminder.isEmpty {
                let mark = studio.timeText + " " + studio.reminder
                if mark != previous { print(mark, studio.diagnostic); fflush(stdout); previous = mark }
            }
            if studio.elapsed >= 301 && !pauseChecked && studio.phase == .recording {
                pauseChecked = true
                studio.pause()
                try? await Task.sleep(nanoseconds:2_000_000_000)
                if studio.phase == .paused { studio.pause() }
            }
            if studio.elapsed >= 304 { studio.stop() }
        }
        print("Finished",studio.file?.lastPathComponent ?? "no file",studio.issue ?? "-"); fflush(stdout)
        if studio.phase == .review { NSApp.terminate(nil) }
    }

    // Render this app's own view tree without capturing other windows or accessing devices.
    private func checkWindow() async {
        for (name,mode) in [("light",NSAppearance.Name.aqua),("dark",NSAppearance.Name.darkAqua)] {
            window.appearance = NSAppearance(named:mode)
            try? await Task.sleep(nanoseconds:500_000_000)
            guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { continue }
            view.cacheDisplay(in:view.bounds,to:rep)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Bubble-\(UUID().uuidString)-\(name).png")
            do {
                try rep.representation(using:.png,properties:[:])?.write(to:url)
                print("UI",name,window.isVisible,view.bounds,url.path,"keys",studio.keys.problem ?? "registered")
            } catch { print(error) }
        }
        if let flag = CommandLine.arguments.firstIndex(of:"--ui-check"),
           let path = CommandLine.arguments.dropFirst(flag+1).first,
           path.hasSuffix(".mp4"), FileManager.default.fileExists(atPath:path) {
            for cycle in 1...3 {
                window.orderOut(nil)
                studio.phase = .saving
                studio.review(URL(fileURLWithPath:path))
                studio.video?.isMuted = true
                studio.video?.play()
                for _ in 0..<100 {
                    if (studio.video?.currentTime().seconds ?? 0) > 0.15 { break }
                    try? await Task.sleep(nanoseconds:50_000_000)
                }
                print("Preview",cycle,window.isVisible,studio.video?.currentTime().seconds ?? -1)
                studio.setup()
                try? await Task.sleep(nanoseconds:200_000_000)
            }
        }
        fflush(stdout)
        NSApp.terminate(nil)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard let studio, studio.canChange, window.isVisible else { return }
        studio.refresh()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let studio else { return .terminateNow }
        if studio.recording || studio.phase == .saving || studio.phase == .preparing || studio.phase == .counting {
            quitting = true
            if studio.recording { studio.stop() } else { studio.cancel() }
            return .terminateLater
        }
        studio.releaseDevices()
        return .terminateNow
    }
    func windowWillClose(_ notification: Notification) {
        if studio.phase == .preparing || studio.phase == .counting { studio.cancel(closing:true) }
        if studio.canChange { studio.releaseDevices() }
        studio.video?.pause()
    }
    private func showHUD(_ screen: NSScreen?) {
        guard let screen else { panel.orderOut(nil); return }
        if !panel.isVisible {
            panel.setFrameOrigin(NSPoint(x:screen.frame.midX - panel.frame.width/2, y:screen.visibleFrame.minY+18))
        }
        panel.orderFrontRegardless()
    }
    @objc private func show() {
        if studio.canChange && !window.isVisible { studio.setup() }
        if window.contentView?.bounds.size != MainView.windowSize { window.setContentSize(MainView.windowSize) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    @objc private func control(_ sender: NSMenuItem) { studio.action(sender.tag) }
    @objc private func toggleHUD() { studio.showHUD.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }
    private func installMenus() {
        let bar = NSMenu()
        let item = NSMenuItem()
        bar.addItem(item)
        let appMenu = NSMenu()
        item.submenu = appMenu
        appMenu.addItem(withTitle:"About Bubble Recorder",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle:"Show Recorder",action:#selector(show),keyEquivalent:"0").target = self
        appMenu.addItem(withTitle:"Close Window",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle:"Quit Bubble Recorder",action:#selector(quit),keyEquivalent:"q").target = self
        let edit = NSMenu(title:"Edit")
        let editItem = NSMenuItem(title:"Edit",action:nil,keyEquivalent:"")
        bar.addItem(editItem)
        editItem.submenu = edit
        edit.addItem(withTitle:"Undo",action:Selector(("undo:")),keyEquivalent:"z")
        edit.addItem(withTitle:"Redo",action:Selector(("redo:")),keyEquivalent:"Z")
        edit.addItem(.separator())
        edit.addItem(withTitle:"Cut",action:#selector(NSText.cut(_:)),keyEquivalent:"x")
        edit.addItem(withTitle:"Copy",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
        edit.addItem(withTitle:"Paste",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
        edit.addItem(withTitle:"Select All",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
        NSApp.mainMenu = bar
        status = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName:"record.circle",accessibilityDescription:"Bubble Recorder")
        status.button?.toolTip = "Bubble Recorder"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        status.menu = menu
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle:"Show Recorder",action:#selector(show),keyEquivalent:"").target = self
        menu.addItem(.separator())
        if studio.recording {
            menu.addItem(withTitle:studio.timeText,action:nil,keyEquivalent:"").isEnabled = false
        }
        let titles = [studio.recordLabel,studio.phase == .paused ? "Resume" : "Pause",
                      studio.style.visible ? "Hide Camera" : "Show Camera",
                      studio.muted ? "Unmute Microphone" : "Mute Microphone",
                      studio.prompt.visible ? "Hide Teleprompter" : "Show Teleprompter",
                      studio.prompt.playing ? "Pause Script" : "Play Script",
                      "Retake last \(studio.retakeSeconds) seconds"]
        let enabled = [studio.phase == .review || studio.canChange || studio.phase == .counting || studio.recording,studio.recording,
                       studio.wantsCamera && studio.cameraReady,studio.wantsMic && studio.micReady,
                       studio.prompt.loaded && (studio.canChange || studio.recording),
                       studio.prompt.visible && studio.phase != .paused,studio.recording]
        for (i,title) in titles.enumerated() {
            let item = menu.addItem(withTitle:title+"     "+studio.keys.label(i),action:#selector(control(_:)),keyEquivalent:"")
            item.tag = i; item.target = self; item.isEnabled = enabled[i] && !studio.prompt.editing
        }
        if studio.recording {
            let sub = NSMenu()
            let item = menu.addItem(withTitle:"Retake…",action:nil,keyEquivalent:"")
            item.submenu = sub
            for (index,seconds) in [5,10,15].enumerated() {
                let choice = sub.addItem(withTitle:"Last \(seconds) seconds",action:#selector(control(_:)),keyEquivalent:"")
                choice.tag = 8+index; choice.target = self
            }
            if studio.canUndoRetake {
                let undo = menu.addItem(withTitle:"Undo Retake",action:#selector(control(_:)),keyEquivalent:"")
                undo.tag = 7; undo.target = self
            }
        }
        let toggle = menu.addItem(withTitle:"Floating Controls",action:#selector(toggleHUD),keyEquivalent:"")
        toggle.target = self
        toggle.state = studio.showHUD ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle:"Quit Bubble Recorder",action:#selector(quit),keyEquivalent:"").target = self
    }
}
