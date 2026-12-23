#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/BubbleCaptionTests.XXXXXX")
xcrun swiftc -warnings-as-errors -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "${BUBBLE_TEST_CACHE:-$scratch/Modules}" \
    Sources/{Language,Model,Captions,CaptionPanel}.swift Tests/CaptionTest.swift -o "$scratch/CaptionTest"
"$scratch/CaptionTest" "$scratch" "$@"
