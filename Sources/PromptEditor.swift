import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import Speech

struct PromptButton: View {
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var studio: Studio
    @ObservedObject var prompt: Teleprompter

    var body: some View {
        Button {
            if studio.canChange {
                prompt.editing = true
            } else { prompt.toggle() }
        } label: {
            Label(L("Teleprompter", "提词器"),systemImage:"text.alignleft")
                .font(.system(size:12,weight:.medium))
                .padding(.vertical,5).padding(.horizontal,9)
                .background(.primary.opacity(0.065),in:RoundedRectangle(cornerRadius:7))
                .foregroundStyle(prompt.visible ? Color.accentColor : Color.primary)
        }
        .disabled(!studio.canChange && !(studio.recording && prompt.loaded))
        .help(studio.canChange ? L("Edit the private script", "编辑本地讲稿") : L("Show or hide teleprompter", "显示或隐藏提词器"))
        .sheet(isPresented:$prompt.editing) {
            PromptEditor(studio:studio,prompt:prompt)
        }
    }
}

private struct PromptEditor: View {
    @ObservedObject private var language = LanguageSettings.shared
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
    @State private var error: Issue?
    @State private var reading = false
    @State private var reset = false
    @State private var count = 0
    @State private var pages: [ScriptPage] = []
    @State private var startPage: Int?
    @State private var showPages = false
    @State private var linked: Bool
    private static let outline = """
    [Slide 1 – Introduction]
    Good morning everyone. Today I will present our project.

    [Slide 2 – Methodology]
    Our approach consists of three stages.

    [Demo]
    Now let me demonstrate how it works.

    [Slide 3 – Results]
    As you can see from the results, the new method improves accuracy.
    """
    @State private var authorizing = false

    private enum Issue {
        case paste, empty, chooseMic, allowMic, allowSpeech, unavailable, failedImport(Error)

        var message: String {
            switch self {
            case .paste: return L("Copy some text first.", "请先复制一些文本。")
            case .empty: return L("Enter a script containing words.", "请输入包含文字的讲稿。")
            case .chooseMic:
                return L("Select a microphone in the recorder first.", "请先在主窗口选择麦克风。")
            case .allowMic:
                return L("Allow microphone access and select an input first.", "请先允许访问麦克风并选择输入设备。")
            case .allowSpeech:
                return L("Allow Speech Recognition or select Auto Scroll.", "请允许语音识别，或选择自动滚动。")
            case .unavailable:
                return L("On-device English (US) speech recognition is unavailable. Select Auto Scroll.",
                         "本机暂时无法识别美式英语，请选择自动滚动。")
            case .failedImport(let error): return error.localizedDescription
            }
        }
    }

