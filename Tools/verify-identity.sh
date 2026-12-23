#!/bin/bash
# Compare the code identities macOS can use to recognize Bubble Recorder.
set -euo pipefail
if [[ $# -ne 2 ]]; then
    echo "Usage: bash Tools/verify-identity.sh Previous.app Update.app" >&2
    exit 2
fi
for app in "$@"; do
    /usr/bin/codesign --verify --strict --deep "$app"
    bundle=$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
    [[ "$bundle" == "studio.local.BubbleRecorder" ]] || { echo "Unexpected Bundle ID." >&2; exit 1; }
done
requirement() {
    /usr/bin/codesign --display -r- "$1" 2>&1 | /usr/bin/sed -n -E 's/^(# )?designated => //p'
}
old=$(requirement "$1")
new=$(requirement "$2")
if [[ -z "$old" || -z "$new" || "$old" == *cdhash* || "$new" == *cdhash* ]]; then
    echo "Missing persistent signing identity. The current signature may not retain privacy permissions." >&2
    exit 1
fi
/usr/bin/codesign --verify --strict -R="$old" "$2"
/usr/bin/codesign --verify --strict -R="$new" "$1"
echo "PASS Both builds satisfy each other's designated requirement."
