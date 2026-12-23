import SwiftUI
import AVKit

private let red = Color(red:0.89,green:0.135,blue:0.205)

private extension View {
    func iconHelp(_ title: String) -> some View {
        self.help(title).accessibilityLabel(title)
    }
}

private struct RecordButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size:14,weight:.semibold))
            .foregroundStyle(.white).frame(maxWidth:.infinity,minHeight:44)
            .background(configuration.isPressed ? Color(red:0.78,green:0.10,blue:0.16) : red,in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).stroke(.black.opacity(0.08)))
            .shadow(color:red.opacity(configuration.isPressed ? 0 : 0.17),radius:5,y:2)
            .scaleEffect(configuration.isPressed ? 0.986 : 1)
            .animation(.easeOut(duration:0.12),value:configuration.isPressed)
    }
}
private struct MicMeter: View {
    @ObservedObject private var language = LanguageSettings.shared
    let level: Float
    var body: some View {
        HStack(spacing:2) {
            ForEach(0..<16,id:\.self) { i in
                let lit = Float(i)/16 < level
                Capsule().fill(lit ? (i > 13 ? Color.orange : Color.green) : Color.secondary.opacity(0.22))
                    .frame(width:3,height:9)
            }
        }.accessibilityLabel(L("Microphone level", "麦克风音量")).accessibilityValue(L("\(Int(level*100)) percent", "百分之\(Int(level*100))"))
    }
}

