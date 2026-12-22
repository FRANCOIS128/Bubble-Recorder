import AppKit
import Combine

@main
struct LanguageTest {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let settings = LanguageSettings.shared
        settings.selection = .chinese
        let failure = RecordingPrivacy.Failure.unverified.localizedDescription
        guard failure.contains("提词器") && failure.contains("录制") else {
            print("FAIL: expected the recording privacy warning in Chinese, got", failure)
            exit(1)
        }
        var updates = 0
        let observation = settings.objectWillChange.sink { updates += 1 }
        func menu() -> NSMenu {
            let parent = NSMenu()
            parent.addLanguageMenu()
            return parent.items[0].submenu!
        }
        func choose(_ title: String, _ expected: InterfaceLanguage) {
            let options = menu()
            let index = options.indexOfItem(withTitle:title)
            precondition(index >= 0)
            options.performActionForItem(at:index)
            precondition(settings.selection == expected, "Selection did not apply: \(title)")
            let marked = menu().items.filter { $0.state == .on }
            precondition(marked.count == 1 && marked.first?.title == expected.title)
        }
        precondition(menu().items.first?.title == "跟随系统")
        choose("English", .english)
        precondition(menu().items.first?.title == "Follow System")
        precondition(RecordingPrivacy.Failure.unverified.localizedDescription.contains("teleprompter"))
        precondition(CaptureCheck().audioWarning(at:0, enabled:true, muted:true)?.contains("muted") == true)
        choose("简体中文", .chinese)
        precondition(CaptureCheck().audioWarning(at:0, enabled:true, muted:true)?.contains("静音") == true)
        choose("跟随系统", .system)
        precondition(settings.selection == .system && updates == 3)
        observation.cancel()
        print("PASS native language actions, selection marks, UI updates and privacy warnings")

        // The test executable has its own preferences domain. A fresh reader
        // must honor an explicit choice even if the preferred language changed.
        let defaults = UserDefaults(suiteName:"BubbleRecorderLanguageTest")!
        defaults.set("unknown", forKey:"interfaceLanguage")
        let system = LanguageSettings(defaults:defaults, preferred:{ ["fr-FR", "zh-Hans-CN", "en"] })
        precondition(system.selection == .system && system.usesChinese)
        system.selection = .english
        let english = LanguageSettings(defaults:defaults, preferred:{ ["zh-CN"] })
        precondition(!english.usesChinese && english.selection == .english)
        english.selection = .chinese
        let chinese = LanguageSettings(defaults:defaults, preferred:{ ["en-AU"] })
        precondition(chinese.usesChinese && chinese.selection == .chinese)
        chinese.selection = .system
        precondition(!chinese.usesChinese)
        precondition(!InterfaceLanguage.system.usesChinese(preferred:["en-GB", "zh-Hans"]))
        precondition(!InterfaceLanguage.system.usesChinese(preferred:[]))
        precondition(InterfaceLanguage.system.usesChinese(preferred:["zh_TW"]))
        print("PASS saved choices, language priority, fallback and return to system")
    }
}
