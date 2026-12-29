#!/bin/bash
set -euo pipefail
script=$(cd "$(dirname "$0")" && pwd)/check-test-waits.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
git init -q
git config user.email test@example.com
git config user.name Test
mkdir -p Tests scripts/checks
cp "$script" scripts/checks/
printf 'let value = 1\n' > Tests/example.swift
: > scripts/checks/test-waits-allowlist.txt
git add .
git commit -qm baseline
base=$(git rev-parse HEAD)
bash scripts/checks/check-test-waits.sh
bash scripts/checks/check-test-waits.sh --base "$base"
printf 'Task.sleep\n' >> Tests/example.swift
printf 'Tests/example.swift:1\n' > scripts/checks/test-waits-allowlist.txt
bash scripts/checks/check-test-waits.sh
if bash scripts/checks/check-test-waits.sh --base "$base"; then exit 1; fi
bash scripts/checks/check-test-waits.sh --update
if bash scripts/checks/check-test-waits.sh --base "$base"; then exit 1; fi
git add Tests/example.swift
git commit -qm wait
base=$(git rev-parse HEAD)
bash scripts/checks/check-test-waits.sh --base "$base"
rm Tests/example.swift
bash scripts/checks/check-test-waits.sh --base "$base"
if bash scripts/checks/check-test-waits.sh --base deadbeef; then exit 1; fi
printf 'Task.sleep\n' > 'Tests/other test.swift'
if bash scripts/checks/check-test-waits.sh; then exit 1; fi
bash scripts/checks/check-test-waits.sh --update
git add Tests scripts/checks/test-waits-allowlist.txt
git commit -qm 'space in filename'
base=$(git rev-parse HEAD)
bash scripts/checks/check-test-waits.sh --base "$base"
# A moved file keeps its old path's baseline: no new wait passes, one new wait fails.
mkdir Tests/Area
printf 'let a = 1\nlet b = 2\nlet c = 3\nTask.sleep\n' > Tests/moved.swift
printf 'Tests/moved.swift:1\n' >> scripts/checks/test-waits-allowlist.txt
git add Tests scripts/checks/test-waits-allowlist.txt
git commit -qm 'file to move'
base=$(git rev-parse HEAD)
git mv Tests/moved.swift Tests/Area/moved.swift
bash scripts/checks/check-test-waits.sh --update
bash scripts/checks/check-test-waits.sh --base "$base"
printf 'Task.sleep\n' >> Tests/Area/moved.swift
bash scripts/checks/check-test-waits.sh --update
if bash scripts/checks/check-test-waits.sh --base "$base"; then exit 1; fi
echo 'All wait guard tests passed.'
