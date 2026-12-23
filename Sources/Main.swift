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
        installMainMenu()
        installStatusItem()
        observations.append(NotificationCenter.default.addObserver(
            forName: LanguageSettings.changed, object: nil, queue: .main
        ) { [weak self] _ in
            // The user may still be interacting with the old NSMenu.
            DispatchQueue.main.async { [weak self] in
                self?.installMainMenu()
                self?.studio.prompt.refreshLanguage()
            }
        })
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
                // A denied diagnostic must never leave live inputs running
                // behind a privacy alert while waiting for the user to dismiss it.
                for _ in 0..<7 {
                    try? await Task.sleep(nanoseconds:1_000_000_000)
                    print(studio.diagnostic); fflush(stdout)
                }
                studio.releaseDevices()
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
        window.title = L("Local rehearsal • 5 minutes • Stop at any time", "本机彩排 • 5 分钟 • 可随时停止")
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
        if studio.postProcessing {
            let alert = NSAlert()
            alert.messageText = L("Finish editing before quitting", "退出前请先结束编辑")
            alert.informativeText = L("Finish or cancel the export and close the open panel first.",
                                      "请等待导出完成或取消导出，再关闭当前面板。")
            alert.runModal()
            return .terminateCancel
        }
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
    @objc private func leaveScene() { studio.selectScene(nil) }
    @objc private func selectPage(_ sender:NSMenuItem) { studio.prompt.goToPage(sender.tag) }
    @objc private func automation() {
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc private func openMovie() { studio.openMovie() }
    @objc private func toggleHUD() { studio.showHUD.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }
    private func installMainMenu() {
        let bar = NSMenu()
        let item = NSMenuItem()
        bar.addItem(item)
        let appMenu = NSMenu()
        item.submenu = appMenu
        appMenu.addItem(withTitle:L("About Bubble Recorder", "关于 Bubble Recorder"),action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle:L("Show Recorder", "显示录制窗口"),action:#selector(show),keyEquivalent:"0").target = self
        appMenu.addItem(withTitle:L("Open Recording…", "打开录制视频…"),action:#selector(openMovie),keyEquivalent:"o").target = self
        appMenu.addItem(withTitle:L("Close Window", "关闭窗口"),action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        appMenu.addLanguageMenu()
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle:L("Quit Bubble Recorder", "退出 Bubble Recorder"),action:#selector(quit),keyEquivalent:"q").target = self
        let edit = NSMenu(title:L("Edit", "编辑"))
        let editItem = NSMenuItem(title:L("Edit", "编辑"),action:nil,keyEquivalent:"")
        bar.addItem(editItem)
        editItem.submenu = edit
        edit.addItem(withTitle:L("Undo", "撤销"),action:Selector(("undo:")),keyEquivalent:"z")
        edit.addItem(withTitle:L("Redo", "重做"),action:Selector(("redo:")),keyEquivalent:"Z")
        edit.addItem(.separator())
        edit.addItem(withTitle:L("Cut", "剪切"),action:#selector(NSText.cut(_:)),keyEquivalent:"x")
        edit.addItem(withTitle:L("Copy", "拷贝"),action:#selector(NSText.copy(_:)),keyEquivalent:"c")
        edit.addItem(withTitle:L("Paste", "粘贴"),action:#selector(NSText.paste(_:)),keyEquivalent:"v")
        edit.addItem(withTitle:L("Select All", "全选"),action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
        NSApp.mainMenu = bar
    }
    private func installStatusItem() {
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
        menu.addItem(withTitle:L("Show Recorder", "显示录制窗口"),action:#selector(show),keyEquivalent:"").target = self
        menu.addItem(.separator())
        if studio.recording {
            menu.addItem(withTitle:studio.timeText,action:nil,keyEquivalent:"").isEnabled = false
        }
        let titles = [studio.recordLabel,studio.phase == .paused ? L("Resume", "继续") : L("Pause", "暂停"),
                      studio.style.visible ? L("Hide Camera", "隐藏摄像头") : L("Show Camera", "显示摄像头"),
                      studio.muted ? L("Unmute Microphone", "取消麦克风静音") : L("Mute Microphone", "麦克风静音"),
                      studio.prompt.visible ? L("Hide Teleprompter", "隐藏提词器") : L("Show Teleprompter", "显示提词器"),
                      studio.prompt.playing ? L("Pause Script", "暂停提词") : L("Play Script", "开始提词"),
                      L("Retake last \(studio.retakeSeconds) seconds", "重录最近 \(studio.retakeSeconds) 秒")]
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
            let item = menu.addItem(withTitle:L("Retake…", "重录…"),action:nil,keyEquivalent:"")
            item.submenu = sub
            for (index,seconds) in [5,10,15].enumerated() {
                let choice = sub.addItem(withTitle:L("Last \(seconds) seconds", "最近 \(seconds) 秒"),action:#selector(control(_:)),keyEquivalent:"")
                choice.tag = 8+index; choice.target = self
            }
            if studio.canUndoRetake {
                let undo = menu.addItem(withTitle:L("Undo Retake", "撤销重录"),action:#selector(control(_:)),keyEquivalent:"")
                undo.tag = 7; undo.target = self
            }
        }
        if studio.recording || studio.canChange {
            let cameras = NSMenu()
            cameras.autoenablesItems = false
            let scenes = menu.addItem(withTitle:L("Camera scenes","摄像头场景"),action:nil,keyEquivalent:"")
            scenes.submenu = cameras
            scenes.isEnabled = studio.wantsCamera && !studio.prompt.editing
            for (index,scene) in CameraScene.allCases.enumerated() {
                let option = cameras.addItem(withTitle:scene.title + "     " + studio.keys.label(7+index),
                                             action:#selector(control(_:)),keyEquivalent:"")
                option.target = self
                option.isEnabled = !studio.recording || studio.cameraReady || scene == .screenOnly
                option.tag = 11+index
                option.state = studio.bubble.scene == scene ? .on : .off
            }
            let normal = cameras.addItem(withTitle:L("Exit scene","退出场景"),action:#selector(leaveScene),keyEquivalent:"")
            normal.target = self
            normal.isEnabled = studio.bubble.scene != nil
            if studio.prompt.hasPages && studio.prompt.visible {
                let pages = NSMenu()
                pages.autoenablesItems = false
                let item = menu.addItem(withTitle:L("Script pages","分页提词"),action:nil,keyEquivalent:"")
                item.submenu = pages
                item.isEnabled = !studio.prompt.editing
                if studio.followSlides {
                    pages.addItem(withTitle:studio.follow.message,action:nil,keyEquivalent:"").isEnabled = false
                    if studio.follow.status == .blocked || studio.follow.status == .needsPermission {
                        pages.addItem(withTitle:L("Automation settings…","自动化权限设置…"),action:#selector(automation),keyEquivalent:"").target = self
                    }
                    pages.addItem(.separator())
                }
                for (index,name) in [L("Previous","上一页"),L("Next","下一页"),L("Jump to Demo","跳至 Demo 台词")].enumerated() {
                    let jump = pages.addItem(withTitle:name + "     " + studio.keys.label(11+index),action:#selector(control(_:)),keyEquivalent:"")
                    jump.target = self
                    jump.tag = 15+index
                    if index == 0 { jump.isEnabled = studio.prompt.currentPageIndex > 0 }
                    if index == 1 { jump.isEnabled = studio.prompt.currentPageIndex+1 < studio.prompt.script.pages.count }
                    if index == 2 { jump.isEnabled = studio.prompt.script.pages.contains(where:{ $0.isDemo }) }
                }
                pages.addItem(.separator())
                for (index,page) in studio.prompt.script.pages.enumerated() {
                    let name = page.isDemo ? "Demo" : page.slideNumber.map { L("Slide \($0)","第 \($0) 页") } ?? L("Opening","开场")
                    let option = pages.addItem(withTitle:name,action:#selector(selectPage(_:)),keyEquivalent:"")
                    option.tag = index
                    option.target = self
                    option.state = studio.prompt.currentPageIndex == index ? .on : .off
                }
            }
        }
        let toggle = menu.addItem(withTitle:L("Floating Controls", "悬浮控制栏"),action:#selector(toggleHUD),keyEquivalent:"")
        toggle.target = self
        toggle.state = studio.showHUD ? .on : .off
        menu.addLanguageMenu()
        menu.addItem(.separator())
        menu.addItem(withTitle:L("Quit Bubble Recorder", "退出 Bubble Recorder"),action:#selector(quit),keyEquivalent:"").target = self
    }
}
