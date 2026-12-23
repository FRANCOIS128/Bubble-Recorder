#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
xcrun swiftc -O -DMOVIE_TEST -target arm64-apple-macosx14.0 -module-cache-path /private/tmp/bubble-modules Sources/{Language,Model,Recorder,VoiceEnhancer,AudioMixer,PointerEffects,Compositor}.swift Tests/{AudioTest,MovieTest}.swift -o /private/tmp/BubbleTest
