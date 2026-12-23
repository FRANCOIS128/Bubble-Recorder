#!/bin/bash
# Optional first argument: path to a local public test portrait.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/BubbleEyes.XXXXXX")"
xcrun swiftc -O -warnings-as-errors -parse-as-library -target arm64-apple-macosx14.0 \
    -module-cache-path "${BUBBLE_TEST_CACHE:-$scratch/Modules}" \
    Sources/{EyeContact,PortraitBlur}.swift Tests/EyeContactTest.swift -o "$scratch/EyeContactTest"
"$scratch/EyeContactTest" "$@"
