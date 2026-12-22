#!/bin/bash
# Fork CI: generate the Xcode project with a pinned XcodeGen release (Homebrew builds it from
# source on Intel, which takes longer than the app itself).
set -euo pipefail
VERSION=2.49.1
SHA=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
T=$(mktemp -d)
curl -fsSL --retry 3 -o "$T/xcodegen.zip" "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip"
echo "$SHA  $T/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$T/xcodegen.zip" -d "$T"
cd "$(dirname "$0")/.."
"$T/xcodegen/bin/xcodegen" generate "$@"
