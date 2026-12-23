#!/bin/bash
# Offline synthetic tests, with no capture session or permissions.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/BubblePortrait.XXXXXX")"
xcrun swiftc -O -warnings-as-errors -parse-as-library -target arm64-apple-macosx14.0 \
    -module-cache-path "${BUBBLE_TEST_CACHE:-$scratch/Modules}" \
    Sources/{EyeContact,PortraitBlur}.swift Tests/PortraitBlurTest.swift -o "$scratch/PortraitBlurTest"
"$scratch/PortraitBlurTest"
