#!/bin/bash
# Package the Attention macOS app into a signed (ad-hoc) DMG.
#
# Usage: bash Scripts/package.sh [version]
#   version  Optional version label baked into the DMG name. Defaults to
#            `git describe --tags --always`, falling back to "dev".
#
# The app is built WITHOUT code signing (CODE_SIGNING_ALLOWED=NO) so Xcode
# does not inject com.apple.security.get-task-allow, then re-signed ad-hoc
# with Hardened Runtime and the project entitlements.

set -euo pipefail

# cd to the repository root (this script lives in Scripts/).
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

# Resolve version label.
VERSION="${1:-}"
if [[ -z "$VERSION" ]]; then
  VERSION=$(git describe --tags --always 2>/dev/null || echo "dev")
fi

BUILD_DIR="$ROOT/build"
DERIVED_DATA="$BUILD_DIR/DerivedData"
APP="$DERIVED_DATA/Build/Products/Release/Attention.app"
ENTITLEMENTS="$ROOT/Attention.entitlements"
DMG="$BUILD_DIR/Attention-${VERSION}.dmg"

echo "==> Version: $VERSION"
echo "==> Repository root: $ROOT"

# a. Regenerate the Xcode project from project.yml.
echo "==> [1/6] Generating Xcode project (xcodegen)"
xcodegen generate

# b. Build without code signing so Xcode does not auto-inject get-task-allow.
echo "==> [2/6] Building Attention (Release, no code signing)"
xcodebuild build \
  -scheme Attention \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO

if [[ ! -d "$APP" ]]; then
  echo "ERROR: built app not found at $APP" >&2
  exit 1
fi

# c. Bake the release version into Info.plist. Must happen BEFORE signing (the
#    plist is covered by the signature). Only clean semver tags override the
#    repo defaults; ad-hoc "dev" / git-describe labels keep 1.0.
echo "==> [3/6] Writing version into Info.plist"
if [[ "$VERSION" =~ ^v?([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
  PLIST_VERSION="${VERSION#v}"
  BUILD_NUMBER=$(git rev-list --count HEAD)
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $PLIST_VERSION" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
  echo "    CFBundleShortVersionString=$PLIST_VERSION CFBundleVersion=$BUILD_NUMBER"
else
  echo "    version '$VERSION' is not a clean semver tag — keeping Info.plist defaults"
fi

# d. Ad-hoc re-sign with Hardened Runtime + entitlements.
echo "==> [4/6] Ad-hoc re-signing with Hardened Runtime"
codesign --force --sign - --options runtime --entitlements "$ENTITLEMENTS" "$APP"

# e. Verify signature and entitlements.
echo "==> [5/6] Verifying signature and entitlements"
codesign --verify --strict "$APP"
echo "    codesign --verify --strict: OK"

ENT_OUTPUT=$(codesign -d --entitlements :- "$APP" 2>/dev/null || true)

if ! echo "$ENT_OUTPUT" | grep -q "com.apple.security.device.camera"; then
  echo "ERROR: entitlements missing com.apple.security.device.camera" >&2
  echo "$ENT_OUTPUT" >&2
  exit 1
fi

if echo "$ENT_OUTPUT" | grep -q "get-task-allow"; then
  echo "ERROR: entitlements contain com.apple.security.get-task-allow (must be absent)" >&2
  echo "$ENT_OUTPUT" >&2
  exit 1
fi

echo "    entitlements: camera present, get-task-allow absent: OK"

# f. Assemble the DMG with the app and an /Applications symlink.
echo "==> [6/6] Creating DMG"
STAGING=$(mktemp -d -t attention-dmg)
trap 'rm -rf "$STAGING"' EXIT

ditto "$APP" "$STAGING/Attention.app"
ln -s /Applications "$STAGING/Applications"

rm -f "$DMG"
hdiutil create -format UDZO -volname Attention -srcfolder "$STAGING" -ov "$DMG"

echo
echo "==> Done."
echo "==> DMG: $DMG"
