# Bubble Recorder

A native macOS recorder for presentations and live demos. Capture one display while moving between full-screen slides and a browser, with a draggable circular camera overlay and a teleprompter visible to the presenter.

**Apple silicon · macOS 14+ · Swift · SwiftUI · AppKit**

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

1. 在 **Display** 选择演示所在的显示器，选择摄像头和麦克风，确认预览和音量条正常。
2. 点 **Teleprompter**，粘贴或导入英文讲稿。选择 **Auto Scroll** 或 **Voice Tracking**，再点 **Show Prompter**。退出应用前请自行保存原稿。
3. 点 **Start Recording**。用 **Control + ← / →** 切换全屏应用。停止后可预览成片或在 Finder 中显示。
4. 建议先试录一段。隐形提词只适用于 Bubble Recorder 自己导出的成片，其他应用的通知或讲稿窗口可能被录入。

| Shortcut | Action |
| --- | --- |
| ⇧⌘R | Start or stop recording |
| ⇧⌘P | Pause or resume recording |
| ⇧⌘B | Show or hide the camera |
| ⇧⌘M | Mute or unmute the recorded microphone |
| ⇧⌘T | Show or hide the script |
| ⇧⌘L | Play or pause the script |

## Privacy

Media processing is local. No account or server is required. Muting the microphone in the movie leaves voice tracking active. Pause the script to stop recognition. Choose a local folder outside cloud sync if you want recordings to stay only on the Mac.

## Tests

Run these commands from a macOS desktop session with Xcode installed.

```sh
bash Tools/test.sh
bash Tools/review-test.sh
bash Tools/prompter-test.sh
```

The standard tests use generated inputs. The optional `bash Tools/prompter-test.sh --display` regression samples a dedicated test window through WindowServer. The separate `bash Tools/verify-hidden.sh --record-test-display` test **records the real primary display** for about eight seconds under a test backdrop. Close sensitive content and notifications first. It expects the installed app in `~/Applications`, or an explicit app path as its second argument.
