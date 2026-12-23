#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/BubblePointer.XXXXXX")"
xcrun swiftc -O -warnings-as-errors -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path "${BUBBLE_TEST_CACHE:-$scratch/Modules}" \
  Sources/{Language,Model,Recorder,VoiceEnhancer,AudioMixer,PointerEffects,Compositor}.swift \
  Tests/PointerMovieTest.swift -o "$scratch/PointerMovieTest"
"$scratch/PointerMovieTest" "$scratch"
