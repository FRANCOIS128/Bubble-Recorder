#!/bin/bash
# Run from Terminal on macOS. No camera, microphone or display capture.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/BubbleTests.XXXXXX")"
compile() {
    xcrun swiftc -O -target arm64-apple-macosx14.0 -module-cache-path "$scratch/Modules" "$@"
}
echo "Test results in $scratch"
compile Sources/{Language,Model,Scenes,Bubble}.swift Tests/Geometry/main.swift -o "$scratch/geometry"
"$scratch/geometry"
compile Sources/{Language,VoiceEnhancer,AudioMixer}.swift Tests/AudioTest.swift -o "$scratch/audio"
"$scratch/audio" 300
compile -DMOVIE_TEST Sources/{Language,Model,Recorder,VoiceEnhancer,AudioMixer,PointerEffects,Compositor}.swift Tests/{AudioTest,MovieTest}.swift -o "$scratch/record"
compile Tests/Inspect.swift -o "$scratch/inspect"
compile Tests/Recovery.swift -o "$scratch/recovery"
"$scratch/record" 5 "$scratch/short"
"$scratch/inspect" "$scratch/short/"*.mp4
"$scratch/recovery" "$scratch/recovery-check" "$scratch/record"
if [[ "${1:-}" == --long ]]; then
    "$scratch/record" 301 "$scratch/long"
    "$scratch/inspect" "$scratch/long/"*.mp4
fi
