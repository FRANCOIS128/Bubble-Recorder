#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/BubblePanel.XXXXXX")"
cat Sources/Bubble.swift Tests/Panel.swift > "$scratch/main.swift"
xcrun swiftc -target arm64-apple-macosx14.0 -module-cache-path "$scratch/Modules" Sources/{Language,Model,Scenes}.swift "$scratch/main.swift" -o "$scratch/BubblePanelTest"
"$scratch/BubblePanelTest"
