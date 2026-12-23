# Bubble Recorder

A native macOS recorder for presentations and live demos. Capture one display while moving between full-screen slides and a browser, with a draggable circular camera overlay and a teleprompter visible to the presenter.

**Apple silicon · macOS 14+ · Swift · SwiftUI · AppKit**

## Presentation mode · 演示模式（2.0.0）

**Teleprompter → Slide template → New from template** creates a separate draft. Give each heading its own line. Leave out headings for continuous scrolling.

```text
[Slide 1 – Introduction]
Good morning everyone. Today I'll present our project.

[Slide 2 – Methodology]
Our approach consists of three stages.

[Demo]
Let me show you how it works.

[Slide 3 – Results]
The chart shows how much faster the new method is.
```

- **Follow PowerPoint & browser** reads the slide number during a Microsoft PowerPoint slide show. Open PowerPoint before showing the script and allow macOS Automation when prompted. Entering a supported browser such as Safari, Chrome, Edge or Firefox selects a Demo section based on the foreground app alone. Returning to the same slide restores your reading position. Each section stops at its end. Use manual navigation for other presentation apps or when Automation is unavailable.
- **Target Duration** enables a private countdown, pace hint and suggested words per minute. Estimates use your current position in the script and the recording clock, including retakes. A manual jump changes the estimate. Going over time never stops the recording.
- **Scenes** on the preview switches layouts. Drag or resize the camera and use the ellipsis to save a layout. Enable **Match PPT and Demo script pages** to change layouts with the script. A manually hidden camera stays hidden when pages change.
- **Effects → Eye contact** applies a small, adjustable local correction to the eye regions in the preview and movie. It starts off. Use a front-facing camera in good light. Closed eyes, steep angles or unreliable landmarks can cause correction to be skipped. Check the result before a full take.

在 **提词器 → 分页模板 → 用模板新建** 中创建独立讲稿。每个标题单独一行，正文放在下面。打开 PowerPoint 后点击 **显示提词器**，按 macOS 提示允许自动化。放映时按页码切换讲稿，切到常用浏览器时进入 Demo，返回原页可接着读。分段读完会停在本页，普通讲稿仍可连续滚动。未授权或使用其他演示软件时，可用下方快捷键手动切页。

设置 **目标时长** 后，提词器会根据进度和剩余时间给出语速建议，超时会继续录制。在预览的 **场景** 中可保存布局，也可开启 **随 PPT 和 Demo 讲稿切换场景**。手动隐藏摄像头后，自动切页不会重新显示它。**效果 → 眼神矫正** 默认关闭，在本机微调双眼区域。建议先试录，侧脸、闭眼或识别不稳定时可能跳过矫正。

## Effects, editing and English captions · 1.4.0

Before recording, open **Effects**. All four switches start off. They are saved on this Mac.

- **Zoom on click** eases into a 1.25–2× crop around left and right clicks in other apps on the selected display. **Click rings** can be enabled independently. Both are composited into the recording before the camera layer. No clicks or cursor trail are saved separately.
- **Enhance voice** reduces steady noise, softens room tails and adjusts microphone levels. With system audio recording enabled, the mixer also uses the playback signal to reduce speaker bleed. Use headphones for difficult rooms.
- **Blur camera background** uses Vision segmentation on the Mac. The preview and recording share the processed frame. The original image may appear when segmentation fails. Do not rely on this effect to conceal sensitive material.

After recording, choose **Edit** or **Captions** in the preview. The folder button or **⌘O** also opens previous MP4 recordings.

1. Drag the blue handles or use the arrow keys and **Set start** / **Set end**. **Keep selection** trims both ends. **Remove selection** cuts a mistake from the middle. Repeat, undo or reset as needed. The preview reflects applied edits. **Save a Copy** writes a new MP4. Editing uses a 30 fps timeline for Bubble Recorder movies.
2. Generate captions after editing so timestamps follow the final cut. **Generate Captions** uses the saved audio mix and on-device English (US) recognition. Select a timestamp to check a frame, edit the text, or clear a line to omit it. Export an SRT sidecar or burn the words into a new MP4. Both are saved beside the source without replacing it. Recognition requires macOS permission and an available local model. There is no cloud fallback.

