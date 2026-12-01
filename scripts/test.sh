#!/bin/bash
# Builds and runs the MailFilenameFix test suite.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

swiftc -module-cache-path "$BUILD_DIR/mc" -o "$BUILD_DIR/fixer_test" \
    "$REPO_ROOT/Core/MIMEScanner.swift" \
    "$REPO_ROOT/Core/EncodedWord.swift" \
    "$REPO_ROOT/Core/MojibakeRepair.swift" \
    "$REPO_ROOT/Core/HeaderFixer.swift" \
    "$REPO_ROOT/Core/BodyCharsetFixer.swift" \
    "$REPO_ROOT/Core/TNEFParser.swift" \
    "$REPO_ROOT/Core/FilenameFixer.swift" \
    "$REPO_ROOT/Core/MessageInspector.swift" \
    "$REPO_ROOT/tests/main.swift"
"$BUILD_DIR/fixer_test"
