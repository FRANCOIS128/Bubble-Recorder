import SwiftUI
import AppKit

struct LanguagePicker: View {
    @ObservedObject private var language = LanguageSettings.shared

    var body: some View {
        Menu {
            Picker(L("Language", "语言"), selection: $language.selection) {
                ForEach(InterfaceLanguage.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }.pickerStyle(.inline)
        } label: {
            Image(systemName: "globe").font(.system(size: 16, weight: .medium)).frame(width: 18, height: 18)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Language · 简体中文", "语言 · English"))
        .accessibilityLabel(L("Language", "语言"))
        .accessibilityValue(language.selection.title)
    }
}

/// Use the same choices in the app menu and the menu bar extra, including
/// while the main window is hidden for a recording.
private final class LanguageMenu: NSMenu {
    static func make() -> LanguageMenu {
        let menu = LanguageMenu(title: L("Language", "语言"))
        menu.autoenablesItems = false
        for option in InterfaceLanguage.allCases {
            let item = menu.addItem(withTitle: option.title, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.target = menu
            item.representedObject = option.rawValue
            item.state = LanguageSettings.shared.selection == option ? .on : .off
        }
        return menu
    }

    @objc private func selectLanguage(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String,
              let selection = InterfaceLanguage(rawValue: value) else { return }
        LanguageSettings.shared.selection = selection
    }
}

extension NSMenu {
    func addLanguageMenu() {
        let languages = LanguageMenu.make()
        addItem(withTitle: languages.title, action: nil, keyEquivalent: "").submenu = languages
    }
}
