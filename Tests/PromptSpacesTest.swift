import AppKit

/// Build this file with Sources/PromptPanel.swift. The parent hosts only a
/// nonactivating prompt. The child transitions only its own titled window.
/// A one-way pipe carries stage markers, never input events or screen pixels.
@main
@MainActor
final class PromptSpacesTest: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let isStage = CommandLine.arguments.contains("--stage")
    private var stage: NSWindow?
    private var process: Process?
    private var prompt: PromptPanel?
    private var panelID: CGWindowID = 0
    private var spaceCount = 0
    private var stages = ""
    private var problems = [String]()

    static func main() {
        let app = NSApplication.shared
        let delegate = PromptSpacesTest()
        app.delegate = delegate
        app.setActivationPolicy(delegate.isStage ? .regular : .accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let display = NSScreen.screens.first else { abortTest("No display available") }
        DispatchQueue.main.asyncAfter(deadline: .now() + (isStage ? 16 : 24)) { [weak self] in
            self?.abortTest("Timed out waiting for a fullscreen transition")
        }
        if isStage {
            startStage(on: display)
        } else {
            startObserver(on: display)
        }
    }

    private func abortTest(_ reason: String) -> Never {
        FileHandle.standardError.write(Data("FAIL: \(reason)\n".utf8))
        prompt?.hide()
        stage?.orderOut(nil)
        exit(1)
    }

    // MARK: The separate foreground process

    private func startStage(on display: NSScreen) {
        let box = NSRect(x: display.frame.midX-330, y: display.frame.midY-180, width: 660, height: 360)
        let window = NSWindow(contentRect: box, styleMask: [.titled,.closable,.resizable],
                              backing: .buffered, defer: false)
        stage = window
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = "Bubble Recorder • Local fullscreen test"
        window.collectionBehavior = [.fullScreenPrimary]
        window.backgroundColor = NSColor(srgbRed: 0.12, green: 0.15, blue: 0.20, alpha: 1)
        let label = NSTextField(labelWithString: "Fullscreen test  ·  No recording")
        label.font = .systemFont(ofSize: 25, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 158, width: 660, height: 44)
        label.autoresizingMask = [.width,.minYMargin,.maxYMargin]
        window.contentView?.addSubview(label)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        checkpoint("R")
    }

    // Wait for activation and WindowServer animation to settle before notifying
    // the observer. Keep the stage still while the observer samples the panel.
    private func checkpoint(_ marker: String) {
        DispatchQueue.main.asyncAfter(deadline: .now()+0.7) { [self] in
            guard let stage, stage.isKeyWindow, stage.isOnActiveSpace, NSApp.isActive,
                  stage.styleMask.contains(.fullScreen) == (marker == "F") else {
                abortTest("Stage lost focus or did not reach state \(marker)")
            }
            FileHandle.standardOutput.write(Data(marker.utf8))
            DispatchQueue.main.asyncAfter(deadline: .now()+0.9) { [self] in
                guard NSApp.isActive, stage.isKeyWindow else { abortTest("Stage lost key focus") }
                if marker == "N" {
                    stage.delegate = nil
                    stage.close()
                    exit(0)
                }
                stage.toggleFullScreen(nil)
            }
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) { checkpoint("F") }
    func windowDidExitFullScreen(_ notification: Notification) { checkpoint("N") }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { abortTest("Could not enter fullscreen") }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { abortTest("Could not exit fullscreen") }
    func windowWillClose(_ notification: Notification) { abortTest("Test closed early") }

    // MARK: The independent teleprompter process

    private func startObserver(on display: NSScreen) {
        let panel = PromptPanel()
        prompt = panel
        let text = "The script stays visible while the presentation changes Spaces."
        panel.configure(text: text, fontSize: 26, opacity: 0.55)
        panel.display(sentence: NSRange(location: 0, length: text.utf16.count),
                      word: (text as NSString).range(of: "visible"), playing: false, status: "Local test")
        panel.show(on: display)
        panelID = panel.windowID

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(changedSpace),
                           name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(changedApp),
                           name: NSWorkspace.didActivateApplicationNotification, object: nil)
        let child = Process()
        process = child
        let pipe = Pipe()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--stage"]
        child.standardOutput = pipe
        do { try child.run() }
        catch { abortTest("Cannot start separate test window: \(error)") }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let read = pipe.fileHandleForReading
            while let data = try? read.read(upToCount: 1), let byte = data.first {
                DispatchQueue.main.async { [weak self] in self?.observe(String(UnicodeScalar(byte))) }
            }
            child.waitUntilExit()
            DispatchQueue.main.async { [weak self] in self?.finish(child.terminationStatus) }
        }
    }

    @objc private func changedSpace(_ note: Notification) {
        guard stages == "R" || stages == "RF" else { return }
        spaceCount += 1
        print("Space change \(spaceCount)")
    }

    @objc private func changedApp(_ note: Notification) {
        guard stages == "R" || stages == "RF",
              let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if app.processIdentifier != process?.processIdentifier { problems.append("Foreground changed during test") }
    }

    private func observe(_ marker: String) {
        stages += marker
        guard let prompt, let process, let window = NSApp.windows.first(where: { $0.windowNumber == Int(panelID) }) else {
            problems.append("Lost the original prompt window")
            return
        }
        let activeSpace = window.isOnActiveSpace
        let visible = prompt.isVisible && window.occlusionState.contains(.visible)
        let nonactivating = !window.canBecomeKey && !window.isKeyWindow && !window.isMainWindow && !NSApp.isActive
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier == process.processIdentifier
        print("Stage \(marker) panel=\(panelID) onActiveSpace=\(activeSpace) visible=\(visible) nonactivating=\(nonactivating) childFocused=\(foreground)")
        fflush(stdout)
        if panelID == 0 || panelID != prompt.windowID || !activeSpace || !visible || !nonactivating || !foreground {
            problems.append("Panel or focus check failed at \(marker)")
        }
        if marker == "F" && spaceCount < 1 { problems.append("No Space change on entering fullscreen") }
        if marker == "N" && spaceCount < 2 { problems.append("No Space change on leaving fullscreen") }
    }

    private func finish(_ code: Int32) {
        if code != 0 || stages != "RFN" { problems.append("Child status \(code), markers \(stages)") }
        guard problems.isEmpty else { abortTest(problems.joined(separator: ". ")) }
        prompt?.hide()
        print("PASS: separate frontmost app, normal → fullscreen → normal, \(spaceCount) Space transitions")
        exit(0)
    }
}
