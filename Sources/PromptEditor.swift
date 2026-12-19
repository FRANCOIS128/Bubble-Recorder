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
    @State private var text: String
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
        _text = State(initialValue:prompt.script.text)
        _voiceMode = State(initialValue:prompt.voiceMode)
        _wpm = State(initialValue:prompt.wpm)
        _fontSize = State(initialValue:prompt.fontSize)
        _opacity = State(initialValue:prompt.opacity)
        _startWithRecording = State(initialValue:prompt.startWithRecording)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text("Invisible Teleprompter").font(.title3.weight(.semibold))
                    Text("Your script stays out of Bubble Recorder videos.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Paste") {
                    if let contents = NSPasteboard.general.string(forType:.string) {
                        text = contents; error = nil
                    } else { error = "Copy some text first." }
                }
                Button { load() } label: { Label("Import…",systemImage:"doc.badge.plus") }
            }
            VStack(spacing:0) {
                ZStack(alignment:.topLeading) {
                    TextEditor(text:$text).font(.system(size:15)).lineSpacing(4)
                        .scrollContentBackground(.hidden).padding(9)
                    if text.isEmpty {
                        Text("Paste your English script here, or import TXT, Markdown or PDF.")
                            .font(.system(size:14)).foregroundStyle(.tertiary).padding(14).allowsHitTesting(false)
                    }
                }
                HStack {
                    Text("\(count) words  ·  " + durationText(Int(ceil(Double(count)*60/wpm))))
                        .monospacedDigit()
                    Spacer()
                    Text("In memory until you quit").foregroundStyle(.secondary)
                }.foregroundStyle(.secondary).font(.caption).padding(.horizontal,13).padding(.bottom,9)
            }.frame(height:175).background(.background,in:RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).stroke(.primary.opacity(0.10)))
                .onChange(of:text,initial:true) { _,value in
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
                    Slider(value:$wpm,in:45...300,step:5)
                    Text("\(Int(wpm)) wpm").frame(width:74,alignment:.trailing).monospacedDigit()
                }.frame(minHeight:32)
            }
            HStack {
                Text("Text size").frame(width:113,alignment:.leading)
                Slider(value:$fontSize,in:16...60,step:1)
                Text("\(Int(fontSize)) pt").frame(width:74,alignment:.trailing).monospacedDigit()
            }
            HStack {
                Text("Opacity").frame(width:113,alignment:.leading)
                Slider(value:$opacity,in:0.1...1,step:0.01)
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
            if let warning = error ?? (voiceMode ? prompt.notice : nil) {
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
                    Button("Hide") { prompt.hide(); prompt.editing = false }
                }
                Spacer()
                Button("Cancel") { prompt.editing = false }.keyboardShortcut(.cancelAction)
                Button("Show Prompter") { Task { await apply() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.rangeOfCharacter(from:.alphanumerics) == nil)
            }
        }.padding(22).frame(width:552)
            .onChange(of:voiceMode) { _,_ in error = nil }
            .disabled(reading || authorizing)
            .overlay { if reading || authorizing { ProgressView().padding(14).background(.regularMaterial,in:RoundedRectangle(cornerRadius:12)) } }
            .interactiveDismissDisabled(reading || authorizing)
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
                text = try await Task.detached(priority:.userInitiated) { try ScriptText.load(url) }.value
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
        prompt.load(text)
        guard prompt.loaded else { error = "Enter a script containing words."; return }
        prompt.voiceMode = voiceMode
        prompt.startWithRecording = startWithRecording
        prompt.fontSize = fontSize
        prompt.opacity = opacity
        prompt.wpm = wpm
        prompt.editing = false
        if !prompt.visible { prompt.show() }
        if reset { prompt.panel.resetPosition() }
    }
}
