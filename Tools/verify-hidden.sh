#!/bin/bash
# Explicit opt-in only. This captures the REAL primary display through the installed
# app, under a temporary opaque test stage. System alerts may appear above it.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" != "--record-test-display" ]]; then
  echo 'To record 8 seconds of the primary display, close sensitive content and run bash Tools/verify-hidden.sh --record-test-display'
  exit 2
fi
app="${2:-$HOME/Applications/Bubble Recorder.app}"
test -d "$app"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/BubbleProof.XXXXXX")"
echo "Local test directory $scratch"
for helper in PromptStage CheckHidden; do
  xcrun swiftc -parse-as-library -O -target arm64-apple-macosx14.0 -module-cache-path "${BUBBLE_TEST_CACHE:-$scratch/Modules}" "Tests/$helper.swift" -o "$scratch/$helper"
done
"$scratch/CheckHidden" --self-test
open -n -W --stdout "$scratch/status.log" --stderr "$scratch/status.err" "$app" --args --verify-prompt status
grep -q 'Capture permission true' "$scratch/status.log" || { echo 'Enable Screen Recording for Bubble Recorder first.'; exit 1; }
"$scratch/PromptStage" "$scratch" > "$scratch/stage.log" 2>&1 &
stage=$!
trap 'touch "$scratch/stop"' EXIT
for ((i=0; i<70; i++)); do
  [[ -s "$scratch/stage.txt" ]] && break
  sleep 0.1
done
test -s "$scratch/stage.txt"
open -n -W --stdout "$scratch/check.log" --stderr "$scratch/check.err" "$app" --args --verify-prompt "$scratch"
touch "$scratch/stop"
wait "$stage"
cat "$scratch/check.log"
grep -q 'PASS overlay on active Space' "$scratch/check.log"
"$scratch/CheckHidden" "$scratch"/Recording*.mp4 "$scratch/Proof.png" | tee "$scratch/decode.log"
