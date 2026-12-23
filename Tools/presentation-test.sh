#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/BubblePresentation.XXXXXX)"
xcrun swiftc -O -warnings-as-errors -parse-as-library -target arm64-apple-macosx14.0 \
    -module-cache-path "$scratch/Modules" Sources/{Language,PresentationSync}.swift \
    Tests/PresentationSyncTest.swift -o "$scratch/routes"
"$scratch/routes"
