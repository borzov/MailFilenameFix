#!/bin/bash
# Builds and runs the MailFilenameFix test suite.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -module-cache-path "$BUILD_DIR/mc" -o "$BUILD_DIR/fixer_test" \
    "$REPO_ROOT/Extension/MIMEScanner.swift" \
    "$REPO_ROOT/Extension/EncodedWord.swift" \
    "$REPO_ROOT/Extension/MojibakeRepair.swift" \
    "$REPO_ROOT/Extension/HeaderFixer.swift" \
    "$REPO_ROOT/Extension/BodyCharsetFixer.swift" \
    "$REPO_ROOT/Extension/TNEFParser.swift" \
    "$REPO_ROOT/Extension/FilenameFixer.swift" \
    "$REPO_ROOT/tests/main.swift"
"$BUILD_DIR/fixer_test"