    init(studio:Studio,prompt:Teleprompter) {
        self.studio = studio
        self.prompt = prompt
        let temporary = studio.uiCheck || CommandLine.arguments.contains("--rehearsal") ||
            CommandLine.arguments.contains("--voice-fixture")
        _library = StateObject(wrappedValue: ScriptLibrary(
            directory: temporary ? nil : ScriptLibrary.defaultDirectory,
            initialText: prompt.script.text))
        _linked = State(initialValue:studio.followSlides)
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
                    Text(L("Invisible Teleprompter", "隐形提词器")).font(.title3.weight(.semibold))
                    Text(L("Your script stays out of Bubble Recorder videos.", "讲稿不会出现在 Bubble Recorder 录制的视频中。")).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("Paste", "粘贴")) {
                    if let contents = NSPasteboard.general.string(forType:.string) {
                        library.replaceText(contents); error = nil
                    } else { error = .paste }
                }
                Button { load() } label: { Label(L("Import…", "导入…"),systemImage:"doc.badge.plus") }
            }
            scriptBar
            VStack(spacing:0) {
                ZStack(alignment:.topLeading) {
                    TextEditor(text:$library.text).id(library.current.id)
                        .font(.system(size:15)).lineSpacing(4)
                        .scrollContentBackground(.hidden).padding(9)
                    if library.text.isEmpty {
                        Text(L("Paste your English script here, or import TXT, Markdown or PDF.", "在这里粘贴英文讲稿，或导入 TXT、Markdown 或 PDF 文件。"))
                            .font(.system(size:14)).foregroundStyle(.tertiary).padding(14).allowsHitTesting(false)
                    }
                }
                HStack {
                    let words = L(count == 1 ? "1 word" : "\(count) words", "\(count) 词")
                    Text(words + "  ·  " + durationText(Int(ceil(Double(count)*60/wpm.rounded()))))
                        .monospacedDigit()
                    Spacer()
                    Button {
                        showPages.toggle()
                    } label: {
                        Label(pages.isEmpty ? L("Slide template","分页模板") : L("\(pages.count) pages","\(pages.count) 页"),
                              systemImage:"rectangle.on.rectangle")
                    }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    .popover(isPresented:$showPages) {
                        SlideOptions(pages:pages,target:studio.target,linked:$linked,initial:$startPage) {
                            library.newScript(title:L("Presentation","演讲稿"),text:Self.outline)
                            startPage = nil
                            showPages = false
                        }
                    }
                    if library.saveError != nil {
                        Label(L("Not saved", "未保存"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if library.temporary {
                        Text(L("Temporary script", "临时讲稿"))
                    } else {
                        Label(library.saving ? L("Saving…", "正在保存…") : L("Autosaved on this Mac", "已自动保存到本机"),
                              systemImage: library.saving ? "clock" : "lock")
                            .help(L("Up to 20 previous versions are kept locally in Application Support.", "本机的 Application Support 文件夹最多保留 20 个历史版本。"))
                    }
                }.foregroundStyle(.secondary).font(.caption).padding(.horizontal,13).padding(.bottom,9)
            }.frame(height:175).background(.background,in:RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).stroke(.primary.opacity(0.10)))
                .task(id:library.text) {
                    let raw = library.text
                    try? await Task.sleep(nanoseconds:120_000_000)
                    guard !Task.isCancelled else { return }
                    let parsed = await Task.detached(priority:.userInitiated) { ScriptText(raw) }.value
                    guard !Task.isCancelled else { return }
                    pages = parsed.pages
                    count = parsed.words.count
                    if let startPage, !pages.indices.contains(startPage) { self.startPage = nil }
                }
                .onChange(of:library.current.id) { _,_ in startPage = nil }
            if !pages.isEmpty {
                HStack {
                    Toggle(L("Follow PowerPoint & browser","跟随 PowerPoint 和浏览器"),isOn:$linked)
                        .toggleStyle(.switch).controlSize(.small)
                    Spacer()
                    if let startPage, pages.indices.contains(startPage) {
                        Text(pages[startPage].title).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Button(L("Pages…","分页设置…")) { showPages = true }.controlSize(.small)
                }
            }
            HStack {
                Text(L("Reading mode", "提词模式")).fontWeight(.medium)
                Spacer()
                Picker(L("Reading mode", "提词模式"),selection:$voiceMode) {
                    Text(L("Auto Scroll", "自动滚动")).tag(false)
                    Text(L("Voice Tracking", "语音跟读")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width:252)
            }
            if voiceMode {
                HStack {
                    Image(systemName:"waveform")
                    Text(L("Follows spoken English on this Mac. Uses your selected mic, even when muted in the recording.", "在本机识别英语并跟随朗读进度。录制时即使静音，跟读仍会使用所选麦克风。"))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                }.frame(minHeight:32)
            } else {
                HStack {
                    Text(L("Reading speed", "滚动速度")).frame(width:113,alignment:.leading)
                    Slider(value:$wpm,in:45...300).accessibilityLabel(L("Reading speed", "滚动速度"))
                    let rate = Int(wpm.rounded())
                    Text(L("\(rate) wpm", "\(rate) 词/分")).lineLimit(1).frame(width:88,alignment:.trailing).monospacedDigit()
                }.frame(minHeight:32)
            }
            HStack {
                Text(L("Text size", "字号")).frame(width:113,alignment:.leading)
                Slider(value:$fontSize,in:16...60).accessibilityLabel(L("Text size", "字号"))
                Text("\(Int(fontSize.rounded())) pt").lineLimit(1).frame(width:88,alignment:.trailing).monospacedDigit()
            }
            HStack {
                Text(L("Opacity", "背景不透明度")).frame(width:113,alignment:.leading)
                Slider(value:$opacity,in:0.1...1).accessibilityLabel(L("Opacity", "背景不透明度"))
                Text("\(Int((opacity*100).rounded()))%").lineLimit(1).frame(width:88,alignment:.trailing).monospacedDigit()
            }
            Text(L("Lower the opacity to see your slides. Option-scroll over the prompter to adjust it live.", "降低不透明度可透出幻灯片。按住 Option 在提词器上滚动即可实时调整。"))
                .font(.caption).foregroundStyle(.secondary).padding(.top,-7)
            HStack {
                Toggle(L("Start with recording", "录制时自动开始提词"),isOn:$startWithRecording)
                Spacer()
                Button(reset ? L("Position reset", "位置已重置") : L("Reset Position", "重置位置")) {
                    reset = true
                }.controlSize(.small).disabled(reset)
            }
            Divider()
            if let saveError = library.saveError {
                HStack {
                    Text(saveError).foregroundStyle(.orange).font(.callout).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    Button(L("Copy Text", "复制文本")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(library.text, forType: .string)
                    }.controlSize(.small).disabled(library.text.isEmpty)
                    if library.canRetry {
                        Button(L("Retry", "重试")) { library.flush() }.controlSize(.small)
                    }
                }
            } else if let warning = error?.message ?? (voiceMode ? prompt.notice : nil) {
                HStack {
                    Text(warning).foregroundStyle(.orange).font(.callout).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    if voiceMode {
                        Button(L("Privacy Settings", "隐私设置")) {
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
                    Button(L("Hide", "隐藏")) { close(.hide) }
                }
                Spacer()
                Button(L("Close", "关闭")) { close(.close) }.keyboardShortcut(.cancelAction)
                    .help(L("Keep draft edits without changing the displayed script or reading settings", "保留草稿，不更改当前显示的讲稿或提词设置"))
                Button(L("Show Prompter", "显示提词器")) { Task { await apply() } }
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
            .alert(L("Close with unsaved edits?", "有未保存的修改，仍要关闭吗？"), isPresented: $closingUnsaved) {
                Button(L("Keep Editing", "继续编辑"), role: .cancel) {}
                Button(L("Continue Anyway", "仍然关闭"), role: .destructive) { finish(dismissal) }
            } message: {
                Text(L("Your edits could not be saved. Copy them before closing to avoid losing them.", "修改未能保存，请先复制讲稿，以免关闭后丢失。"))
            }
    }

    private var scriptBar: some View {
        HStack(spacing: 10) {
            Menu {
                Button(L("New Script", "新建讲稿"), systemImage: "doc.badge.plus") {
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
                Button(L("Delete This Script…", "删除当前讲稿…"), role: .destructive) { confirmingRemoval = true }
                    .disabled(library.saveError != nil)
            } label: {
                Label(L("Scripts", "讲稿库"), systemImage: "books.vertical")
            }.fixedSize()
            .confirmationDialog(L("Delete “\(library.current.name)” and its history?",
                                  "删除“\(library.current.name)”及其所有历史版本吗？"),
                                isPresented: $confirmingRemoval, titleVisibility: .visible) {
                Button(L("Delete Script", "删除讲稿"), role: .destructive) {
                    if prompt.script.text == library.text { prompt.load("") }
                    library.removeCurrent()
                    library.flush()
                    error = nil
                }
                Button(L("Cancel", "取消"), role: .cancel) {}
            } message: {
                Text(L("The local copy and all its saved versions will be removed from this Mac.", "本机上的这份讲稿及其所有历史版本都将被删除。"))
            }
            TextField(L("Script name", "讲稿名称"), text: $library.title, prompt: Text(library.current.name))
                .textFieldStyle(.roundedBorder).id(library.current.id)
                .help(L("Name this script or use its first line", "为讲稿命名，留空则使用首行内容"))
            Button {
                historyOpen = true
            } label: {
                Label(L("History", "历史版本"), systemImage: "clock.arrow.circlepath")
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
            studio.followSlides = linked
            prompt.load(library.text)
            guard prompt.loaded else { error = .empty; return }
            prompt.voiceMode = voiceMode
            prompt.startWithRecording = startWithRecording
            prompt.fontSize = fontSize.rounded()
            prompt.opacity = (opacity * 100).rounded() / 100
            prompt.wpm = wpm.rounded()
        }
        prompt.editing = false
        if action == .show {
            if let startPage { prompt.goToPage(startPage) }
            if !prompt.visible { prompt.show() }
            if reset { prompt.panel.resetPosition() }
        }
    }

    private func load() {
        let dialog = NSOpenPanel()
        dialog.allowsMultipleSelection = false
        dialog.allowedContentTypes = [.plainText,.pdf] + ["md","markdown"].compactMap { UTType(filenameExtension:$0) }
        dialog.prompt = L("Import", "导入")
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        reading = true
        Task {
            defer { reading = false }
            do {
                let imported = try await Task.detached(priority:.userInitiated) { try ScriptText.load(url) }.value
                library.newScript(title: url.deletingPathExtension().lastPathComponent, text: imported)
                error = nil
            } catch { self.error = .failedImport(error) }
        }
    }

    private func apply() async {
        authorizing = true
        defer { authorizing = false }
        if voiceMode {
            guard studio.wantsMic else { error = .chooseMic; return }
            if AVCaptureDevice.authorizationStatus(for:.audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for:.audio)
            }
            studio.refresh()
            guard Access.microphone.allowed, !studio.mic.isEmpty else {
                error = .allowMic; return
            }
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                await withCheckedContinuation { (reply:CheckedContinuation<Void,Never>) in
                    SFSpeechRecognizer.requestAuthorization { _ in reply.resume() }
                }
            }
            guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
                error = .allowSpeech; return
            }
            guard SFSpeechRecognizer(locale:Locale(identifier:"en-US"))?.supportsOnDeviceRecognition == true else {
                error = .unavailable; return
            }
        }
        if linked, !studio.uiCheck, !ScriptText(library.text).pages.isEmpty {
            await studio.follow.prepare()
        }
        close(.show)
    }
}

private struct ScriptHistory: View {
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var library: ScriptLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?

    var body: some View {
        let history = library.current.history
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Version History", "历史版本")).font(.headline)
            if let revision = history.first(where: { $0.id == selected }) ?? history.first {
                Picker(L("Version", "版本"), selection: Binding(
                    get: { revision.id }, set: { selected = $0 }
                )) {
                    ForEach(Array(history.enumerated()), id: \.element.id) { number, saved in
                        let format = Date.FormatStyle(date: .abbreviated, time: .standard,
                                                      locale: Locale(identifier: L("en_US", "zh_CN")))
                        Text("\(number + 1)  ·  \(saved.date.formatted(format))")
                            .tag(saved.id)
                    }
                }.labelsHidden()
                if !revision.title.isEmpty { Text(revision.title).font(.callout.bold()).lineLimit(1) }
                ScrollView {
                    Text(revision.text).frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled).padding(10)
                }.id(revision.id).frame(height: 150).background(.background, in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Button(L("Cancel", "取消")) { dismiss() }
                    Spacer()
                    Button(L("Restore This Version", "恢复此版本")) {
                        library.restore(revision)
                        library.flush()
                        dismiss()
                    }.buttonStyle(.borderedProminent)
                }
            }
        }.padding(16).frame(width: 375)
    }
}
