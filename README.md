# Bubble Recorder

A native macOS recorder for presentations and live demos. Capture one display while moving between full-screen slides and a browser, with a draggable circular camera overlay and a teleprompter visible to the presenter.

**Apple silicon · macOS 14+ · Swift · SwiftUI · AppKit**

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

The project uses macOS frameworks only. A local build is ad hoc signed. macOS may ask you to grant screen, camera and microphone access again after rebuilding. Voice tracking also requires Speech Recognition permission and an available on-device English (US) model.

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

## Privacy

Scripts and their history are saved as JSON in your private user folder at `~/Library/Application Support/Bubble Recorder/Scripts/`, without additional app-level encryption. Media processing is local. No account or server is required. Muting the microphone in the movie leaves voice tracking active. Pause the script to stop recognition. Choose a local folder outside cloud sync if you want recordings to stay only on the Mac.

## Tests

Run these commands from a macOS desktop session with Xcode installed.

```sh
bash Tools/test.sh
bash Tools/release-test.sh
bash Tools/review-test.sh
bash Tools/prompter-test.sh
```

The standard tests use generated inputs. The optional `bash Tools/prompter-test.sh --display` regression samples a dedicated test window through WindowServer. The separate `bash Tools/verify-hidden.sh --record-test-display` test **records the real primary display** for about eight seconds under a test backdrop. Close sensitive content and notifications first. It expects the installed app in `~/Applications`, or an explicit app path as its second argument.
