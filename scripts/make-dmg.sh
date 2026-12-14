#!/bin/bash
# Package dist/Baton.app into dist/Baton-<version>.dmg, then notarize it.
#
#   NOTARY_PROFILE=baton scripts/make-dmg.sh
#
# One-time setup for NOTARY_PROFILE (stores an app-specific password in the keychain):
#   xcrun notarytool store-credentials baton --apple-id you@x.com --team-id TEAMID
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VERSION=$(cat "$ROOT/VERSION")
APP="$ROOT/dist/Baton.app"
DMG="$ROOT/dist/Baton-$VERSION.dmg"
[ -d "$APP" ] || { echo "Run scripts/build-app.sh first" >&2; exit 1; }

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Baton $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null

if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
fi
if [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "Notarizing (takes a few minutes)…"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature -v "$DMG"
else
  echo "Not notarized (set NOTARY_PROFILE). Other Macs will warn on first open."
fi
echo "Built $DMG"
