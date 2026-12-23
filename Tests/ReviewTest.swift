import AppKit
import SwiftUI
import AVFoundation

@main @MainActor
final class ReviewTest: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = ReviewTest()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                let studio = Studio()
                let content = NSHostingController(rootView:MainView(studio:studio,keys:studio.keys))
                content.sizingOptions = []
                let window = NSWindow(contentViewController:content)
                window.isReleasedWhenClosed = false
                window.styleMask = [.titled,.closable,.miniaturizable]
                studio.present = {
                    window.setContentSize(MainView.windowSize)
                    window.orderFrontRegardless()
                    window.displayIfNeeded()
                }
                studio.dismiss = { window.orderOut(nil) }
                studio.setup()
                studio.present?()
                try await Task.sleep(nanoseconds:200_000_000)
                let directory = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
                try await studio.exerciseChecks()
                try studio.exercisePresentation()
                for i in 1...6 {
                    try await studio.exerciseStop(in:directory,cycle:i)
                    precondition(window.isVisible && window.contentView!.bounds.height > 300)
                    if i == 1 { try await ReviewPanels.exercise(studio,window,directory) }
                    studio.setup()
                    try await Task.sleep(nanoseconds:150_000_000)
                    precondition(studio.phase == .setup && studio.video == nil && studio.file == nil)
                }
                print("PASS six stop > preview > playback > setup cycles including retake, undo, resume and paused stop")
                fflush(stdout)
                NSApp.terminate(nil)
            } catch { print("FAIL",error); exit(1) }
        }
    }
}
