import SwiftUI
import AVKit

private let red = Color(red:0.89,green:0.135,blue:0.205)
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
    let level: Float
    var body: some View {
        HStack(spacing:2) {
            ForEach(0..<16,id:\.self) { i in
                let lit = Float(i)/16 < level
                Capsule().fill(lit ? (i > 13 ? Color.orange : Color.green) : Color.secondary.opacity(0.22))
                    .frame(width:3,height:9)
            }
        }.accessibilityLabel("Microphone level").accessibilityValue("\(Int(level*100)) percent")
    }
}

struct MainView: View {
    @ObservedObject var studio: Studio
    @ObservedObject var keys: Shortcuts
    @State private var editingBubble = false
    @State private var shortcuts = false
    @State private var options = false
    @State private var goal = false
    private var s: Studio { studio }
    var body: some View {
        VStack(spacing:0) {
            if s.phase == .review, let file = s.file {
                Review(studio:s,url:file)
            } else {
                header
                HStack(spacing:22) {
                    cameraColumn.frame(width:218)
                    deviceColumn.frame(maxWidth:.infinity)
                }.padding(.horizontal,22).padding(.bottom,20)
                Divider()
                footer.padding(.horizontal,22).padding(.vertical,17)
                    .background(.primary.opacity(0.022))
            }
        }
        .frame(width:612)
        .background(.regularMaterial)
        .alert("Bubble Recorder",isPresented:Binding(get:{s.issue != nil},set:{ if !$0 { s.issue = nil } })) {
            if let permission = s.permission {
                Button("Open System Settings") { permission.settings(); s.permission = nil }
            }
            Button("OK",role:.cancel) { s.permission = nil }
        } message: { Text(s.issue ?? "") }
    }