录制前打开 **效果**，可分别开启点击自动放大、点击圆环、人声增强和摄像头背景虚化。放大只作用于成片中的屏幕，摄像头保持原尺寸。录制系统声音时，人声增强会额外减弱外放回声。虚化识别失败时可能显示原背景。

录完在预览页点 **剪辑**，拖动蓝色手柄，选择 **仅保留选区** 去掉首尾，或 **移除选区** 删除中间片段。可多次操作，检查后点 **另存副本**。在剪好的视频上打开 **英文字幕**，生成后可逐句校对、导出 SRT 或嵌入新的 MP4。已有的录制视频可用 **⌘O** 打开。

## Interface language · 界面语言（1.3.0）

Choose the globe in the top right of the recorder, or **Language** in the app or menu bar menu. Choose **Follow System** (default), **简体中文**, or **English**. Changes take effect immediately and persist on this Mac. Active scripts, playback position, and recording settings are preserved.

点击主窗口右上角的地球图标，或从应用菜单、菜单栏录制图标中打开 **语言**。可选 **跟随系统**（默认）、**简体中文** 或 **English**。切换立即生效，下次启动会保留选择。讲稿内容和朗读进度不变。

The language setting applies to Bubble Recorder’s interface. Voice Tracking still follows spoken English (US). System dialogs, hardware names and OS errors may use the macOS language.

此设置只切换界面语言。语音跟读仍识别美式英语，系统弹窗、设备名称和系统错误可能使用 macOS 的语言。

## Presentation tools

- **Retake.** Press ⌃⌥R to pause and rewind 5 seconds. Set a 5, 10 or 15 second interval in Recording settings, or choose a different interval in the menu bar. The timer and word position rewind together. Repeat to rewind further. Undo restores all cuts since the last pause. Return the slides to the right place, then press ⇧⌘P to resume. Stopping joins the remaining audio and video into one MP4. The complete source stays in **Original Takes** next to the edited movie. Submit only the edited MP4.
- **Voice tracking.** Pause, repeat a sentence or skip ahead. Distinctive phrases can bring the highlight back to the right passage. Ambiguous or misheard phrases can still require a manual scroll.
- **Scripts.** Name and switch drafts, recover up to 20 earlier versions per script in History, and reopen the most recent draft in Teleprompter. Edits autosave locally. Show Prompter applies them to the overlay.
- **Recording check.** Open the checklist before recording. Start verifies permissions, display frames, selected inputs, destination and disk space. Low signal, a muted microphone or low estimated space prompt a choice. The estimate accounts for keeping an unedited take.
- **Pointer avoidance.** During recording the bubble moves to a nearby safe corner when the pointer lingers over it. Hold Option as you approach to move or resize it by hand. Turn it off in Camera Bubble. Your saved position is preserved.

## Recording

- Choose a display, camera and microphone. Record at 30 fps using the original aspect ratio, with a 1080p preset or the display’s native resolution.
- Move, resize, mirror or hide the circular camera during a take. The recorder composites the camera onto each output frame.
- Pause, resume and stop from the menu bar or global shortcuts. Optional countdown and time reminders help pace a presentation.
- Export H.264 MP4 with AAC audio when enabled. System audio is optional. Files default to `~/Desktop/Bubble Recordings`.

## Teleprompter

Paste a script or import TXT, Markdown or a PDF with selectable text. Choose timed scrolling or on-device English voice tracking. Drag the panel to move it, drag its edges to resize, and hold Option while scrolling to adjust opacity.

ScreenCaptureKit excludes the recorder’s own windows, including the script and controls. Close other copies of your script and silence notifications before presenting. Third-party screen sharing and external displays can still show what you see.

## Build and run

Open **Bubble Recorder.xcodeproj** in Xcode, select the **Bubble Recorder** scheme and **My Mac**, then press **⌘R**. The release build can also be created with the following commands from the repository root.

```sh
bash Tools/build.sh
open ".build/Build/Products/Release/Bubble Recorder.app"
```

