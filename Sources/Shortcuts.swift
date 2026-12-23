import Carbon
import SwiftUI

private let hotKeySignature: OSType = 0x42554252 // BUBR

private struct KeyCombo: Codable, Equatable {
    let code: UInt32
    let modifiers: UInt32
    let name: String

    init(_ code: Int, _ name: String, modifiers: Int = cmdKey | shiftKey) {
        self.code = UInt32(code)
        self.modifiers = UInt32(modifiers)
        self.name = name
    }

    var label: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .filter { modifiers & UInt32($0.0) != 0 }
            .map { $0.1 }.joined() + name
    }

    func matches(_ other: Self) -> Bool {
        code == other.code && modifiers == other.modifiers
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var bits = 0
        if flags.contains(.command) { bits |= cmdKey }
        if flags.contains(.control) { bits |= controlKey }
        if flags.contains(.option) { bits |= optionKey }
        if flags.contains(.shift) { bits |= shiftKey }
        // Do not intercept ordinary typing, single-modifier editing shortcuts or
        // the Control-arrow gestures presenters use to switch Spaces.
        guard bits.nonzeroBitCount >= 2, let chars = event.characters(byApplyingModifiers: []),
              chars.count == 1, let char = chars.first, char.isLetter || char.isNumber else { return nil }
        self.init(Int(event.keyCode), chars.uppercased(), modifiers: bits)
    }
}

@MainActor
final class Shortcuts: ObservableObject {
    var onAction: ((Int) -> Void)?
    fileprivate static var titles: [String] {
        [L("Start / Stop", "开始 / 停止录制"), L("Pause / Resume", "暂停 / 继续录制"),
         L("Show / Hide Camera", "显示 / 隐藏摄像头"), L("Mute / Unmute Mic", "麦克风静音 / 取消静音"),
         L("Show / Hide Script", "显示 / 隐藏提词器"), L("Play / Pause Script", "播放 / 暂停提词"), L("Retake", "重录"),
         L("PPT scene","PPT 场景"), L("Demo scene","演示场景"), L("Introduction","开场介绍"),
         L("Screen only","仅屏幕"), L("Previous script page","上一页提词"),
         L("Next script page","下一页提词"), L("Jump to Demo","跳至 Demo 台词")]
    }
    private static let defaults = [KeyCombo(kVK_ANSI_R, "R"), KeyCombo(kVK_ANSI_P, "P"),
                                   KeyCombo(kVK_ANSI_B, "B"), KeyCombo(kVK_ANSI_M, "M"),
                                   KeyCombo(kVK_ANSI_T, "T"), KeyCombo(kVK_ANSI_L, "L"),
                                   KeyCombo(kVK_ANSI_R, "R", modifiers: controlKey | optionKey),
                                   KeyCombo(kVK_ANSI_1, "1", modifiers: controlKey | optionKey),
                                   KeyCombo(kVK_ANSI_2, "2", modifiers: controlKey | optionKey),
                                   KeyCombo(kVK_ANSI_3, "3", modifiers: controlKey | optionKey),
                                   KeyCombo(kVK_ANSI_4, "4", modifiers: controlKey | optionKey),
                                   KeyCombo(kVK_ANSI_J, "J", modifiers: controlKey | optionKey),
                                   KeyCombo(kVK_ANSI_K, "K", modifiers: controlKey | optionKey),
                                   KeyCombo(kVK_ANSI_D, "D", modifiers: controlKey | optionKey)]
    private static let storage = "recording.shortcuts.v1"
    // Keep the reason so an existing warning switches language without
    // unregistering hotkeys or interrupting a shortcut edit.
    private enum Problem {
        case global(OSStatus), unavailable([String]), invalid, duplicate(String, Int), conflict(String)
    }
    @Published private var problemReason: Problem?
    var problem: String? {
        switch problemReason {
        case .global(let status):
            return L("Global shortcuts are unavailable (\(status)).", "全局快捷键不可用（\(status)）。")
        case .unavailable(let labels):
            return L("Unavailable shortcuts: \(labels.joined(separator: ", ")). Choose another combination.",
                     "快捷键 \(labels.joined(separator: "、")) 不可用。请更换组合键。")
        case .invalid:
            return L("Use two or more modifiers and a letter or number.", "请同时按下至少两个修饰键和一个字母或数字键。")
        case .duplicate(let label, let index):
            return L("\(label) is assigned to \(Self.titles[index]).", "\(label) 已用于“\(Self.titles[index])”。")
        case .conflict(let label):
            return L("\(label) is unavailable. Try a different combination.", "\(label) 不可用。请更换组合键。")
        case nil:
            return nil
        }
    }
    @Published fileprivate private(set) var editing: Int?
    @Published private var bindings: [KeyCombo]
    private var registrations = [Int: EventHotKeyRef]()
    private var held = Set<Int>()
    private var handler: EventHandlerRef?
    private var monitor: Any?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storage),
           let saved = try? JSONDecoder().decode([KeyCombo].self, from: data),
           (saved.count == 4 || saved.count == 6 || saved.count == 7 || saved.count == Self.defaults.count), saved.allSatisfy({ $0.modifiers.nonzeroBitCount >= 2 }) {
            bindings = saved + Self.defaults.dropFirst(saved.count)
        } else {
            bindings = Self.defaults
        }

        var events = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID(signature: 0, id: 0)
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                  key.signature == hotKeySignature else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            MainActor.assumeIsolated {
                owner.receive(Int(key.id), pressed: pressed)
            }
            return noErr
        }, 2, &events, context, &handler)
        if status == noErr { registerAll() }
        else { problemReason = .global(status) }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let handler { RemoveEventHandler(handler) }
        for ref in registrations.values { UnregisterEventHotKey(ref) }
    }

    func label(_ action: Int) -> String {
        guard bindings.indices.contains(action) else { return "" }
        return bindings[action].label
    }

    private func receive(_ index: Int, pressed: Bool) {
        guard registrations[index] != nil else { return }
        if !pressed {
            held.remove(index)
            return
        }
        guard held.insert(index).inserted else { return }
        if editing != nil {
            // Carbon consumes registered chords before local keyDown monitors.
            accept(bindings[index])
        } else {
            onAction?(index)
        }
    }

    private func register(_ binding: KeyCombo, index: Int) -> EventHotKeyRef? {
        guard handler != nil else { return nil }
        var ref: EventHotKeyRef?
        let key = EventHotKeyID(signature: hotKeySignature, id: UInt32(index))
        guard RegisterEventHotKey(binding.code, binding.modifiers, key, GetApplicationEventTarget(),
                                  OptionBits(kEventHotKeyExclusive), &ref) == noErr else { return nil }
        return ref
    }

    private func registerAll() {
        for (index, combo) in bindings.enumerated() {
            registrations[index] = register(combo, index: index)
        }
        problemReason = unavailable
    }

    private var unavailable: Problem? {
        let failed = bindings.indices.filter { registrations[$0] == nil }.map { label($0) }
        guard !failed.isEmpty else { return nil }
        return .unavailable(failed)
    }

    fileprivate func edit(_ index: Int) {
        let previous = editing
        cancel()
        guard previous != index else { return }
        editing = index
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.editing != nil else { return event }
            guard !event.isARepeat else { return nil }
            if event.keyCode == UInt16(kVK_Escape) {
                self.cancel()
            } else if let combo = KeyCombo(event: event) {
                self.accept(combo)
            } else {
                self.problemReason = .invalid
            }
            return nil
        }
    }

    fileprivate func cancel() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        editing = nil
        problemReason = unavailable
    }

    private func accept(_ combo: KeyCombo) {
        guard let index = editing else { return }
        if let duplicate = bindings.firstIndex(where: { $0.matches(combo) }) {
            if duplicate != index {
                problemReason = .duplicate(combo.label, duplicate)
                return
            }
            if registrations[index] != nil {
                cancel()
                return
            }
        }
        // Register first, so a collision never loses the previous shortcut.
        guard let newRef = register(combo, index: index) else {
            problemReason = .conflict(combo.label)
            return
        }
        if let old = registrations[index] { UnregisterEventHotKey(old) }
        held.remove(index)
        registrations[index] = newRef
        bindings[index] = combo
        UserDefaults.standard.set(try? JSONEncoder().encode(bindings), forKey: Self.storage)
        cancel()
    }

    fileprivate func reset() {
        cancel()
        for ref in registrations.values { UnregisterEventHotKey(ref) }
        registrations.removeAll()
        held.removeAll()
        bindings = Self.defaults
        UserDefaults.standard.removeObject(forKey: Self.storage)
        registerAll()
    }
}

