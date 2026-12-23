import SwiftUI
import AVKit

/// The handles and playhead share the edited timeline. The end boundary
/// is exclusive, so dragging it previews the last frame inside the selection.
private struct CutBar: View {
    let length: Int
    let selection: Range<Int>
    let playhead: Int
    let seek: (Int) -> Void
    let mark: (Bool,Int) -> Void
    @State private var dragging: Part?
    @State private var anchor: CGFloat = 0
    private enum Part { case start, end, playhead }

    var body: some View {
        GeometryReader { bounds in
            let scale = (bounds.size.width-28) / CGFloat(max(1,length))
            let a = CGFloat(selection.lowerBound)*scale + 14
            let b = CGFloat(selection.upperBound)*scale + 14
            ZStack(alignment:.leading) {
                RoundedRectangle(cornerRadius:6).fill(.quaternary).frame(height:32)
                    .padding(.horizontal,14)
                Rectangle().fill(Color.accentColor.opacity(0.22))
                    .frame(width:max(1,b-a),height:32).offset(x:a)
                HStack(spacing:0) {
                    ForEach(0..<41,id:\.self) { i in
                        Rectangle().fill(.secondary.opacity(0.5)).frame(width:1,height:i % 5 == 0 ? 15 : 6)
                        if i != 40 { Spacer(minLength:0) }
                    }
                }.padding(.horizontal,14)
                handle.offset(x:a-13)
                handle.offset(x:b)
                Capsule().fill(Color.primary).frame(width:2,height:46)
                    .offset(x:14 + CGFloat(playhead)*scale - 1)
            }.frame(width:bounds.size.width,height:48).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { gesture in
                let x = gesture.startLocation.x
                let part = dragging ?? (x >= a-16 && x <= a+2 ? .start :
                                        x >= b-2 && x <= b+16 ? .end : .playhead)
                if dragging == nil { anchor = part == .start ? a : b; dragging = part }
                let position = part == .playhead ? gesture.location.x : anchor + gesture.location.x - x
                let index = Int(((position-14)/scale).rounded())
                switch part {
                case .playhead: seek(index)
                case .start: mark(true,index)
                case .end: mark(false,index)
                }
            }.onEnded { _ in dragging = nil })
        }.frame(height:48)
    }
    private var handle: some View {
        RoundedRectangle(cornerRadius:4).fill(Color.accentColor).frame(width:13,height:36)
            .overlay(Capsule().fill(Color.white).frame(width:2,height:15))
    }
}

struct MovieEditor: View {
    let source: URL
    let onExport: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var language = LanguageSettings.shared
    private final class Playback: ObservableObject { let player = AVPlayer() }
    @StateObject private var playback = Playback()
    private var player: AVPlayer { playback.player }
    @State private var plans = [EditPlan]()
    @State private var lower = 0
    @State private var upper = 1
    @State private var head = 0
    @State private var seekID: UUID?
    @State private var work: Task<Void,Never>?
    @State private var progress: Double?
    @State private var issue: String?
    private var count: Int { plans.last?.count ?? 1 }
    private var modified: Bool { plans.count > 1 }
    private var partial: Bool { lower > 0 || upper < count }
    private var busy: Bool { work != nil }

