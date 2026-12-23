#!/bin/bash
# A nonactivating panel with generated pixels, no hardware or display capture.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/BubbleScenes.XXXXXX")"
# Exercise the file-private drag handlers without expanding the production API.
cat Sources/Bubble.swift Tests/SceneTest.swift > "$scratch/SceneMain.swift"
xcrun swiftc -O -parse-as-library -warnings-as-errors -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path "${BUBBLE_TEST_CACHE:-$scratch/Modules}" \
  Sources/{Language,Model,Scenes,PointerEffects,Compositor,Recorder,VoiceEnhancer,AudioMixer}.swift \
  "$scratch/SceneMain.swift" -o "$scratch/Scenes"
"$scratch/Scenes" "$scratch"
