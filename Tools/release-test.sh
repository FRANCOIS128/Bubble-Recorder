#!/bin/bash
# Synthetic only. Run in a logged-in macOS desktop session.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/BubbleReleaseTests.XXXXXX")"
echo "Test results in $scratch"
compile() {
    xcrun swiftc -O -warnings-as-errors -target arm64-apple-macosx14.0 -module-cache-path "${BUBBLE_TEST_CACHE:-$scratch/Modules}" "$@"
}
compile Sources/{Language,LanguageMenu,RecordingPlan,PromptPolicy}.swift Tests/LanguageTest.swift -o "$scratch/language"
"$scratch/language"
compile Sources/{Language,RecordingPlan}.swift Tests/ReleaseTest.swift -o "$scratch/check"
"$scratch/check"
compile Sources/{Language,Model,Scenes,Bubble,PointerEffects,Compositor}.swift Tests/BubbleAvoidanceTest.swift -o "$scratch/avoid"
"$scratch/avoid"
compile -DMOVIE_TEST Sources/{Language,Model,RecordingPlan,VoiceEnhancer,AudioMixer,PointerEffects,Compositor,Recorder,RetakeExporter}.swift Tests/{AudioTest,RetakeTest}.swift -o "$scratch/retake"
"$scratch/retake" "$scratch/Movies"
compile Sources/{Language,Model,EditPlan}.swift Tests/EditTest.swift -o "$scratch/edit"
"$scratch/edit" "$scratch/Movies/Original Takes/"*unedited.mp4
compile Sources/PointerEffects.swift Tests/PointerTest.swift -o "$scratch/pointer"
"$scratch/pointer"
