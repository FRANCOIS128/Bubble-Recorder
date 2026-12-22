import Foundation
import Combine

enum InterfaceLanguage: String, CaseIterable {
    case system
    case chinese = "zh-Hans"
    case english = "en"

    var title: String {
        switch self {
        case .system: return L("Follow System", "跟随系统")
        case .chinese: return "简体中文"
        case .english: return "English"
        }
    }

    func usesChinese(preferred: [String]) -> Bool {
        switch self {
        case .english: return false
        case .chinese: return true
        case .system:
            for identifier in preferred {
                switch Locale(identifier: identifier).language.languageCode?.identifier {
                case "zh": return true
                case "en": return false
                default: continue
                }
            }
            return false
        }
    }
}

/// Only app-owned labels use this setting. Do not change AppleLanguages, speech
/// recognition, filenames, script text or the identity of a live SwiftUI view.
final class LanguageSettings: ObservableObject {
    static let shared = LanguageSettings()
    static let changed = Notification.Name("BubbleRecorder.InterfaceLanguageChanged")
    private static let key = "interfaceLanguage"
    private let defaults: UserDefaults
    private let preferred: () -> [String]
    private let lock = NSLock()
    private var chinese: Bool

    // Recorder errors can originate on background queues.
    var usesChinese: Bool { lock.withLock { chinese } }

    @Published var selection: InterfaceLanguage {
        didSet {
            guard selection != oldValue else { return }
            let value = selection.usesChinese(preferred: preferred())
            lock.withLock { chinese = value }
            defaults.set(selection.rawValue, forKey: Self.key)
            NotificationCenter.default.post(name: Self.changed, object: self)
        }
    }

    init(defaults: UserDefaults = .standard, preferred: @escaping () -> [String] = { Locale.preferredLanguages }) {
        let stored = defaults.string(forKey: Self.key).flatMap(InterfaceLanguage.init(rawValue:)) ?? .system
        self.defaults = defaults
        self.preferred = preferred
        self.chinese = stored.usesChinese(preferred: preferred())
        self.selection = stored
    }
}

func L(_ english: String, _ chinese: String) -> String {
    LanguageSettings.shared.usesChinese ? chinese : english
}
