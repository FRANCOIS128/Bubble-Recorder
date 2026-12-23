#!/bin/bash
# Synthetic microphone and system audio only.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/BubbleVoice.XXXXXX")"
xcrun swiftc -O -warnings-as-errors -target "$(uname -m)-apple-macosx14.0" -module-cache-path "${BUBBLE_TEST_CACHE:-$scratch/Modules}" \
  Sources/{Language,VoiceEnhancer,AudioMixer}.swift Tests/VoiceEnhancerTest.swift -o "$scratch/VoiceTest"
"$scratch/VoiceTest"
