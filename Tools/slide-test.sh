#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/BubbleSlide.XXXXXX")"
echo "$scratch"
xcrun swiftc -warnings-as-errors -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "${BUBBLE_TEST_CACHE:-$scratch/Modules}" \
    Sources/{Language,Model,VoiceTracking,PromptPolicy,ScriptText,PromptPanel,Teleprompter}.swift \
    Tests/SlideTest.swift -o "$scratch/SlideTest"
"$scratch/SlideTest" "$scratch"
