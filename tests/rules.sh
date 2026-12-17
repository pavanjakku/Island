#!/bin/zsh
# Builds and runs tests/rules/main.swift with Island's code: main.swift down to its "App start" line
# (everything but the lines that start the app), then the tests. Nothing is installed and Island
# isn't touched.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mktemp -d -t island-rules)
trap 'rm -rf "$OUT"' EXIT
grep -q '^// ── App start' main.swift || { echo "main.swift has no \"// ── App start\" line"; exit 1; }
{ sed '/^\/\/ ── App start/,$d' main.swift; echo '#sourceLocation(file: "tests/rules/main.swift", line: 1)'; cat tests/rules/main.swift; } > "$OUT/main.swift"
swiftc -swift-version 5 -target arm64-apple-macos26.0 "$OUT/main.swift" -o "$OUT/rules" 2>&1 | grep -E "error" || true
"$OUT/rules"
