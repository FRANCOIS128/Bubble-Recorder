import SwiftUI

struct ScenePicker: View {
    @ObservedObject var studio: Studio
    @ObservedObject private var language = LanguageSettings.shared
    @State private var finished: String?
    @State private var revision = 0

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(L("Camera scenes","摄像头场景")).font(.headline)
                Spacer()
                Button(L("Exit scene","退出场景")) { studio.selectScene(nil); finished = nil }
                    .disabled(studio.bubble.scene == nil).controlSize(.small)
            }
            ForEach(CameraScene.allCases) { scene in
                HStack(spacing:10) {
                    Button {
                        studio.selectScene(scene)
                        finished = nil
                    } label: {
                        HStack(spacing:10) {
                            SceneIcon(scene:scene,revision:revision)
                            Text(scene.title).fontWeight(.medium)
                            if studio.bubble.scene == scene {
                                Image(systemName:"checkmark").font(.caption.bold()).foregroundStyle(Color.accentColor)
                            }
                            Spacer()
                            Text(studio.keys.label(7 + (CameraScene.allCases.firstIndex(of:scene) ?? 0)))
                                .font(.callout).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if scene != .screenOnly {
                        Menu {
                            Button(L("Save current layout here","将当前布局保存到此场景")) {
                                studio.bubble.saveScene(scene,current:studio.style)
                                revision += 1
                                finished = L("Saved · ","已保存 · ") + scene.title
                            }.disabled(!studio.style.visible || !studio.cameraReady)
                            Button(L("Restore default","恢复默认布局")) {
                                studio.bubble.resetScene(scene)
                                revision += 1
                                if studio.bubble.scene == scene { studio.selectScene(scene) }
                                finished = L("Restored · ","已恢复 · ") + scene.title
                            }
                        } label: { Image(systemName:"ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width:26)
                            .help(L("Save or reset this layout","保存或重置此布局"))
                    } else { Color.clear.frame(width:26,height:1) }
                }
            }
            Divider()
            Toggle(L("Match PPT and Demo script pages","随 PPT 和 Demo 讲稿切换场景"),isOn:$studio.sceneFollowsPage)
                .toggleStyle(.switch).controlSize(.small)
            Text(finished ?? L("Drag or resize the bubble, then use ••• to save a layout.",
                               "拖动或缩放悬浮摄像头，点 ••• 保存到指定场景。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.font(.body).foregroundStyle(Color.primary).padding(16).frame(width:300)
    }
}

private struct SceneIcon: View {
    let scene: CameraScene
    let revision: Int
    var body: some View {
        let layout = scene.layout(in:.standard)
        let diameter = min(17,max(5,layout.diameter/17))
        let corner = layout.corner
        let x = corner.map { $0 % 2 == 0 ? 0.0 : 1.0 } ?? layout.position.x
        let y = corner.map { $0 < 2 ? 0.0 : 1.0 } ?? (1-layout.position.y)
        ZStack(alignment:.topLeading) {
            RoundedRectangle(cornerRadius:5).fill(.quaternary)
            if layout.visible {
                Circle().fill(Color.accentColor).frame(width:diameter,height:diameter)
                    .offset(x:3+x*(38-diameter),y:3+y*(22-diameter))
            }
        }.frame(width:44,height:28).accessibilityHidden(true)
    }
}

struct SlideOptions: View {
    let pages: [ScriptPage]
    let target: Int
    @Binding var linked: Bool
    @Binding var initial: Int?
    let template: () -> Void
    @ObservedObject private var language = LanguageSettings.shared
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(L("Script pages","分页提词")).font(.headline)
                Spacer()
                Button(L("New from template","用模板新建"),action:template).controlSize(.small)
            }
            Toggle(L("Follow PowerPoint & browser","跟随 PowerPoint 和浏览器"),isOn:$linked)
                .toggleStyle(.switch).controlSize(.small)
            Text(L("Use [Slide 1 – Title] or [Demo] on a line of its own. PowerPoint sync needs Automation access. Browser switching uses the active app only.",
                   "将 [Slide 1 – 标题] 或 [Demo] 单独写一行。自动读页码需要“自动化”权限。切换浏览器时只判断当前应用。"))
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
            if !pages.isEmpty {
                Divider()
                Text(L("Start at","从此页开始")).font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    VStack(spacing:3) {
                        ForEach(pages.indices,id:\.self) { index in
                            let page = pages[index]
                            Button {
                                initial = initial == index ? nil : index
                            } label: {
                                HStack {
                                    Image(systemName:page.isDemo ? "globe" : "rectangle.on.rectangle").frame(width:20)
                                    Text(page.title.isEmpty ? L("Opening","开场") : page.title).lineLimit(1)
                                    Spacer()
                                    Text(L("\(page.wordRange.count) words","\(page.wordRange.count) 词")).foregroundStyle(.secondary)
                                    Image(systemName:"checkmark").opacity(initial == index ? 1 : 0)
                                }.padding(6).contentShape(Rectangle())
                            }.buttonStyle(.plain).background(Color.accentColor.opacity(initial == index ? 0.12 : 0),in:RoundedRectangle(cornerRadius:6))
                        }
                    }
                }.frame(height:min(170,CGFloat(pages.count)*34))
            }
            Divider()
            Label(target > 0 ? L("Goal \(durationText(target)) · Live pacing in the prompter",
                                 "目标 \(durationText(target)) · 提词器内显示实时语速建议") :
                    L("Set a recording goal to see pace cues.","设置目标时长即可显示实时语速建议。"),systemImage:"timer")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(16).frame(width:334)
    }
}
