import SwiftUI
import AVFoundation
import Speech

struct CaptionPanel: View {
    let source: URL
    let onExport: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var language = LanguageSettings.shared
    @State private var cues: [CaptionCue] = []
    @State private var preview: CGImage?
    @State private var selected: UUID?
    @FocusState private var editing: UUID?
    @State private var job: Task<Void, Never>?
    @State private var exporting = false
    @State private var fraction: Double = 0
    @State private var error: String?
    @State private var showSettings = false
    @State private var srt: URL?

    private var selectedCue: CaptionCue? { cues.first { $0.id == selected } }
    private var hasText: Bool { cues.contains { !$0.clean.isEmpty } }
    private var busy: Bool { job != nil }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label(L("English captions","英文字幕"),systemImage:"captions.bubble")
                    .font(.title3.bold())
                Spacer()
                Button(L("Close","关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(busy)
            }
            HStack(alignment:.top,spacing:18) {
                VStack(alignment:.leading,spacing:9) {
                    ZStack {
                        Color.black
                        if let preview {
                            Image(decorative:preview,scale:1).resizable().scaledToFit()
                        } else { Image(systemName:"film").font(.title).foregroundStyle(.secondary) }
                    }
                    .frame(width:264,height:158)
                    .clipShape(RoundedRectangle(cornerRadius:9,style:.continuous))
                    Text(source.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Text(cues.isEmpty ?
                         L("Uses the recorded audio and on-device English (US) recognition. No audio leaves your Mac.",
                           "从录制音轨生成美式英语字幕。仅在本机识别，不上传音频。") :
                         L("Select a time to preview a frame. Edit the text or clear a line to omit it. Exports go beside the original.",
                           "点时间预览画面。可修改字幕，清空一行即可跳过。导出文件保存在原视频旁。"))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:0)
                    if let srt {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([srt])
                        } label: {
                            Label(L("Show SRT in Finder","在访达中显示 SRT"),systemImage:"folder")
                        }
                    }
                    if showSettings {
                        Button(L("Speech Privacy Settings…","语音识别权限设置…")) {
                            if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }.frame(width:264)
                Group {
                    if cues.isEmpty {
                        VStack(spacing:12) {
                            Image(systemName:"waveform.badge.magnifyingglass")
                                .font(.largeTitle).foregroundStyle(.secondary)
                            if busy {
                                Text(L("Recognizing English…","正在识别英语…"))
                            } else {
                                Button(L("Generate Captions","生成英文字幕")) { run(export:false) }
                                    .buttonStyle(.borderedProminent).controlSize(.large)
                            }
                        }.frame(maxWidth:.infinity,maxHeight:.infinity)
                    } else { editor }
                }
                .background(.quaternary.opacity(0.4),in:RoundedRectangle(cornerRadius:10))
            }.frame(height:312)
            .task(id:selectedCue) {
                do {
                    if selectedCue != nil { try await Task.sleep(nanoseconds:130_000_000) }
                    let image = try await Captions.preview(source:source,cue:selectedCue)
                    if !Task.isCancelled { preview = image }
                } catch {
                    if !Task.isCancelled { preview = nil }
                }
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).lineLimit(3).help(error)
            }
            if busy || !cues.isEmpty {
                Divider()
                HStack {
                    if busy {
                        Text(exporting ? L("Writing MP4…","正在导出 MP4…") : L("Transcribing…","正在生成字幕…"))
                        ProgressView(value:fraction).progressViewStyle(.linear)
                        Button(L("Cancel","取消")) { job?.cancel() }
                    } else {
                        Text(L("\(cues.count) captions","共 \(cues.count) 条字幕")).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("Export SRT","导出 SRT")) {
                            do {
                                srt = try Captions.saveSRT(source:source,cues:cues)
                                error = nil
                            } catch { self.error = error.localizedDescription }
                        }
                        Button(L("Burn into New MP4","嵌入字幕并另存 MP4")) { run(export:true) }
                            .buttonStyle(.borderedProminent)
                    }
                }.disabled(!busy && !hasText)
            }
        }
        .padding(20).frame(width:692)
        .background(Color(nsColor:.windowBackgroundColor))
        .interactiveDismissDisabled(busy)
        .onDisappear { job?.cancel() }
    }

    private var editor: some View {
        List($cues) { $cue in
            HStack(alignment:.firstTextBaseline,spacing:10) {
                Button(Captions.timecode(cue.start)) { selected = cue.id }
                    .buttonStyle(.plain).font(.caption.monospacedDigit())
                    .foregroundStyle(Color.accentColor)
                TextField(L("Omit","跳过"),text:$cue.text,axis:.vertical)
                    .textFieldStyle(.plain).lineLimit(1...5).focused($editing,equals:cue.id)
            }
            .padding(.vertical,6)
            .listRowBackground(cue.id == selected ? Color.accentColor.opacity(0.10) : .clear)
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .onChange(of:editing) { _, id in if let id { selected = id } }
        .onChange(of:cues) { _, _ in
            if let editing { selected = editing }
            srt = nil
        }
        .disabled(busy)
    }

    @MainActor private func run(export: Bool) {
        guard !busy else { return }
        exporting = export
        fraction = 0
        error = nil
        showSettings = false
        job = Task {
            defer { job = nil }
            do {
                if export {
                    let url = try await Captions.burn(source:source,cues:cues) { fraction = $0 }
                    dismiss()
                    onExport(url)
                } else {
                    guard source.isFileURL, try await !AVURLAsset(url:source).loadTracks(withMediaType:.audio).isEmpty
                    else { throw Captions.missingAudio }
                    try Task.checkCancellation()
                    var permission = SFSpeechRecognizer.authorizationStatus()
                    if permission == .notDetermined {
                        permission = await withCheckedContinuation { continuation in
                            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning:$0) }
                        }
                    }
                    try Task.checkCancellation()
                    guard permission == .authorized else {
                        showSettings = true
                        throw Captions.permissionError
                    }
                    cues = try await Captions.transcribe(source:source) { fraction = $0 }
                    selected = cues.first?.id
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