    var body: some View {
        VStack(spacing:12) {
            HStack {
                Label(L("Edit recording","剪辑视频"),systemImage:"scissors").font(.title3.bold())
                Spacer()
                Button(L("Undo","撤销")) { replace(Array(plans.dropLast()),at:head) }
                    .keyboardShortcut("z").disabled(!modified || busy)
                Button(L("Reset","恢复原片")) { replace(Array(plans.prefix(1)),at:0) }
                    .disabled(!modified || busy)
            }
            ZStack {
                Color.black
                if plans.isEmpty {
                    if issue == nil { ProgressView().controlSize(.small) }
                } else {
                    MoviePreview(player:player)
                }
            }.frame(width:620,height:300).clipShape(RoundedRectangle(cornerRadius:9))
            VStack(spacing:8) {
                HStack {
                    Button(L("Set start","设为起点")) { mark(true,head) }
                        .disabled(head >= upper)
                    Text(stamp(lower))
                    Spacer()
                    Button { seek(head-1) } label: { Image(systemName:"backward.frame.fill") }
                        .accessibilityLabel(L("Previous frame","上一帧")).keyboardShortcut(.leftArrow,modifiers:[]).disabled(head <= 0)
                    Text(stamp(head) + " / " + stamp(count)).fontWeight(.medium)
                    Button { seek(head+1) } label: { Image(systemName:"forward.frame.fill") }
                        .accessibilityLabel(L("Next frame","下一帧")).keyboardShortcut(.rightArrow,modifiers:[]).disabled(head >= count-1)
                    Spacer()
                    Text(stamp(upper))
                    Button(L("Set end","设为终点")) { mark(false,head+1) }.disabled(head < lower)
                }.font(.callout.monospacedDigit()).controlSize(.small)
                CutBar(length:count,selection:lower..<upper,playhead:head,seek:seek,mark:mark)
                HStack {
                    Text(L("Selection","选区") + "  " + stamp(upper-lower))
                        .monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Keep selection","仅保留选区")) { apply(true) }.disabled(!partial)
                    Button(L("Remove selection","移除选区")) { apply(false) }.disabled(!partial)
                }
            }.disabled(busy || plans.isEmpty)
            Divider()
            HStack {
                if let progress {
                    ProgressView(value:progress).frame(width:180)
                    Text("\(Int(progress*100))%").monospacedDigit()
                    Spacer()
                    Button(L("Cancel export","取消导出")) { work?.cancel() }
                } else {
                    Text(partial ? L("Keep or remove the selection before saving.", "保存前，请选择保留或移除选区。") :
                        modified ? L("Previewing edits. Your original is safe.", "正在预览剪辑结果，原片将保留。") :
                        L("Drag the blue handles to select a section.", "拖动蓝色手柄选择片段。"))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Close","关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(L("Save a Copy","另存副本")) { save() }
                        .buttonStyle(.borderedProminent).disabled(!modified || busy || partial)
                }
            }
        }.padding(20).frame(width:660)
        .background(Color(nsColor:.windowBackgroundColor))
        .task { await Task.yield(); replace([],at:0) }
        .onDisappear { player.pause(); work?.cancel() }
        .interactiveDismissDisabled(busy)
        .onReceive(Timer.publish(every:1/30,on:.main,in:.common).autoconnect()) { _ in
            guard !busy, seekID == nil else { return }
            let now = player.currentTime()
            if now.isNumeric {
                let frame = min(count-1,max(0,Int(CMTimeConvertScale(now,timescale:30,method:.roundTowardZero).value)))
                if frame != head { head = frame }
            }
        }
        .alert(L("Edit recording","剪辑视频"),isPresented:Binding(get:{issue != nil},set:{if !$0 {issue = nil}})) {
            Button(L("OK","好")) {}
        } message: { Text(issue ?? "") }
    }

    private func stamp(_ n: Int) -> String {
        let ms = Int((Double(n)*1000/30).rounded())
        return String(format:"%02d:%02d.%03d",ms/60000,(ms/1000)%60,ms%1000)
    }
    private func seek(_ n: Int) {
        player.pause()
        head = min(count-1,max(0,n))
        let token = UUID()
        seekID = token
        player.seek(to:EditPlan.time(head),toleranceBefore:.zero,toleranceAfter:.zero) { _ in
            Task { @MainActor in if seekID == token { seekID = nil } }
        }
    }
    private func mark(_ start: Bool, _ frame: Int) {
        if start { lower = min(upper-1,max(0,frame)); seek(lower) }
        else { upper = min(count,max(lower+1,frame)); seek(upper-1) }
    }
    private func apply(_ keep: Bool) {
        guard let next = plans.last?.applying(lower..<upper,keep:keep) else { return }
        replace(plans+[next],at:keep ? 0 : max(0,lower-15))
    }
    private func replace(_ history: [EditPlan], at index: Int) {
        player.pause()
        work = Task { @MainActor in
            defer { work = nil }
            do {
                var updated = history
                if updated.isEmpty { updated = [try await EditPlan.load(source)] }
                let item: AVPlayerItem
                if updated.count == 1 { item = AVPlayerItem(url:source) }
                else { item = AVPlayerItem(asset:try await updated.last!.composition(from:source)) }
                try Task.checkCancellation()
                plans = updated
                lower = 0
                upper = count
                player.replaceCurrentItem(with:item)
                seek(index)
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
    private func save() {
        guard let plan = plans.last, modified, !busy, !partial else { return }
        player.pause()
        progress = 0
        work = Task { @MainActor in
            defer { progress = nil; work = nil }
            do {
                let url = try await plan.export(from:source) { value in
                    if progress != nil { progress = value }
                }
                dismiss()
                onExport(url)
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}
