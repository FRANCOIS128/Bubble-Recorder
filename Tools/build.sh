#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
derived="${1:-$PWD/.build}"
installed="$HOME/Applications/Bubble Recorder.app"
# A public certificate fingerprint is a local setting, never part of the project.
pin="$HOME/Library/Application Support/Bubble Recorder/Signing/identity.sha1"
identity=""
if [[ -e "$pin" ]]; then
    identity=$(cat "$pin")
    if [[ ! "$identity" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "Invalid Bubble Recorder signing preference. No build was made." >&2
        exit 1
    fi
    if ! /usr/bin/security find-identity -p codesigning | /usr/bin/awk -v id="$identity" '
        toupper($2) == toupper(id) { found = 1 }
        END { exit !found }'; then
        echo "The configured signing identity is missing. Restore it before building an update." >&2
        exit 1
    fi
fi

# Do not silently go back to temporary signing on a machine with a signed install.
persistent=false
if [[ -d "$installed" ]]; then
    /usr/bin/codesign --verify --deep --strict "$installed"
    details=$(/usr/bin/codesign -dv "$installed" 2>&1)
    if ! grep -q '^Signature=adhoc$' <<< "$details"; then
        persistent=true
        if [[ -z "$identity" ]]; then
            echo "Already installed with a persistent identity. Configure the matching signer first." >&2
            exit 1
        fi
    fi
fi

xcodebuild -project 'Bubble Recorder.xcodeproj' -scheme 'Bubble Recorder' -configuration Release -derivedDataPath "$derived" -destination 'platform=macOS,arch=arm64' build
app="$derived/Build/Products/Release/Bubble Recorder.app"
if [[ -n "$identity" ]]; then
    /usr/bin/codesign --force --sign "$identity" --timestamp=none "$app"
    /usr/bin/codesign --verify --strict -R="identifier \"studio.local.BubbleRecorder\" and certificate leaf = H\"$identity\"" "$app"
    reference="$app"
    if $persistent; then reference="$installed"; fi
    bash Tools/verify-identity.sh "$reference" "$app"
else
    echo "Ad hoc development build. Permissions may not survive an update." >&2
fi
/usr/bin/codesign --verify --deep --strict --verbose=2 "$app"
printf '%s\n' "$app"