struct ShortcutSettings: View {
    @ObservedObject var keys: Shortcuts
    @ObservedObject private var language = LanguageSettings.shared

    var body: some View {
        let titles = Shortcuts.titles
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(L("Global Shortcuts", "全局快捷键")).font(.headline)
                Spacer()
                Button(L("Reset", "恢复默认")) { keys.reset() }.controlSize(.small)
            }
            Group {
            ForEach(titles.indices, id: \.self) { index in
                HStack {
                    Text(titles[index])
                    Spacer()
                    let selected = keys.editing == index
                    Button {
                        keys.edit(index)
                    } label: {
                        Text(selected ? L("Press keys…", "请按组合键…") : keys.label(index))
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 86)
                    }
                    .buttonStyle(.bordered)
                    .tint(selected ? Color.accentColor : nil)
                    .accessibilityLabel(titles[index] + L(", ", "，") + keys.label(index))
                }
            }
            }.controlSize(.small)
            if let problem = keys.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(keys.editing == nil ? L("Click a shortcut to change it.", "点按快捷键即可更改。") :
                    L("Hold at least two of ⌃ ⌥ ⇧ ⌘ and press a letter or digit. Esc cancels.",
                      "按住 ⌃ ⌥ ⇧ ⌘ 中至少两个键，再按一个字母或数字键。按 Esc 取消。"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 284)
        .padding(18)
        .onDisappear { keys.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            keys.cancel()
        }
    }
}
