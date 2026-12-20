#!/bin/bash
# Opt-in: installs a pre-push hook that runs `scripts/ci-local.sh fast` before every push.
# Skip it once with `git push --no-verify`. Remove it with `scripts/install-git-hooks.sh --remove`.
# It only touches pre-push: the merge/pull hook that runs scripts/verify.sh is left as it is.
set -euo pipefail
cd "$(dirname "$0")/.."

hook="$(git rev-parse --git-path hooks)/pre-push"
marker="# beepbar-ci-local"

if [[ "${1:-}" == --remove ]]; then
    if [[ -f "$hook" ]] && grep -q "$marker" "$hook"; then rm "$hook"; echo "Removed $hook"; else echo "No BeepBar pre-push hook installed."; fi
    exit 0
fi
if [[ -f "$hook" ]] && ! grep -q "$marker" "$hook"; then
    echo "$hook already exists and is not ours; add 'bash scripts/ci-local.sh fast' to it by hand." >&2
    exit 1
fi
mkdir -p "$(dirname "$hook")"
cat > "$hook" <<HOOK
#!/bin/bash
$marker
exec bash "\$(git rev-parse --show-toplevel)/scripts/ci-local.sh" fast
HOOK
chmod +x "$hook"
echo "Installed $hook (runs scripts/ci-local.sh fast on every push; --no-verify skips it)."
