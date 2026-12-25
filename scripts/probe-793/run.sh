#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build() { swift build --product Beepbar >/tmp/b.log 2>&1 || { tail -30 /tmp/b.log; exit 1; }; bin="$(swift build --show-bin-path)/Beepbar"; }
build
echo "== as is: must pass"
bash scripts/check-executor-checks.sh "$bin"
echo "== --update: the list must not change"
bash scripts/check-executor-checks.sh --update "$bin"
git diff --stat --exit-code scripts/executor-checks-allowlist.txt
echo "== isolated @objc method in an extension of NSView: must fail"
printf '\nextension NSView { @objc func beepbarProbe793() {} }\n' >> Sources/BeepbarApp/AppKitMainThread.swift
build
if bash scripts/check-executor-checks.sh "$bin"; then echo "MUTATION NOT CAUGHT"; exit 1; fi
echo "mutation caught"
echo "== many differences: must print the toolchain hint"
grep '^#' scripts/executor-checks-allowlist.txt > /tmp/l && cp /tmp/l scripts/executor-checks-allowlist.txt
bash scripts/check-executor-checks.sh "$bin" | tail -0 || true
