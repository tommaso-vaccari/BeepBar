#!/bin/bash
# Every check that needs no build: documentation, script tests, test waits, the Windows read models, theme and
# strings. Seconds, on macOS, Linux or Git Bash. Run it before a push: a pull request into dev runs no CI, and
# the full gate runs this same script (gate.yml). The signing tests need `cryptography`
# (`pip install cryptography==46.0.1`); without it they are reported as skipped.
set -euo pipefail
cd "$(dirname "$0")/../.."
# On Windows `python3` is often only the Store's placeholder, and Python is `py`.
python3 -c '' 2>/dev/null || { python3() { py "$@"; }; export -f python3; }

python3 scripts/checks/test_check_docs.py
python3 scripts/checks/check-docs.py
for suite in scripts/windows/test_{affected,gen_tokens,string_parity,lint_visual_values,gen_parity_boards}.py \
             scripts/perf/test_profile_{app,trace}.py; do
    python3 "$suite"
done
python3 scripts/publish_release.py check-changelogs
python3 scripts/test_publish_release.py
python3 scripts/test_windows_release.py
python3 scripts/checks/test_ci_swift_inputs.py
bash scripts/checks/test-check-warnings.sh
bash scripts/checks/test-check-test-waits.sh
bash scripts/release/test-resolve-packages.sh
# Waits must not grow against the base, even if the allowlist is raised: the commit this branch left dev at,
# or the previous commit on dev itself.
base=$(git merge-base HEAD origin/dev 2>/dev/null) || base=
if [[ -z "$base" || "$base" == "$(git rev-parse HEAD)" ]]; then base=$(git rev-parse -q --verify HEAD^1) || base=; fi
bash scripts/checks/check-test-waits.sh ${base:+--base "$base"}
bash scripts/checks/windows-strings.sh
