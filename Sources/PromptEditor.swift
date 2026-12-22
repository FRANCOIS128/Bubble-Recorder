import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import Speech

struct PromptButton: View {
    @ObservedObject var studio: Studio
    @ObservedObject var prompt: Teleprompter

    var body: some View {
        Button {
            if studio.canChange {
                prompt.editing = true
            } else { prompt.toggle() }
        } label: {
            Label("Teleprompter",systemImage:"text.alignleft")
                .font(.system(size:12,weight:.medium))
                .padding(.vertical,5).padding(.horizontal,9)
                .background(.primary.opacity(0.065),in:RoundedRectangle(cornerRadius:7))
                .foregroundStyle(prompt.visible ? Color.accentColor : Color.primary)
        }
        .disabled(!studio.canChange && !(studio.recording && prompt.loaded))
        .help(studio.canChange ? "Edit the private script" : "Show or hide teleprompter")
        .sheet(isPresented:$prompt.editing) {
            PromptEditor(studio:studio,prompt:prompt)
        }
    }
}

private struct PromptEditor: View {
    @ObservedObject var studio: Studio
    @ObservedObject var prompt: Teleprompter
    @StateObject private var library: ScriptLibrary
    @State private var historyOpen = false
    @State private var confirmingRemoval = false
    @State private var closingUnsaved = false
    private enum Dismissal { case close, hide, show }
    @State private var dismissal: Dismissal = .close
    @State private var voiceMode: Bool
    @State private var wpm: Double
    @State private var fontSize: Double
    @State private var opacity: Double
    @State private var startWithRecording: Bool
    @State private var error: String?
    @State private var reading = false
    @State private var reset = false
    @State private var count = 0
    @State private var authorizing = false

