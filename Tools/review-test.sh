#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/BubbleReview.XXXXXX")"
echo "$scratch"
cat Sources/Studio.swift Tests/ReviewLifecycle.swift > "$scratch/Studio.swift"
xcrun swiftc -O -whole-module-optimization -target arm64-apple-macosx14.0 -module-cache-path "${BUBBLE_TEST_CACHE:-$scratch/Modules}" Sources/{Language,LanguageMenu,Model,RecordingPlan,RetakeExporter,ScriptLibrary,Recorder,VoiceEnhancer,AudioMixer,PointerEffects,Compositor,EyeContact,PortraitBlur,EditPlan,MovieEditor,Captions,CaptionPanel,PresentationSync,PresentationViews,Views,Inputs,Scenes,Bubble,Shortcuts,PromptPolicy,VoiceTracking,ScriptText,PromptPanel,Teleprompter,PromptEditor}.swift "$scratch/Studio.swift" Tests/{ReviewPanels,ReviewTest}.swift -o "$scratch/ReviewTest"
if [[ "${1:-}" == --build-only ]]; then exit 0; fi
prior="$(defaults read ReviewTest output 2>/dev/null || true)"
"$scratch/ReviewTest" --ui-check "$scratch/Movies" -output "$scratch/Override" -autoZoom YES -voiceEnhancement YES -backgroundBlur YES -clickRings YES
after="$(defaults read ReviewTest output 2>/dev/null || true)"
if [[ "$prior" != "$after" ]]; then
    echo "FAIL command-line output override persisted after exit"
    exit 1
fi
echo "PASS no persistent change to output folder"
