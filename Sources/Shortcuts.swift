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
    fileprivate static let titles = ["Start / Stop", "Pause / Resume", "Show / Hide Camera", "Mute / Unmute Mic",
                                     "Show / Hide Script", "Play / Pause Script", "Retake"]
    private static let defaults = [KeyCombo(kVK_ANSI_R, "R"), KeyCombo(kVK_ANSI_P, "P"),
                                   KeyCombo(kVK_ANSI_B, "B"), KeyCombo(kVK_ANSI_M, "M"),
                                   KeyCombo(kVK_ANSI_T, "T"), KeyCombo(kVK_ANSI_L, "L"),
                                   KeyCombo(kVK_ANSI_R, "R", modifiers: controlKey | optionKey)]
    private static let storage = "recording.shortcuts.v1"
    @Published private(set) var problem: String?
    @Published fileprivate private(set) var editing: Int?
    @Published private var bindings: [KeyCombo]
    private var registrations = [Int: EventHotKeyRef]()
    private var held = Set<Int>()
    private var handler: EventHandlerRef?
    private var monitor: Any?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storage),
           let saved = try? JSONDecoder().decode([KeyCombo].self, from: data),
           (saved.count == 4 || saved.count == 6 || saved.count == Self.defaults.count), saved.allSatisfy({ $0.modifiers.nonzeroBitCount >= 2 }) {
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
        else { problem = "Global shortcuts are unavailable (\(status))." }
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
        problem = unavailable
    }

    private var unavailable: String? {
        let failed = bindings.indices.filter { registrations[$0] == nil }.map { label($0) }
        guard !failed.isEmpty else { return nil }
        return "Unavailable shortcuts: " + failed.joined(separator: ", ") + ". Choose another combination."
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
                self.problem = "Use two or more modifiers and a letter or number."
            }
            return nil
        }
    }

    fileprivate func cancel() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        editing = nil
        problem = unavailable
    }

    private func accept(_ combo: KeyCombo) {
        guard let index = editing else { return }
        if let duplicate = bindings.firstIndex(where: { $0.matches(combo) }) {
            if duplicate != index {
                problem = "\(combo.label) is assigned to \(Self.titles[duplicate])."
                return
            }
            if registrations[index] != nil {
                cancel()
                return
            }
        }
        // Register first, so a collision never loses the previous shortcut.
        guard let newRef = register(combo, index: index) else {
            problem = "\(combo.label) is unavailable. Try a different combination."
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

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Global Shortcuts").font(.headline)
                Spacer()
                Button("Reset") { keys.reset() }.controlSize(.small)
            }
            ForEach(Shortcuts.titles.indices, id: \.self) { index in
                HStack {
                    Text(Shortcuts.titles[index])
                    Spacer()
                    let selected = keys.editing == index
                    Button {
                        keys.edit(index)
                    } label: {
                        Text(selected ? "Press keys…" : keys.label(index))
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 86)
                    }
                    .buttonStyle(.bordered)
                    .tint(selected ? Color.accentColor : nil)
                    .accessibilityLabel(Shortcuts.titles[index] + ", " + keys.label(index))
                }
            }
            if let problem = keys.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(keys.editing == nil ? "Click a shortcut to change it." :
                    "Hold at least two of ⌃ ⌥ ⇧ ⌘ and press a letter or digit. Esc cancels.")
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
