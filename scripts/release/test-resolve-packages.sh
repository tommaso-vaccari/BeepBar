#!/bin/bash
# resolve-packages.sh against a fake xcodebuild that fails a set number of times (#984).
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/xcodebuild" <<'FAKE'
#!/bin/bash
echo call >> "$CALLS"
(( $(wc -l < "$CALLS") > FAILURES ))
FAKE
chmod +x "$tmp/xcodebuild"
# expect <failures> <exit status> <calls>
expect() {
    : > "$tmp/calls"
    status=0
    PATH="$tmp:$PATH" CALLS="$tmp/calls" FAILURES=$1 RESOLVE_RETRY_DELAY=0 \
        bash scripts/release/resolve-packages.sh "$tmp/packages" >/dev/null 2>&1 || status=$?
    [[ $status == "$2" && $(wc -l < "$tmp/calls") -eq $3 ]] ||
        { echo "resolve-packages: $1 failures gave status $status after $(wc -l < "$tmp/calls") calls" >&2; exit 1; }
}
expect 0 0 1
expect 2 0 3
expect 3 1 3
echo "resolve-packages: ok"
