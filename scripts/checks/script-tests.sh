#!/bin/bash
# The documentation check and the tests of the scripts that no other job runs. Standard library only,
# seconds. ci.yml runs it on every PR into dev and gate.yml on dev, so the two cannot drift apart.
set -euo pipefail
cd "$(dirname "$0")/../.."

python3 scripts/checks/test_check_docs.py
python3 scripts/checks/check-docs.py
for suite in scripts/windows/test_{affected,gen_tokens,string_parity,lint_visual_values,gen_parity_boards}.py \
             scripts/perf/test_profile_{app,trace}.py; do
    python3 "$suite"
done
python3 scripts/test_publish_release.py
# Only these classes: the rest of the file needs `cryptography` and runs with the Windows builds.
python3 scripts/test_windows_release.py DevChannel StableFiles
