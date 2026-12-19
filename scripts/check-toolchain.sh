#!/bin/bash
# The one allowlist of macOS SDKs the project builds with. The GitHub runner (`xcode-27`) has the
# 27.0 SDK; local machines updated to Xcode 27.2 or 27.3 must still pass the same gate. Any other
# SDK fails, so a toolchain change is a deliberate edit here. Used by CI and scripts/verify.sh.
set -euo pipefail

xcodebuild -version
sdk=$(xcrun --sdk macosx --show-sdk-version)
case "$sdk" in
    27.0|27.2|27.3) ;;
    *) echo "Unsupported macOS SDK $sdk" >&2; exit 1 ;;
esac
