#!/bin/bash
# Builds a Universal (arm64 + x86_64) release signed with Developer ID
# Application: bumps the version, runs tests, builds & signs the bundle,
# optionally notarizes it (when NOTARY_PROFILE is set), packages into dist/,
# and updates the Homebrew cask.
#
# Usage:
#   scripts/release.sh 1.2.0
#   NOTARY_PROFILE=my-profile scripts/release.sh 1.2.0
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CASK="$REPO_ROOT/Casks/mail-filename-fix.rb"
APP_NAME="Mail Filename Fix.app"
SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application: Maksim Borzov (4C524G83X7)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-notary-profile}"

VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
    echo "Usage: scripts/release.sh <version>  (e.g. 1.2.0)" >&2
    exit 1
}

cd "$REPO_ROOT"

security find-identity -v -p codesigning 2>/dev/null | grep -Fq "$SIGN_IDENTITY" || {
    echo "Error: Signing identity '$SIGN_IDENTITY' not found in keychain." >&2
    exit 1
}

echo "==> Bumping version to $VERSION"
sed -i '' -e "s/CFBundleShortVersionString: .*/CFBundleShortVersionString: $VERSION/" \
          -e "s/CFBundleVersion: .*/CFBundleVersion: $VERSION/" project.yml

echo "==> Running tests"
scripts/test.sh

echo "==> Building Release (Universal arm64 + x86_64)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT
xcodegen generate --quiet
xcodebuild -project MailFilenameFix.xcodeproj -scheme MailFilenameFix \
    -configuration Release -derivedDataPath "$BUILD_DIR" \
    ONLY_ACTIVE_ARCH=NO -quiet build
APP="$BUILD_DIR/Build/Products/Release/$APP_NAME"
APPEX="$APP/Contents/PlugIns/FilenameFixExtension.appex"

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

echo "==> Packaging"
mkdir -p dist
ZIP="dist/MailFilenameFix-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "==> Notarizing with profile: $NOTARY_PROFILE"
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"
    rm -f "$ZIP"
    ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
fi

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
