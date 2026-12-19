#!/bin/zsh
# Builds and runs tests/rules/main.swift with Island's code: every file in Sources except main.swift
# (the lines that start the app), then the tests. Nothing is installed and Island isn't touched.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mktemp -d -t island-rules)
trap 'rm -rf "$OUT"' EXIT
[[ -f Sources/main.swift ]] || { echo "Sources/main.swift is missing"; exit 1; }
cp tests/rules/main.swift "$OUT/main.swift"
swiftc -swift-version 5 -target arm64-apple-macos26.0 ${(@)$(print -l Sources/*.swift | grep -v '/main.swift$')} "$OUT/main.swift" -o "$OUT/rules" 2>&1 | grep -E "error" || true
"$OUT/rules"
