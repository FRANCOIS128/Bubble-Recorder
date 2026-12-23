import SwiftUI
import AVKit

/// Invoke the app's own controls, without system accessibility access or
/// sending input to another process. Only synthetic movies reach this test.
@MainActor
enum ReviewPanels {
    static func exercise(_ studio: Studio, _ window: NSWindow, _ directory: URL) async throws {
        let saved = LanguageSettings.shared.selection
        defer { LanguageSettings.shared.selection = saved }
        for (language, tag) in [(InterfaceLanguage.english,"en"),(.chinese,"zh-Hans")] {
            LanguageSettings.shared.selection = language
            try await wait()
            let effects = NSWindow(contentViewController:NSHostingController(rootView:EffectsView(studio:studio)
                .background(Color(nsColor:.windowBackgroundColor))))
            effects.isReleasedWhenClosed = false
            effects.contentView?.layoutSubtreeIfNeeded()
            try snapshot(effects,"effects-"+tag,directory)
            try snapshot(window,"review-"+tag,directory)
            try press(window,L("Edit","剪辑"))
            try await wait()
            guard let editor = window.attachedSheet else { throw RecorderError("Missing editor") }
            try await ready(editor)
            try snapshot(editor,"editor-"+tag,directory)
            precondition(studio.postProcessing)
            studio.action(0)
            precondition(studio.phase == .review)
            try press(editor,L("Next frame","下一帧"))
            try await wait()
            try press(editor,L("Set start","设为起点"))
            try await wait()
            try snapshot(editor,"selection-"+tag,directory)
            try press(editor,L("Remove selection","移除选区"))
            try await wait()
            try await ready(editor)
            try snapshot(editor,"cut-"+tag,directory)
            try press(editor,L("Undo","撤销"))
            try await wait()
            let source = studio.file
            try press(editor,L("Next frame","下一帧"))
            try await wait()
            try press(editor,L("Set start","设为起点"))
            try await wait()
            try press(editor,L("Keep selection","仅保留选区"))
            try await wait()
            try press(editor,L("Save a Copy","另存副本"))
            for _ in 0..<16 where studio.postProcessing { try await wait() }
            guard !studio.postProcessing, let result = studio.file, result != source,
                  FileManager.default.fileExists(atPath:result.path) else {
                throw RecorderError("Editor failed to save a copy")
            }
            let original = try await AVURLAsset(url:source!).load(.duration).seconds
            let trimmed = try await AVURLAsset(url:result).load(.duration).seconds
            guard abs(original-trimmed-1/30) < 0.01 else { throw RecorderError("One-frame trim failed") }
            try press(window,L("Captions","英文字幕"))
            try await wait()
            guard let captions = window.attachedSheet else { throw RecorderError("Missing captions") }
            try snapshot(captions,"captions-"+tag,directory)
            try press(captions,"Close captions")
            try await wait()
            guard !studio.postProcessing else { throw RecorderError("Caption sheet failed to close") }
        }
        print("PASS bilingual edit, step, range selection, removal, undo and caption sheets")
    }
    private static func press(_ window:NSWindow, _ title:String) throws {
        let location: CGPoint
        switch title {
        case "Edit","剪辑": location = CGPoint(x:47,y:388)
        case "Captions","英文字幕": location = CGPoint(x:130,y:388)
        case "Next frame","下一帧": location = CGPoint(x:421,y:372)
        case "Set start","设为起点": location = CGPoint(x:47,y:372)
        case "Remove selection","移除选区": location = CGPoint(x:584,y:455)
        case "Undo","撤销": location = CGPoint(x:555,y:29)
        case "Keep selection": location = CGPoint(x:450,y:455)
        case "仅保留选区": location = CGPoint(x:514,y:455)
        case "Save a Copy","另存副本": location = CGPoint(x:606,y:499)
        case "Close captions": location = CGPoint(x:645,y:30)
        default: throw RecorderError("No position for \(title)")
        }
        guard let view = window.contentView else { throw RecorderError("No window") }
        window.makeKeyAndOrderFront(nil)
        let p = view.convert(CGPoint(x:location.x,y:view.isFlipped ? location.y : view.bounds.height-location.y),to:nil)
        func mouse(_ type:NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        }
        NSApp.postEvent(mouse(.leftMouseUp),atStart:true)
        window.sendEvent(mouse(.leftMouseDown))
    }
    // The AVKit video layer is not included by cacheDisplay.
    private static func ready(_ window: NSWindow) async throws {
        func hasFrame(_ view: NSView) -> Bool {
            if let player = view as? AVPlayerView { return player.isReadyForDisplay }
            return view.subviews.contains(where:hasFrame)
        }
        for _ in 0..<30 {
            if let view = window.contentView, hasFrame(view) { return }
            try await Task.sleep(nanoseconds:80_000_000)
        }
        throw RecorderError("No video frame ready in AVKit")
    }
    private static func wait() async throws { try await Task.sleep(nanoseconds:550_000_000) }
    private static func snapshot(_ window:NSWindow, _ name:String, _ directory:URL) throws {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else {
            throw RecorderError("Missing view")
        }
        view.cacheDisplay(in:view.bounds,to:rep)
        try rep.representation(using:.png,properties:[:])?.write(to:directory.appendingPathComponent(name+".png"))
    }
}