    private var header: some View {
        HStack(spacing:14) {
            Text("Bubble Recorder").font(.system(size:19,weight:.semibold)).tracking(-0.45)
            Spacer()
            PromptButton(studio:s,prompt:s.prompt)
            Button { shortcuts.toggle() } label: {
                Image(systemName:keys.problem == nil ? "keyboard" : "exclamationmark.triangle")
                    .foregroundStyle(keys.problem == nil ? Color.secondary : .orange)
            }.help("Global shortcuts").popover(isPresented:$shortcuts) { ShortcutSettings(keys:keys) }
            Button { options.toggle() } label: { Image(systemName:"slider.horizontal.3") }
                .help("Recording settings")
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
                        Label("Hidden",systemImage:"eye.slash").fontWeight(.medium)
                            .padding(8).background(.black.opacity(0.6),in:Capsule())
                    }
                } else {
                    Circle().fill(.white.opacity(0.045)).frame(width:158,height:158)
                        .overlay(Circle().stroke(.white.opacity(0.19),lineWidth:1))
                    VStack(spacing:12) {
                        Image(systemName:s.wantsCamera ? "person.crop.circle" : "video.slash")
                            .font(.system(size:40,weight:.light)).foregroundStyle(.white.opacity(0.66))
                        if s.wantsCamera && !s.cameraGranted {
                            Button("Enable Camera") { Task { await s.request(.camera) } }
                                .buttonStyle(.plain).font(.system(size:12,weight:.medium))
                                .padding(.horizontal,12).padding(.vertical,6)
                                .background(.white.opacity(0.15),in:Capsule())
                        } else {
                            Text(!s.wantsCamera ? "Camera off" : s.cameras.isEmpty ? "No camera" : "Connecting…")
                                .font(.caption).foregroundStyle(.white.opacity(0.77))
                        }
                    }
                }
                VStack {
                    HStack {
                        Circle().fill(s.cameraReady && s.style.visible ? Color.green : .white.opacity(0.4))
                            .frame(width:6,height:6)
                        Text("PREVIEW").font(.system(size:10,weight:.semibold)).tracking(1.1)
                            .foregroundStyle(.white.opacity(0.7))
                        Spacer()
                        Button { s.action(2) } label: {
                            Image(systemName:s.style.visible ? "eye" : "eye.slash").frame(width:24,height:18)
                        }.disabled(!s.wantsCamera).help("Show or hide the floating camera")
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
                            }.help(["Top left","Top right","Bottom left","Bottom right"][i])
                        }
                    }
                }.buttonStyle(.plain).padding(13)
            }.frame(height:246).foregroundStyle(.white)
            Button { editingBubble.toggle() } label: {
                HStack(spacing:7) {
                    Image(systemName:"circle.dotted")
                    Text("Camera Bubble").fontWeight(.medium)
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
            row("display","Display") {
                Picker("Display",selection:$studio.display) {
                    ForEach(s.screens,id:\.displayID) { screen in
                        Text(screen.localizedName).tag(screen.displayID)
                    }
                }.labelsHidden().frame(maxWidth:192)
            }
            Divider()
            row("video","Camera") {
                Picker("Camera",selection:$studio.camera) {
                    if s.camera.isEmpty { Text("Default camera").tag("") }
                    ForEach(s.cameras,id:\.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    Divider(); Text("Off").tag("off")
                }.labelsHidden().frame(maxWidth:192)
            }
            Divider()
            row("mic","Microphone") {
                Picker("Microphone",selection:$studio.mic) {
                    if s.mic.isEmpty { Text("Default input").tag("") }
                    ForEach(s.mics,id:\.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    Divider(); Text("Off").tag("off")
                }.labelsHidden().frame(maxWidth:192)
            }
            HStack {
                if s.wantsMic && !s.micGranted {
                    Button("Enable Microphone") { Task { await s.request(.microphone) } }.buttonStyle(.link)
                } else {
                    Button { s.action(3) } label: {
                        Label(s.muted ? "Unmute" : "Mute",systemImage:s.muted ? "mic.slash.fill" : "mic")
                    }.buttonStyle(.plain).disabled(!s.wantsMic)
                }
                Spacer()
                MicMeter(level:s.muted ? 0 : s.level)
            }.font(.caption).foregroundStyle(.secondary).padding(.leading,28).padding(.bottom,12)
            Divider()
            row("speaker.wave.2","System Audio") {
                Toggle("Record system audio",isOn:$studio.system).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            Divider()
            row("rectangle.inset.filled","Quality") {
                Picker("Quality",selection:$studio.native) {
                    Text("1080p").tag(false)
                    Text("Original").tag(true)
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
                Button(s.phase == .paused ? "Resume" : "Pause") { s.pause() }
            } else {
                Button { s.countdown.toggle() } label: {
                    Label("3 sec",systemImage:"timer").foregroundStyle(s.countdown ? Color.primary : .secondary)
                        .strikethrough(!s.countdown)
                }.buttonStyle(.plain).help("Three-second countdown").disabled(!s.canChange)
                Divider().frame(height:16)
                Button { goal.toggle() } label: {
                    Label(s.target == 0 ? "No target" : durationText(s.target),systemImage:"flag")
                        .monospacedDigit()
                }.buttonStyle(.plain).help("Target duration").disabled(!s.canChange)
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
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Text("Camera Bubble").font(.headline)
            HStack {
                ForEach([120,176,240],id:\.self) { size in
                    Button { studio.style.diameter = CGFloat(size) } label: {
                        Text(size == 120 ? "Small" : size == 176 ? "Medium" : "Large").frame(maxWidth:.infinity)
                    }.buttonStyle(.bordered).tint(studio.style.diameter == CGFloat(size) ? .accentColor : nil)
                }
            }
            HStack {
                Slider(value:$studio.style.diameter,in:80...400,step:1)
                Text("\(Int(studio.style.diameter)) pt").monospacedDigit().frame(width:48)
            }
            Divider()
            HStack {
                ColorPicker("Border",selection:Binding(get:{Color(nsColor:studio.style.color)},
                    set:{studio.style.color = NSColor($0)}),supportsOpacity:false)
                Slider(value:$studio.style.border,in:0...12,step:0.5)
                Text(String(format:"%.1f",studio.style.border)).monospacedDigit().frame(width:30)
            }
            Toggle("Mirror horizontally",isOn:$studio.style.mirror)
            Toggle("Shadow",isOn:$studio.style.shadow)
            Toggle("Show floating camera",isOn:$studio.style.visible)
            Text("Drag to move. Scroll to resize. Hold Option when releasing to skip corner snapping.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.frame(width:276).padding(18)
    }
}

private struct GoalPicker: View {
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Target Duration").font(.headline)
            HStack {
                ForEach([0,300,600,900],id:\.self) { time in
                    Button(time == 0 ? "Off" : "\(time/60) min") { studio.target = time }
                }
            }
            Stepper("Target   " + durationText(studio.target), value:$studio.target,in:0...359940,step:10)
                .monospacedDigit()
            Text("A quiet reminder appears at 30 and 10 seconds left. Recording continues past the target.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.frame(width:262).padding(18)
    }
}

private struct Settings: View {
    @ObservedObject var studio: Studio
    let close: () -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Text("Recording").font(.headline)
            Toggle("Include pointer",isOn:$studio.cursor).disabled(!studio.canChange)
            Toggle("3-second countdown",isOn:$studio.countdown).disabled(!studio.canChange)
            Toggle("Show floating controls",isOn:$studio.showHUD)
            Divider()
            Text("Save to").font(.headline)
            Text(studio.output.path(percentEncoded:false)).lineLimit(2).truncationMode(.middle)
                .foregroundStyle(.secondary).font(.caption)
            HStack {
                Button("Choose Folder…") { close(); studio.chooseFolder() }
                Button("Recover Video…") { close(); studio.recover() }
            }.disabled(!studio.canChange)
            Divider()
            HStack {
                Image(systemName:studio.screenGranted ? "checkmark.circle.fill" : "display")
                Text("Screen Recording")
                Spacer()
                Button(studio.screenGranted ? "Settings" : "Allow…") {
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
private struct MoviePreview: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

private struct Review: View {
    @ObservedObject var studio: Studio
    let url: URL
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)
                Text("Recording saved").font(.headline)
                Spacer()
                Text(url.lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
            }
            MoviePreview(player:studio.video).frame(height:302).clipShape(RoundedRectangle(cornerRadius:10))
            HStack {
                Button("Open Video") { studio.video?.pause(); NSWorkspace.shared.open(url) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Spacer()
                Button("New Recording") { studio.setup() }.buttonStyle(.borderedProminent)
            }
        }.padding(20)
    }
}

struct HUDView: View {
    @ObservedObject var studio: Studio
    var body: some View {
        HStack(spacing:12) {
            Circle().fill(studio.phase == .paused ? .orange : Color.red).frame(width:8,height:8)
            Text(studio.reminder.isEmpty ? studio.timeText : studio.reminder)
                .monospacedDigit().fontWeight(.medium).foregroundStyle(studio.reminder.isEmpty ? Color.primary : .orange)
            if studio.wantsMic {
                Button { studio.action(3) } label: { Image(systemName:studio.muted ? "mic.slash.fill" : "mic.fill") }
                    .help("Mute / Unmute")
            }
            Button { studio.pause() } label: { Image(systemName:studio.phase == .paused ? "play.fill" : "pause.fill") }
                .help("Pause / Resume")
            Button { studio.stop() } label: { Image(systemName:"stop.fill").foregroundStyle(.red) }.help("Stop recording")
        }.font(.system(size:13)).buttonStyle(.plain)
            .padding(.horizontal,15).frame(height:38).background(.ultraThickMaterial,in:Capsule())
            .overlay(Capsule().stroke(.primary.opacity(0.1))).padding(3)
    }
}
