#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
derived="${1:-$PWD/.build}"
xcodebuild -project 'Bubble Recorder.xcodeproj' -scheme 'Bubble Recorder' -configuration Release -derivedDataPath "$derived" -destination 'platform=macOS,arch=arm64' build
app="$derived/Build/Products/Release/Bubble Recorder.app"
codesign --verify --deep --strict --verbose=2 "$app"
printf '%s\n' "$app"
