#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
git fetch -q origin 35305f2d751e5c3c74d0bac79bede10e636adc8b
git -c user.name=ci -c user.email=ci@invalid merge -q --no-edit -X ours FETCH_HEAD
check() { swift build --product Beepbar >/tmp/b.log 2>&1 || { tail -30 /tmp/b.log; exit 1; }; bash scripts/check-executor-checks.sh "$(swift build --show-bin-path)/Beepbar"; }
echo "== merged with #797: must pass"
check
swift test --filter 'ExecutorCheckGuardTests' 2>&1 | grep -E "✘|Test run" || true
echo "== new isolated override: must fail"
python3 - <<'PY'
p='Sources/BeepbarApp/ShellAuraDrawing.swift'
s=open(p).read(); a='final class ShellAuraLayersView: NSView {\n'; assert s.count(a)==1
open(p,'w').write(s.replace(a,a+'    override func viewDidHide() { super.viewDidHide() }\n'))
PY
if check; then echo "MUTATION NOT CAUGHT"; exit 1; fi
echo "mutation caught"