struct MainView: View {
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var studio: Studio
    // Keep AppKit out of the SwiftUI / AVPlayerView constraint feedback loop
    // when switching between setup, exporting and preview on macOS.
    static let windowSize = NSSize(width:612,height:428)
    @ObservedObject var keys: Shortcuts
    @State private var editingBubble = false
    @State private var scenes = false
    @State private var shortcuts = false
    @State private var options = false
    @State private var goal = false
    @State private var checks = false
    @State private var effects = false
    private var s: Studio { studio }
    var body: some View {
        VStack(spacing:0) {
            if s.phase == .review, let file = s.file {
                Review(studio:s,url:file)
            } else {
                header
                HStack(spacing:22) {
                    cameraColumn.frame(width:218)
                    if let warning = studio.preflightWarning {
                        VStack(alignment:.leading,spacing:14) {
                            Label(L("Before recording", "录制前提醒"),systemImage:"exclamationmark.triangle.fill")
                                .font(.headline).foregroundStyle(.orange)
                            Text(warning).fixedSize(horizontal:false,vertical:true)
                            if s.wantsMic {
                                Divider()
                                HStack {
                                    Text(s.muted ? L("Muted", "已静音") : L("Microphone", "麦克风")).font(.callout)
                                    Spacer()
                                    MicMeter(level:s.level)
                                }
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    } else { deviceColumn.frame(maxWidth:.infinity) }
                }.padding(.horizontal,22).padding(.bottom,20)
                Divider()
                if studio.preflightWarning != nil {
                    HStack {
                        Button(L("Back to Setup", "返回设置")) { s.resolveCheck(false) }.keyboardShortcut(.cancelAction)
                        Spacer()
                        if s.wantsMic && s.muted {
                            Button(L("Unmute & Record", "取消静音并录制")) { s.muted = false; s.resolveCheck(true) }
                        }
                        Button(L("Record Anyway", "仍然录制")) { s.resolveCheck(true) }.buttonStyle(.borderedProminent)
                    }.frame(height:44).padding(.horizontal,22).padding(.vertical,17)
                } else {
                    footer.padding(.horizontal,22).padding(.vertical,17)
                        .background(.primary.opacity(0.022))
                }
            }
        }
        .frame(width:Self.windowSize.width,height:Self.windowSize.height)
        .background(.regularMaterial)
        .alert("Bubble Recorder",isPresented:Binding(get:{s.issue != nil},set:{ if !$0 { s.issue = nil } })) {
            if let permission = s.permission {
                Button(L("Open System Settings", "打开系统设置")) { permission.settings(); s.permission = nil }
            }
            Button(L("OK", "好"),role:.cancel) { s.permission = nil }
        } message: { Text(s.issue ?? "") }
    }

    private var header: some View {
        HStack(spacing:11) {
            Text("Bubble Recorder").font(.system(size:19,weight:.semibold)).tracking(-0.45)
            Spacer()
            Button { s.openMovie() } label: { Image(systemName:"folder") }
                .iconHelp(L("Open an MP4 to edit or caption (⌘O)", "打开 MP4 剪辑或添加字幕 (⌘O)"))
                .disabled(!s.canChange || s.postProcessing)
            Button { effects.toggle() } label: {
                Label(L("Effects","效果"),systemImage:"wand.and.stars")
                    .font(.system(size:12,weight:.medium))
                    .padding(.vertical,5).padding(.horizontal,9)
                    .background(.primary.opacity(0.065),in:RoundedRectangle(cornerRadius:7))
                    .foregroundStyle(s.effectsEnabled ? Color.accentColor : Color.primary)
            }.disabled(!s.canChange)
                .popover(isPresented:$effects) { EffectsView(studio:s) }
            PromptButton(studio:s,prompt:s.prompt)
            Button { checks.toggle() } label: {
                Image(systemName:"checklist")
            }.iconHelp(L("Recording check", "录制前检查"))
                .disabled(!s.canChange)
                .popover(isPresented:$checks) { CheckView(studio:s) }
            Button { shortcuts.toggle() } label: {
                Image(systemName:keys.problem == nil ? "keyboard" : "exclamationmark.triangle")
                    .foregroundStyle(keys.problem == nil ? Color.secondary : .orange)
            }.iconHelp(L("Global shortcuts", "全局快捷键"))
                .popover(isPresented:$shortcuts) { ShortcutSettings(keys:keys) }
            LanguagePicker()
            Button { options.toggle() } label: { Image(systemName:"slider.horizontal.3") }
                .iconHelp(L("Recording settings", "录制设置"))
                .popover(isPresented:$options) { Settings(studio:s,close:{options=false}) }
        }.buttonStyle(.plain).font(.system(size:16,weight:.medium))
            .padding(.horizontal,23).padding(.top,5).padding(.bottom,19)
    }
    private var cameraColumn: some View {
        VStack(spacing:12) {
            ZStack {
                RoundedRectangle(cornerRadius:17,style:.continuous)
                    .fill(Color(red:0.115,green:0.125,blue:0.15))
                if s.cameraReady && s.wantsCamera {
                    CameraPreview(controller:s.bubble,style:s.style).frame(width:158,height:158)
                        .opacity(s.style.visible ? 1 : 0.32)
                    if !s.style.visible {
                        Label(L("Hidden", "已隐藏"),systemImage:"eye.slash").fontWeight(.medium)
                            .padding(8).background(.black.opacity(0.6),in:Capsule())
                    }
                } else {
                    Circle().fill(.white.opacity(0.045)).frame(width:158,height:158)
                        .overlay(Circle().stroke(.white.opacity(0.19),lineWidth:1))
                    VStack(spacing:12) {
                        Image(systemName:s.wantsCamera ? "person.crop.circle" : "video.slash")
                            .font(.system(size:40,weight:.light)).foregroundStyle(.white.opacity(0.66))
                        if s.wantsCamera && !s.cameraGranted {
                            Button(L("Enable Camera", "启用摄像头")) { Task { await s.request(.camera) } }
                                .buttonStyle(.plain).font(.system(size:12,weight:.medium))
                                .padding(.horizontal,12).padding(.vertical,6)
                                .background(.white.opacity(0.15),in:Capsule())
                        } else {
                            Text(!s.wantsCamera ? L("Camera off", "摄像头已关闭") :
                                s.cameras.isEmpty ? L("No camera", "未找到摄像头") : L("Connecting…", "正在连接…"))
                                .font(.caption).foregroundStyle(.white.opacity(0.77))
                        }
                    }
                }
                VStack {
                    HStack {
                        Circle().fill(s.cameraReady && s.style.visible ? Color.green : .white.opacity(0.4))
                            .frame(width:6,height:6)
                        Button { scenes.toggle() } label: {
                            HStack(spacing:5) {
                                Text(s.bubble.scene?.title ?? L("Scenes","场景"))
                                Image(systemName:"chevron.down").font(.system(size:9,weight:.semibold))
                            }.font(.system(size:12,weight:.medium)).padding(.horizontal,8).padding(.vertical,4)
                                .background(.white.opacity(0.12),in:Capsule())
                        }.disabled(!(s.canChange || s.recording) || !s.wantsCamera)
                            .popover(isPresented:$scenes) { ScenePicker(studio:s) }
                        Spacer()
                        Button { s.action(2) } label: {
                            Image(systemName:s.style.visible ? "eye" : "eye.slash").frame(width:24,height:18)
                        }.disabled(!s.wantsCamera)
                            .iconHelp(s.style.visible ? L("Hide floating camera", "隐藏摄像头气泡") :
                                                        L("Show floating camera", "显示摄像头气泡"))
                    }
                    Spacer()
                    HStack(spacing:22) {
                        ForEach(0..<4,id:\.self) { i in
                            Button { s.bubble.place(i) } label: {
                                ZStack(alignment:[Alignment.topLeading,.topTrailing,.bottomLeading,.bottomTrailing][i]) {
                                    RoundedRectangle(cornerRadius:3).stroke(.white.opacity(0.6),lineWidth:1.15)
                                        .frame(width:22,height:15)
                                    Circle().fill(.white).frame(width:5,height:5).padding(2.4)
                                }.frame(width:24,height:20).contentShape(Rectangle())
                            }.iconHelp([L("Top left", "左上角"), L("Top right", "右上角"),
                                       L("Bottom left", "左下角"), L("Bottom right", "右下角")][i])
                        }
                    }
                }.buttonStyle(.plain).padding(13)
            }.frame(height:246).foregroundStyle(.white)
            Button { editingBubble.toggle() } label: {
                HStack(spacing:7) {
                    Image(systemName:"circle.dotted")
                    Text(L("Camera Bubble", "摄像头气泡")).fontWeight(.medium)
                    Spacer()
                    Text("\(Int(s.style.diameter)) pt").foregroundStyle(.secondary).monospacedDigit()
                    Image(systemName:"chevron.down").font(.caption).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).popover(isPresented:$editingBubble) { BubbleEditor(studio:s) }
        }
    }

    private func row<Content:View>(_ icon:String, _ title:String, @ViewBuilder content:()->Content) -> some View {
        HStack(spacing:9) {
            Image(systemName:icon).font(.system(size:15)).foregroundStyle(.secondary).frame(width:19)
            Text(title).font(.system(size:13,weight:.medium))
            Spacer(minLength:2)
            content()
        }.frame(height:44)
    }
    private var deviceColumn: some View {
        VStack(spacing:0) {
            row("display",L("Display", "显示器")) {
                Picker(L("Display", "显示器"),selection:$studio.display) {
                    ForEach(s.screens,id:\.displayID) { screen in
                        Text(screen.localizedName).tag(screen.displayID)
                    }
                }.labelsHidden().frame(maxWidth:192)
            }
            Divider()
            row("video",L("Camera", "摄像头")) {
                Picker(L("Camera", "摄像头"),selection:$studio.camera) {
                    if s.camera.isEmpty { Text(L("Default camera", "默认摄像头")).tag("") }
                    ForEach(s.cameras,id:\.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    Divider(); Text(L("Off", "关闭")).tag("off")
                }.labelsHidden().frame(maxWidth:192)
            }
            Divider()
            row("mic",L("Microphone", "麦克风")) {
                Picker(L("Microphone", "麦克风"),selection:$studio.mic) {
                    if s.mic.isEmpty { Text(L("Default input", "默认输入")).tag("") }
                    ForEach(s.mics,id:\.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    Divider(); Text(L("Off", "关闭")).tag("off")
                }.labelsHidden().frame(maxWidth:192)
            }
            HStack {
                if s.wantsMic && !s.micGranted {
                    Button(L("Enable Microphone", "启用麦克风")) { Task { await s.request(.microphone) } }.buttonStyle(.link)
                } else {
                    Button { s.action(3) } label: {
                        Label(s.muted ? L("Unmute", "取消静音") : L("Mute", "静音"),systemImage:s.muted ? "mic.slash.fill" : "mic")
                    }.buttonStyle(.plain).disabled(!s.wantsMic)
                }
                Spacer()
                MicMeter(level:s.muted ? 0 : s.level)
            }.font(.caption).foregroundStyle(.secondary).padding(.leading,28).padding(.bottom,12)
            Divider()
            row("speaker.wave.2",L("System Audio", "系统声音")) {
                Toggle(L("Record system audio", "录制系统声音"),isOn:$studio.system).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            Divider()
            row("rectangle.inset.filled",L("Quality", "画质")) {
                Picker(L("Quality", "画质"),selection:$studio.native) {
                    Text("1080p").tag(false)
                    Text(L("Original", "原始分辨率")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width:178)
            }
            if let size = s.size {
                Text("\(String(size.width)) × \(String(size.height))  ·  30 fps  ·  MP4")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,alignment:.trailing).padding(.bottom,4)
            }
        }.disabled(!s.canChange)
    }
    private var footer: some View {
        HStack(spacing:17) {
            if s.recording {
                Text(s.timeText).font(.system(size:18,weight:.medium,design:.rounded)).monospacedDigit()
                Button(s.phase == .paused ? L("Resume", "继续") : L("Pause", "暂停")) { s.pause() }
                if s.canUndoRetake {
                    Button(L("Undo", "撤销")) { s.undoRetake() }.help(L("Undo retake", "撤销重录"))
                } else {
                    Button { s.retake(s.retakeSeconds) } label: {
                        Image(systemName:"gobackward.\(s.retakeSeconds)")
                    }.iconHelp(L("Retake the last \(s.retakeSeconds) seconds", "重录最近 \(s.retakeSeconds) 秒"))
                }
            } else {
                Button { s.countdown.toggle() } label: {
                    Label(L("3 sec", "3 秒"),systemImage:"timer").foregroundStyle(s.countdown ? Color.primary : .secondary)
                        .strikethrough(!s.countdown)
                }.buttonStyle(.plain).help(L("Three-second countdown", "3 秒倒计时")).disabled(!s.canChange)
                Divider().frame(height:16)
                Button { goal.toggle() } label: {
                    Label(s.target == 0 ? L("No target", "未设目标") : durationText(s.target),systemImage:"flag")
                        .monospacedDigit()
                }.buttonStyle(.plain).help(L("Target duration", "目标时长")).disabled(!s.canChange)
                    .popover(isPresented:$goal) { GoalPicker(studio:s) }
            }
            Spacer(minLength:0)
            Button { s.action(0) } label: {
                HStack(spacing:9) {
                    if s.phase == .saving || s.phase == .preparing { ProgressView().controlSize(.small) }
                    else { Image(systemName:s.recording ? "stop.fill" : s.phase == .counting ? "xmark" : "record.circle") }
                    Text(s.recordLabel)
                    Spacer()
                    Text(keys.label(0)).font(.system(size:12)).opacity(0.82)
                }.padding(.horizontal,17)
            }.buttonStyle(RecordButton()).frame(width:298)
                .disabled(s.phase == .saving || s.phase == .preparing)
        }.frame(height:44)
    }
}

private struct BubbleEditor: View {
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Text(L("Camera Bubble", "摄像头气泡")).font(.headline)
            HStack {
                ForEach([120,176,240],id:\.self) { size in
                    Button { studio.style.diameter = CGFloat(size) } label: {
                        Text(size == 120 ? L("Small", "小") : size == 176 ? L("Medium", "中") : L("Large", "大")).frame(maxWidth:.infinity)
                    }.buttonStyle(.bordered).tint(studio.style.diameter == CGFloat(size) ? .accentColor : nil)
                }
            }
            HStack {
                Slider(value:$studio.style.diameter,in:80...400,step:1)
                    .accessibilityLabel(L("Bubble size", "气泡大小"))
                Text("\(Int(studio.style.diameter)) pt").monospacedDigit().frame(width:48)
            }
            Divider()
            HStack {
                ColorPicker(L("Border", "边框"),selection:Binding(get:{Color(nsColor:studio.style.color)},
                    set:{studio.style.color = NSColor($0)}),supportsOpacity:false)
                Slider(value:$studio.style.border,in:0...12,step:0.5)
                    .accessibilityLabel(L("Border width", "边框粗细"))
                Text(String(format:"%.1f",studio.style.border)).monospacedDigit().frame(width:30)
            }
            Toggle(L("Mirror horizontally", "水平镜像"),isOn:$studio.style.mirror)
            Toggle(L("Shadow", "阴影"),isOn:$studio.style.shadow)
            Toggle(L("Move away from pointer while recording", "录制时自动避开鼠标指针"),isOn:$studio.avoidPointer)
            if studio.avoidPointer {
                Text(L("Hold Option as you approach to drag or resize the camera.", "先按住 Option 再移近气泡，即可拖动或缩放。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Toggle(L("Show floating camera", "显示摄像头气泡"),
                   isOn:Binding(get:{ studio.style.visible },set:studio.setCameraVisible))
            Text(L("Drag to move. Scroll to resize. Hold Option when releasing to skip corner snapping.",
                   "拖动气泡可移动，滚动可缩放。松开鼠标时按住 Option 可避免吸附到屏幕四角。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.frame(width:276).padding(18)
    }
}

private struct GoalPicker: View {
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(L("Target Duration", "目标时长")).font(.headline)
            HStack {
                ForEach([0,300,600,900],id:\.self) { time in
                    Button(time == 0 ? L("Off", "关闭") : L("\(time/60) min", "\(time/60) 分钟")) { studio.target = time }
                }
            }.controlSize(.small)
            Stepper(L("Target", "目标") + "   " + durationText(studio.target), value:$studio.target,in:0...359940,step:10)
                .monospacedDigit()
            Text(L("A quiet reminder appears at 30 and 10 seconds left. Recording continues past the target.",
                   "剩余 30 秒和 10 秒时会显示提醒。达到目标时长后仍会继续录制。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.frame(width:262).padding(18)
    }
}

private struct CheckView: View {
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var studio: Studio
    @State private var free: Int64?
    @State private var recentSignal = false
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(L("Recording Check", "录制前检查")).font(.headline)
            let displayReady = studio.screenGranted && studio.screen != nil
            status(L("Screen", "屏幕"),displayReady ? L("Allowed", "已授权") : L("Check access", "检查权限"),displayReady)
            let camera = !studio.wantsCamera ? L("Off", "关闭") :
                studio.cameraReady ? L("Live", "画面正常") : L("Check input", "检查输入")
            status(L("Camera", "摄像头"),camera,!studio.wantsCamera || studio.cameraReady)
            let heard = studio.micReady && !studio.muted && recentSignal
            let microphone = !studio.wantsMic ? L("Off", "关闭") :
                studio.muted ? L("Muted", "已静音") :
                !studio.micReady ? L("Check input", "检查输入") :
                heard ? L("Signal detected", "已检测到声音") : L("Speak to test", "请说话测试")
            status(L("Microphone", "麦克风"),microphone,!studio.wantsMic || heard)
            if studio.wantsMic { MicMeter(level:studio.level) }
            if let free, let size = studio.size {
                let ok = CaptureCheck.storage(free:free,bitrate:size.videoBitrate,target:studio.target) == .ready
                let available = ByteCountFormatter.string(fromByteCount:free,countStyle:.file)
                status(L("Storage", "存储空间"),L("\(available) free", "可用 \(available)"),ok)
            } else { status(L("Storage", "存储空间"),L("Check on start", "开始录制时检查"),false) }
            Divider()
            Text(L("Start Recording checks live display frames, selected devices and space for your recording and retakes.",
                   "开始录制时会检查屏幕画面、所选设备和录制及重录所需的存储空间。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.padding(18).frame(width:310)
        .onAppear {
            recentSignal = studio.audioWarning == nil
            var folder = studio.output
            while !FileManager.default.fileExists(atPath:folder.path) && folder.path.count > 1 {
                folder = folder.deletingLastPathComponent()
            }
            free = try? CaptureCheck.available(at:folder)
        }
        .onReceive(Timer.publish(every:1,on:.main,in:.common).autoconnect()) { _ in recentSignal = studio.audioWarning == nil }
    }
    private func status(_ label:String,_ detail:String,_ ok:Bool) -> some View {
        HStack {
            Image(systemName:ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? Color.green : .orange)
            Text(label)
            Spacer()
            Text(detail).foregroundStyle(.secondary)
        }.font(.callout)
    }
}

private struct Settings: View {
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var studio: Studio
    let close: () -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Text(L("Recording", "录制设置")).font(.headline)
            Toggle(L("Include pointer", "录制鼠标指针"),isOn:$studio.cursor).disabled(!studio.canChange)
            Toggle(L("3-second countdown", "3 秒倒计时"),isOn:$studio.countdown).disabled(!studio.canChange)
            Toggle(L("Show floating controls", "显示悬浮控制条"),isOn:$studio.showHUD)
            HStack {
                Text(L("Retake", "重录"))
                Spacer()
                Picker(L("Retake interval", "重录时长"),selection:$studio.retakeSeconds) {
                    ForEach([5,10,15],id:\.self) { Text(L("\($0)s", "\($0) 秒")).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width:166)
            }
            Text(L("\(studio.keys.label(6)) pauses and rewinds. Resume when ready. Unedited takes stay in Original Takes.",
                   "按 \(studio.keys.label(6)) 暂停并回退，准备好后再继续。原片保存在 Original Takes 文件夹中。"))
                .fixedSize(horizontal:false,vertical:true).font(.caption).foregroundStyle(.secondary)
            Divider()
            Text(L("Save to", "保存位置")).font(.headline)
            Text(studio.output.path(percentEncoded:false)).lineLimit(2).truncationMode(.middle)
                .foregroundStyle(.secondary).font(.caption)
            HStack {
                Button(L("Choose Folder…", "选择文件夹…")) { close(); studio.chooseFolder() }
                Button(L("Recover Video…", "恢复视频…")) { close(); studio.recover() }
            }.disabled(!studio.canChange)
            Divider()
            HStack {
                Image(systemName:studio.screenGranted ? "checkmark.circle.fill" : "display")
                Text(L("Screen Recording", "屏幕录制"))
                Spacer()
                Button(studio.screenGranted ? L("Settings", "设置") : L("Allow…", "授权…")) {
                    close()
                    if studio.screenGranted { Access.screen.settings() }
                    else { Task { await studio.request(.screen) } }
                }
            }.disabled(!studio.canChange)
        }.padding(18).frame(width:320)
    }
}

// Use AVKit directly. The SwiftUI VideoPlayer overlay can abort while resolving
// AVPlayerView on this SDK/runtime combination when the first preview is mounted.
struct MoviePreview: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AVPlayerView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width:width,height:height)
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        // AVKit changes constraints while detaching its controls. Let the
        // hosting view finish the transition before invalidating the player.
        DispatchQueue.main.async {
            view.player?.pause()
            view.player = nil
        }
    }
}

struct EffectsView: View {
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Text(L("Recording effects","录制效果")).font(.headline)
            Toggle(isOn:$studio.autoZoom) {
                Label(L("Zoom on click","点击自动放大"),systemImage:"plus.magnifyingglass")
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
            if studio.autoZoom {
                HStack {
                    Slider(value:$studio.zoomFactor,in:1.25...2,step:0.05)
                        .accessibilityLabel(L("Zoom factor","放大倍数"))
                    Text(String(format:"%.2f×",studio.zoomFactor)).monospacedDigit()
                }.padding(.leading,24)
            }
            Toggle(isOn:$studio.clickRings) {
                Label(L("Click rings","点击圆环"),systemImage:"circle.dotted")
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
            hint(L("Only in the video. The camera stays in place.",
                   "仅作用于成片，摄像头不会跟随画面放大。"))
            Divider()
            Toggle(isOn:$studio.voiceEnhancement) {
                Label(L("Enhance voice","人声增强"),systemImage:"waveform")
                    .frame(maxWidth:.infinity,alignment:.leading)
            }.disabled(!studio.wantsMic)
            hint(!studio.wantsMic ? L("Select a microphone first.","请先选择麦克风。") :
                L("Reduce noise and even out speech. Record system audio to reduce playback echo.",
                  "降低底噪、平衡人声音量。录制系统声音时还会减弱外放回声。"))
            Divider()
            Toggle(isOn:$studio.backgroundBlur) {
                Label(L("Blur camera background","摄像头背景虚化"),systemImage:"person.crop.circle")
                    .frame(maxWidth:.infinity,alignment:.leading)
            }.disabled(!studio.wantsCamera)
            hint(!studio.wantsCamera ? L("Select a camera first.","请先选择摄像头。") :
                L("If no person is detected, the original background can appear.",
                  "识别不到人物时会显示原背景，请勿用于遮挡敏感信息。"))
            Divider()
            Toggle(isOn:$studio.eyeContact) {
                Label(L("Eye contact","眼神矫正"),systemImage:"eye")
                    .frame(maxWidth:.infinity,alignment:.leading)
            }.disabled(!studio.wantsCamera)
            if studio.eyeContact && studio.wantsCamera {
                HStack {
                    Slider(value:$studio.eyeStrength,in:0.1...1,step:0.05)
                        .accessibilityLabel(L("Correction strength","矫正强度"))
                    Text("\(Int((studio.eyeStrength*100).rounded()))%").monospacedDigit()
                }.padding(.leading,24)
            }
            hint(L("Gently adjusts a slight downward gaze. Keep the prompter near the camera.",
                   "轻微调整向下的视线。请将提词器靠近摄像头。"))
        }.toggleStyle(.switch).controlSize(.small).font(.body)
            .padding(18).frame(width:300)
    }
    private func hint(_ message: String) -> some View {
        Text(message).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal:false,vertical:true).padding(.leading,24)
    }
}

private struct Review: View {
    private enum Tool: Int, Identifiable {
        case trim, captions
        var id: Int { rawValue }
    }
    @State private var tool: Tool?
    private func open(_ next: Tool) {
        studio.video?.pause()
        studio.postProcessing = true
        tool = next
    }
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var studio: Studio
    let url: URL
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)
                Text(L("Recording saved", "录制已保存")).font(.headline)
                Spacer()
                Text(url.lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
            }
            if studio.edited {
                Label(L("Retakes joined. The unedited copy is in Original Takes.",
                        "重录片段已合并。原片保存在 Original Takes 文件夹中。"),systemImage:"film.stack")
                    .font(.caption).foregroundStyle(.secondary)
            }
            MoviePreview(player:studio.video).frame(height:studio.edited ? 273 : 302).clipShape(RoundedRectangle(cornerRadius:10))
            HStack {
                Button { open(.trim) } label: { Label(L("Edit","剪辑"),systemImage:"scissors") }
                Button { open(.captions) } label: { Label(L("Captions","英文字幕"),systemImage:"captions.bubble") }
                Divider().frame(height:16)
                Button(L("Open Video", "打开视频")) { studio.video?.pause(); NSWorkspace.shared.open(url) }
                Button(L("Show in Finder", "在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Spacer()
                Button(L("New Recording", "新建录制")) { studio.setup() }.buttonStyle(.borderedProminent)
            }.disabled(studio.postProcessing)
        }.padding(20)
        .sheet(item:$tool,onDismiss:{ studio.postProcessing = false }) { choice in
            switch choice {
            case .trim: MovieEditor(source:url,onExport:studio.showCopy)
            case .captions: CaptionPanel(source:url,onExport:studio.showCopy)
            }
        }
    }
}

struct HUDView: View {
    @ObservedObject private var language = LanguageSettings.shared
    @ObservedObject var studio: Studio
    var body: some View {
        HStack(spacing:12) {
            Circle().fill(studio.phase == .paused ? .orange : Color.red).frame(width:8,height:8)
            Text(studio.reminder.isEmpty ? studio.timeText : studio.reminder)
                .monospacedDigit().fontWeight(.medium).foregroundStyle(studio.reminder.isEmpty ? Color.primary : .orange)
            if studio.wantsMic {
                Button { studio.action(3) } label: { Image(systemName:studio.muted ? "mic.slash.fill" : "mic.fill") }
                    .iconHelp(studio.muted ? L("Unmute", "取消静音") : L("Mute", "静音"))
            }
            Button { studio.retake(studio.retakeSeconds) } label: {
                Image(systemName:"gobackward.\(studio.retakeSeconds)")
            }.iconHelp(L("Retake \(studio.retakeSeconds)s · \(studio.keys.label(6))",
                         "重录 \(studio.retakeSeconds) 秒 · \(studio.keys.label(6))"))
            if studio.canUndoRetake {
                Button(L("Undo", "撤销")) { studio.undoRetake() }.help(L("Restore the cut before resuming", "继续录制前恢复已剪掉的片段"))
            }
            Button { studio.pause() } label: { Image(systemName:studio.phase == .paused ? "play.fill" : "pause.fill") }
                .iconHelp(studio.phase == .paused ? L("Resume", "继续") : L("Pause", "暂停"))
            Button { studio.stop() } label: { Image(systemName:"stop.fill").foregroundStyle(.red) }
                .iconHelp(L("Stop recording", "停止录制"))
        }.font(.system(size:13)).buttonStyle(.plain)
            .padding(.horizontal,15).frame(height:38).background(.ultraThickMaterial,in:Capsule())
            .overlay(Capsule().stroke(.primary.opacity(0.1))).padding(3)
    }
}
