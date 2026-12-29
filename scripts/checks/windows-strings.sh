#!/bin/bash
# The generated Windows read models, theme and strings are current, and the views use the theme. Python
# only, seconds. Run by the quick check of pull requests into dev (ci.yml) and by the full gate
# (windows-app.yml). No path filter: any Swift source can hold a text, and the table went stale twice
# (#894, #940) while this ran only after the merge.
set -uo pipefail
cd "$(dirname "$0")/../.."
status=0
python3 scripts/windows/gen-read-models.py --check || {
    echo '::error::Windows read models are stale: run `python3 scripts/windows/gen-read-models.py` and commit the result.'
    status=1
}
python3 scripts/windows/gen-tokens.py --check || {
    echo '::error::Windows theme is stale. From the repository root run `python3 scripts/windows/gen-tokens.py` and commit windows/app/BeepBar.App/Theme.'
    status=1
}
python3 scripts/windows/string-parity.py --check || {
    echo '::error::Windows strings are out of date. From the repository root run `python3 scripts/windows/string-parity.py` and commit windows/app/BeepBar.App/Strings. The log lists what that command does not fix.'
    status=1
}
python3 scripts/windows/lint-visual-values.py || status=1
exit $status