    init(studio:Studio,prompt:Teleprompter) {
        self.studio = studio
        self.prompt = prompt
        let temporary = studio.uiCheck || CommandLine.arguments.contains("--rehearsal") ||
            CommandLine.arguments.contains("--voice-fixture")
        _library = StateObject(wrappedValue: ScriptLibrary(
            directory: temporary ? nil : ScriptLibrary.defaultDirectory,
            initialText: prompt.script.text))
        _voiceMode = State(initialValue:prompt.voiceMode)
        _wpm = State(initialValue:prompt.wpm)
        _fontSize = State(initialValue:prompt.fontSize)
        _opacity = State(initialValue:prompt.opacity)
        _startWithRecording = State(initialValue:prompt.startWithRecording)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text("Invisible Teleprompter").font(.title3.weight(.semibold))
                    Text("Your script stays out of Bubble Recorder videos.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Paste") {
                    if let contents = NSPasteboard.general.string(forType:.string) {
                        library.replaceText(contents); error = nil
                    } else { error = "Copy some text first." }
                }
                Button { load() } label: { Label("Import…",systemImage:"doc.badge.plus") }
            }
            scriptBar
            VStack(spacing:0) {
                ZStack(alignment:.topLeading) {
                    TextEditor(text:$library.text).id(library.current.id)
                        .font(.system(size:15)).lineSpacing(4)
                        .scrollContentBackground(.hidden).padding(9)
                    if library.text.isEmpty {
                        Text("Paste your English script here, or import TXT, Markdown or PDF.")
                            .font(.system(size:14)).foregroundStyle(.tertiary).padding(14).allowsHitTesting(false)
                    }
                }
                HStack {
                    Text("\(count) words  ·  " + durationText(Int(ceil(Double(count)*60/wpm.rounded()))))
                        .monospacedDigit()
                    Spacer()
                    if library.saveError != nil {
                        Label("Not saved", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if library.temporary {
                        Text("Temporary script")
                    } else {
                        Label(library.saving ? "Saving…" : "Autosaved on this Mac",
                              systemImage: library.saving ? "clock" : "lock")
                            .help("Up to 20 previous versions are kept locally in Application Support.")
                    }
                }.foregroundStyle(.secondary).font(.caption).padding(.horizontal,13).padding(.bottom,9)
            }.frame(height:175).background(.background,in:RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).stroke(.primary.opacity(0.10)))
                .onChange(of:library.text,initial:true) { _,value in
                    count = value.split(whereSeparator: { $0.isWhitespace }).count
                }
            HStack {
                Text("Reading mode").fontWeight(.medium)
                Spacer()
                Picker("Reading mode",selection:$voiceMode) {
                    Text("Auto Scroll").tag(false)
                    Text("Voice Tracking").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width:252)
            }
            if voiceMode {
                HStack {
                    Image(systemName:"waveform")
                    Text("Follows spoken English on this Mac. Uses your selected mic, even when muted in the recording.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                }.frame(minHeight:32)
            } else {
                HStack {
                    Text("Reading speed").frame(width:113,alignment:.leading)
                    Slider(value:$wpm,in:45...300).accessibilityLabel("Reading speed")
                    Text("\(Int(wpm.rounded())) wpm").frame(width:74,alignment:.trailing).monospacedDigit()
                }.frame(minHeight:32)
            }
            HStack {
                Text("Text size").frame(width:113,alignment:.leading)
                Slider(value:$fontSize,in:16...60).accessibilityLabel("Text size")
                Text("\(Int(fontSize.rounded())) pt").frame(width:74,alignment:.trailing).monospacedDigit()
            }
            HStack {
                Text("Opacity").frame(width:113,alignment:.leading)
                Slider(value:$opacity,in:0.1...1).accessibilityLabel("Opacity")
                Text("\(Int((opacity*100).rounded()))%").frame(width:74,alignment:.trailing).monospacedDigit()
            }
            Text("Lower the opacity to see your slides. Option-scroll over the prompter to adjust it live.")
                .font(.caption).foregroundStyle(.secondary).padding(.top,-7)
            HStack {
                Toggle("Start with recording",isOn:$startWithRecording)
                Spacer()
                Button(reset ? "Position reset" : "Reset Position") {
                    reset = true
                }.controlSize(.small).disabled(reset)
            }
            Divider()
            if let saveError = library.saveError {
                HStack {
                    Text(saveError).foregroundStyle(.orange).font(.callout).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    Button("Copy Text") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(library.text, forType: .string)
                    }.controlSize(.small).disabled(library.text.isEmpty)
                    if library.canRetry {
                        Button("Retry") { library.flush() }.controlSize(.small)
                    }
                }
            } else if let warning = error ?? (voiceMode ? prompt.notice : nil) {
                HStack {
                    Text(warning).foregroundStyle(.orange).font(.callout).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    if voiceMode {
                        Button("Privacy Settings") {
                            let key = !Access.microphone.allowed ? "Microphone" : "SpeechRecognition"
                            if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_"+key) {
                                NSWorkspace.shared.open(url)
                            }
                        }.controlSize(.small)
                    }
                }
            }
            HStack {
                if prompt.visible {
                    Button("Hide") { close(.hide) }
                }
                Spacer()
                Button("Close") { close(.close) }.keyboardShortcut(.cancelAction)
                    .help("Keep draft edits without changing the displayed script or reading settings")
                Button("Show Prompter") { Task { await apply() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(library.text.rangeOfCharacter(from:.alphanumerics) == nil)
            }
        }.padding(22).frame(width:552)
            .onChange(of:voiceMode) { _,_ in error = nil }
            .disabled(reading || authorizing)
            .overlay { if reading || authorizing { ProgressView().padding(14).background(.regularMaterial,in:RoundedRectangle(cornerRadius:12)) } }
            .interactiveDismissDisabled(reading || authorizing || library.saveError != nil)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                library.flush()
            }
            .onDisappear { if library.saving { library.flush() } }
            .alert("Close with unsaved edits?", isPresented: $closingUnsaved) {
                Button("Keep Editing", role: .cancel) {}
                Button("Continue Anyway", role: .destructive) { finish(dismissal) }
            } message: {
                Text("Your edits could not be saved. Copy them before closing to avoid losing them.")
            }
    }

