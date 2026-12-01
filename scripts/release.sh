#!/bin/bash
# Builds a distributable release: bumps the version, runs the tests, builds
# the app, signs it with Developer ID Application (when available), packages
# it into dist/ and updates the Homebrew cask.
# Publishing (git push, gh release create) is left to the operator — the
# exact commands are printed at the end.
#
# Usage:
#   scripts/release.sh 1.2.0
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CASK="$REPO_ROOT/Casks/mail-filename-fix.rb"
APP_NAME="Mail Filename Fix.app"
SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application: Maksim Borzov (4C524G83X7)}"

VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
    echo "Usage: scripts/release.sh <version>  (e.g. 1.2.3)" >&2
    exit 1
}

cd "$REPO_ROOT"

echo "==> Bumping version to $VERSION"
sed -i '' -e "s/CFBundleShortVersionString: .*/CFBundleShortVersionString: $VERSION/" \
          -e "s/CFBundleVersion: .*/CFBundleVersion: $VERSION/" project.yml

echo "==> Running tests"
scripts/test.sh

echo "==> Building Release"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT
xcodegen generate --quiet
xcodebuild -project MailFilenameFix.xcodeproj -scheme MailFilenameFix \
    -configuration Release -derivedDataPath "$BUILD_DIR" -quiet build
APP="$BUILD_DIR/Build/Products/Release/$APP_NAME"
APPEX="$APP/Contents/PlugIns/FilenameFixExtension.appex"
[[ -x "$APP/Contents/Resources/resign.sh" || -f "$APP/Contents/Resources/resign.sh" ]] \
    || { echo "resign.sh missing from the built bundle" >&2; exit 1; }

if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "$SIGN_IDENTITY"; then
    echo "==> Signing with: $SIGN_IDENTITY"
    codesign --force --options runtime --timestamp \
        --sign "$SIGN_IDENTITY" \
        --entitlements "$REPO_ROOT/Extension/Extension.entitlements" \
        "$APPEX"
    codesign --force --options runtime --timestamp \
        --sign "$SIGN_IDENTITY" \
        --entitlements "$REPO_ROOT/App/App.entitlements" \
        "$APP"
    codesign --verify --deep --strict --verbose=2 "$APP"
else
    echo "WARNING: Signing identity '$SIGN_IDENTITY' not found in keychain; keeping Xcode build signature." >&2
fi

echo "==> Packaging"
mkdir -p dist
ZIP="dist/MailFilenameFix-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
SHA256=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)

echo "==> Updating cask (version $VERSION, sha256 $SHA256)"
sed -i '' -e "s/^  version \".*\"/  version \"$VERSION\"/" \
          -e "s/^  sha256 \".*\"/  sha256 \"$SHA256\"/" "$CASK"

cat <<EOF

Release $VERSION is ready: $ZIP

To publish:
  git add project.yml App/Info.plist Extension/Info.plist Casks && git commit -m "chore: release v$VERSION" && git push origin master
  gh release create v$VERSION "$ZIP" --title "v$VERSION" --notes-file dist/release-notes.md
EOF
