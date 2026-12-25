#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
xcodebuild -project Beepbar.xcodeproj -target Beepbar -configuration Release build CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/x.log | tail -5
bash scripts/check-warnings.sh /tmp/x.log
bash scripts/check-executor-checks.sh build/Release/Beepbar.app/Contents/MacOS/Beepbar