    private var scriptBar: some View {
        HStack(spacing: 10) {
            Menu {
                Button("New Script", systemImage: "doc.badge.plus") {
                    library.newScript()
                    error = nil
                }
                Divider()
                ForEach(library.documents) { script in
                    Button {
                        library.select(script.id)
                        error = nil
                    } label: {
                        if script.id == library.current.id {
                            Label(script.name, systemImage: "checkmark")
                        } else { Text(script.name) }
                    }
                }
                Divider()
                Button("Delete This Script…", role: .destructive) { confirmingRemoval = true }
                    .disabled(library.saveError != nil)
            } label: {
                Label("Scripts", systemImage: "books.vertical")
            }.fixedSize()
            .confirmationDialog("Delete “\(library.current.name)” and its history?",
                                isPresented: $confirmingRemoval, titleVisibility: .visible) {
                Button("Delete Script", role: .destructive) {
                    if prompt.script.text == library.text { prompt.load("") }
                    library.removeCurrent()
                    library.flush()
                    error = nil
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The local copy and all its saved versions will be removed from this Mac.")
            }
            TextField("Script name", text: $library.title, prompt: Text(library.current.name))
                .textFieldStyle(.roundedBorder).id(library.current.id)
                .help("Name this script or use its first line")
            Button {
                historyOpen = true
            } label: {
                Label("History", systemImage: "clock.arrow.circlepath")
            }.disabled(library.current.history.isEmpty)
                .popover(isPresented: $historyOpen) { ScriptHistory(library: library) }
        }
    }

    private func close(_ action: Dismissal) {
        if library.flush() { finish(action) }
        else {
            dismissal = action
            closingUnsaved = true
        }
    }

    private func finish(_ action: Dismissal) {
        switch action {
        case .hide: prompt.hide()
        case .close: break
        case .show:
            prompt.load(library.text)
            guard prompt.loaded else { error = "Enter a script containing words."; return }
            prompt.voiceMode = voiceMode
            prompt.startWithRecording = startWithRecording
            prompt.fontSize = fontSize.rounded()
            prompt.opacity = (opacity * 100).rounded() / 100
            prompt.wpm = wpm.rounded()
        }
        prompt.editing = false
        if action == .show {
            if !prompt.visible { prompt.show() }
            if reset { prompt.panel.resetPosition() }
        }
    }

    private func load() {
        let dialog = NSOpenPanel()
        dialog.allowsMultipleSelection = false
        dialog.allowedContentTypes = [.plainText,.pdf] + ["md","markdown"].compactMap { UTType(filenameExtension:$0) }
        dialog.prompt = "Import"
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        reading = true
        Task {
            defer { reading = false }
            do {
                let imported = try await Task.detached(priority:.userInitiated) { try ScriptText.load(url) }.value
                library.newScript(title: url.deletingPathExtension().lastPathComponent, text: imported)
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private func apply() async {
        authorizing = true
        defer { authorizing = false }
        if voiceMode {
            guard studio.wantsMic else { error = "Select a microphone in the recorder first."; return }
            if AVCaptureDevice.authorizationStatus(for:.audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for:.audio)
            }
            studio.refresh()
            guard Access.microphone.allowed, !studio.mic.isEmpty else {
                error = "Allow microphone access and select an input first."; return
            }
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                await withCheckedContinuation { (reply:CheckedContinuation<Void,Never>) in
                    SFSpeechRecognizer.requestAuthorization { _ in reply.resume() }
                }
            }
            guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
                error = "Allow Speech Recognition or select Auto Scroll."; return
            }
            guard SFSpeechRecognizer(locale:Locale(identifier:"en-US"))?.supportsOnDeviceRecognition == true else {
                error = "On-device English (US) speech recognition is unavailable. Select Auto Scroll."; return
            }
        }
        close(.show)
    }
}

private struct ScriptHistory: View {
    @ObservedObject var library: ScriptLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?

    var body: some View {
        let history = library.current.history
        VStack(alignment: .leading, spacing: 12) {
            Text("Version History").font(.headline)
            if let revision = history.first(where: { $0.id == selected }) ?? history.first {
                Picker("Version", selection: Binding(
                    get: { revision.id }, set: { selected = $0 }
                )) {
                    ForEach(Array(history.enumerated()), id: \.element.id) { number, saved in
                        Text("\(number + 1)  ·  \(saved.date.formatted(date: .abbreviated, time: .standard))")
                            .tag(saved.id)
                    }
                }.labelsHidden()
                if !revision.title.isEmpty { Text(revision.title).font(.callout.bold()).lineLimit(1) }
                ScrollView {
                    Text(revision.text).frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled).padding(10)
                }.id(revision.id).frame(height: 150).background(.background, in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Button("Cancel") { dismiss() }
                    Spacer()
                    Button("Restore This Version") {
                        library.restore(revision)
                        library.flush()
                        dismiss()
                    }.buttonStyle(.borderedProminent)
                }
            }
        }.padding(16).frame(width: 375)
    }
}
