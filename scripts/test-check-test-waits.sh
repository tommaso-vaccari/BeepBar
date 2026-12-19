#!/bin/bash
set -euo pipefail
script=$(cd "$(dirname "$0")" && pwd)/check-test-waits.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
git init -q
git config user.email test@example.com
git config user.name Test
mkdir Tests scripts
cp "$script" scripts/
printf 'let value = 1\n' > Tests/example.swift
: > scripts/test-waits-allowlist.txt
git add .
git commit -qm baseline
base=$(git rev-parse HEAD)
bash scripts/check-test-waits.sh
bash scripts/check-test-waits.sh --base "$base"
printf 'Task.sleep\n' >> Tests/example.swift
printf 'Tests/example.swift:1\n' > scripts/test-waits-allowlist.txt
bash scripts/check-test-waits.sh
if bash scripts/check-test-waits.sh --base "$base"; then exit 1; fi
bash scripts/check-test-waits.sh --update
if bash scripts/check-test-waits.sh --base "$base"; then exit 1; fi
git add Tests/example.swift
git commit -qm wait
base=$(git rev-parse HEAD)
bash scripts/check-test-waits.sh --base "$base"
rm Tests/example.swift
bash scripts/check-test-waits.sh --base "$base"
if bash scripts/check-test-waits.sh --base deadbeef; then exit 1; fi
printf 'Task.sleep\n' > 'Tests/other test.swift'
if bash scripts/check-test-waits.sh; then exit 1; fi
bash scripts/check-test-waits.sh --update
git add Tests scripts/test-waits-allowlist.txt
git commit -qm 'space in filename'
base=$(git rev-parse HEAD)
bash scripts/check-test-waits.sh --base "$base"
echo 'All wait guard tests passed.'
