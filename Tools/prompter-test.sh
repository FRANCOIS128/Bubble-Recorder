#!/bin/bash
# Runs local checks using a sample script, without any media capture or speech permission.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/BubblePrompt.XXXXXX")"
echo "$scratch"
build_prompt_test() {
    local name="$1"
    shift
    xcrun swiftc -O -parse-as-library -target arm64-apple-macosx14.0 -module-cache-path "${BUBBLE_TEST_CACHE:-$scratch/Modules}" Sources/Language.swift "$@" "Tests/$name.swift" -o "$scratch/$name"
}
build_prompt_test PrompterPlaybackTest Sources/{Model,VoiceTracking,PromptPolicy,ScriptText,PromptPanel,Teleprompter}.swift
"$scratch/PrompterPlaybackTest"
build_prompt_test PrompterPolicyTest Sources/PromptPolicy.swift
"$scratch/PrompterPolicyTest"
build_prompt_test VoiceTest Sources/VoiceTracking.swift
"$scratch/VoiceTest"
build_prompt_test ScriptLibraryTest Sources/ScriptLibrary.swift
"$scratch/ScriptLibraryTest"
build_prompt_test ScriptTest Sources/ScriptText.swift
"$scratch/ScriptTest"
build_prompt_test PromptPanelTest Sources/PromptPanel.swift
"$scratch/PromptPanelTest" "$scratch/Panel.png"
build_prompt_test CheckHidden
"$scratch/CheckHidden" --self-test
build_prompt_test PromptStage
build_prompt_test PromptContrastTest Sources/{Model,VoiceTracking,PromptPolicy,ScriptText,PromptPanel,Teleprompter}.swift
"$scratch/PromptContrastTest" "$scratch/Contrast.png"
build_prompt_test PromptSpacesTest Sources/PromptPanel.swift
if [[ "${1:-}" == --spaces ]]; then "$scratch/PromptSpacesTest"; fi
build_prompt_test PromptScrollTest Sources/{Model,VoiceTracking,PromptPolicy,ScriptText,PromptPanel,Teleprompter}.swift
"$scratch/PromptScrollTest"
# On opt-in, capture just a synthetic window through WindowServer. Bitmap rendering
# alone misses the display-only gradient regression on macOS 26.
if [[ "${1:-}" == --display ]]; then
    build_prompt_test PromptDisplayTest Sources/{ScriptText,PromptPanel}.swift
    mkdir "$scratch/WindowTest"
    "$scratch/PromptDisplayTest" "$scratch/WindowTest"
fi
