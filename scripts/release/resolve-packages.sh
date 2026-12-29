#!/bin/bash
# Fetches the Xcode project's packages before the Release build, up to three times: Sparkle is a binary download
# from GitHub, and one refused connection failed the release build of 4.1.1 (#984). Only this step is retried: it
# compiles nothing, so a compile error still fails once, in the build that follows.
# Usage: resolve-packages.sh <cloned packages dir>; the build must pass the same -clonedSourcePackagesDirPath.
set -euo pipefail
delay=${RESOLVE_RETRY_DELAY:-20}
for attempt in 1 2 3; do
    if xcodebuild -resolvePackageDependencies -project Beepbar.xcodeproj -clonedSourcePackagesDirPath "$1"; then exit 0; fi
    [[ $attempt == 3 ]] || { echo "Package download failed (attempt $attempt of 3), retrying in ${delay}s" >&2; sleep "$delay"; }
done
echo "Package download failed three times" >&2
exit 1