The project uses macOS frameworks only. Voice tracking and automatic captions require Speech Recognition permission and an available on-device English (US) model.

### Keeping permissions between local builds

The default Xcode project signs for local development. Its ad hoc signatures can change identity at each build. For repeat installs, use a persistent signing identity and keep the same bundle identifier. A one-time change of identity may require fresh consent. macOS controls all permissions.

On a Mac with a dedicated local code-signing identity already in Keychain, you can pin its 40-character certificate SHA-1 fingerprint in `~/Library/Application Support/Bubble Recorder/Signing/identity.sha1`. This file contains only the certificate selector. Keep the private key in Keychain. Use `bash Tools/build.sh` for every local update. The script signs the Release product for this Mac and checks its designated requirement against a certificate-signed copy in `~/Applications`. A missing configured identity or an incompatible update fails the build. Direct Xcode runs do not use this local setting.

To compare two signed versions separately, run `bash Tools/verify-identity.sh "/path/to/old.app" "/path/to/new.app"`. This checks code identity in both directions without reading or changing any privacy grants. See [Apple TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements). Local signing does not provide Developer ID distribution or notarization.

## Quick start · 快速上手

1. 在 **显示器（Display）** 选择演示所在的显示器，选择摄像头和麦克风，确认预览和音量条正常。
2. 点 **提词器（Teleprompter）**，粘贴或导入英文讲稿。选择 **自动滚动** 或 **语音跟读**，再点 **显示提词器**。讲稿自动保存在本机，可在 **讲稿库** 切换、**历史版本** 恢复。
3. 点 **开始录制（Start Recording）**。用 **Control + ← / →** 切换全屏应用。停止后可预览成片或在 Finder 中显示。
4. 讲错时按 **⌃⌥R** 暂停并回退，调整幻灯片后按 **⇧⌘P** 继续。误按可在恢复前点 **撤销（Undo）**。重录后的原片留在 **Original Takes**，请提交上一级目录的成片。
5. 建议先试录一段。隐形提词只适用于 Bubble Recorder 自己导出的成片，其他应用的通知或讲稿窗口可能被录入。

| Shortcut | Action |
| --- | --- |
| ⇧⌘R | Start or stop recording |
| ⇧⌘P | Pause or resume recording |
| ⌃⌥R | Pause and rewind for a retake |
| ⇧⌘B | Show or hide the camera |
| ⇧⌘M | Mute or unmute the recorded microphone |
| ⇧⌘T | Show or hide the script |
| ⇧⌘L | Play or pause the script |
| ⌃⌥1 / 2 / 3 / 4 | PPT / Demo / Introduction / Screen only |
| ⌃⌥J / K / D | Previous script page / Next script page / Demo |

## Privacy

Scripts and their history are saved as JSON in your private user folder at `~/Library/Application Support/Bubble Recorder/Scripts/`, without additional app-level encryption. Media processing is local. No account or server is required. Muting the microphone in the movie leaves voice tracking active. Pause the script to stop recognition. Choose a local folder outside cloud sync if you want recordings to stay only on the Mac.

## Tests

Run these commands from a macOS desktop session with Xcode installed.

```sh
bash Tools/test.sh
bash Tools/release-test.sh
bash Tools/review-test.sh
bash Tools/pointer-movie-test.sh
bash Tools/voice-enhancer-test.sh
bash Tools/portrait-test.sh
bash Tools/caption-test.sh
bash Tools/prompter-test.sh
bash Tools/slide-test.sh
bash Tools/presentation-test.sh
bash Tools/scene-test.sh
bash Tools/eye-contact-test.sh
```

The standard tests use generated inputs. For an optional Vision check, pass a local frontal portrait to `bash Tools/eye-contact-test.sh` as the first argument. The optional `bash Tools/prompter-test.sh --display` regression samples a dedicated test window through WindowServer. The separate `bash Tools/verify-hidden.sh --record-test-display` test **records the real primary display** for about eight seconds under a test backdrop. Close sensitive content and notifications first. It expects the installed app in `~/Applications`, or an explicit app path as its second argument.
