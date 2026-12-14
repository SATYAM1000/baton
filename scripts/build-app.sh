#!/bin/bash
# Build Baton.app (universal: Apple silicon + Intel) into dist/.
#
#   scripts/build-app.sh                 ad-hoc signed, for local use
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" scripts/build-app.sh
#                                        signed with hardened runtime, ready to notarize
#   SDK=/path/to/MacOSX.sdk              pick an SDK (default: xcrun's)
#   ARCHS="arm64"                        build one arch only (faster while developing)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VERSION=$(cat "$ROOT/VERSION")
BUILD=$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)
BUNDLE_ID="${BUNDLE_ID:-app.baton.Baton}"
ARCHS="${ARCHS:-arm64 x86_64}"
SDK="${SDK:-$(xcrun --sdk macosx --show-sdk-path)}"
OUT="$ROOT/dist"
APP="$OUT/Baton.app"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# The CLI's version must match the app's.
grep -q "^BATON_VERSION=\"$VERSION\"$" "$ROOT/bin/baton" || {
  echo "bin/baton BATON_VERSION does not match VERSION ($VERSION)" >&2; exit 1; }

# Command Line Tools 16.3 ships two module maps that both define SwiftBridging,
# so nothing importing Foundation compiles. Hide one for this build only.
overlay=()
CLT_SWIFT_INC=/Library/Developer/CommandLineTools/usr/include/swift
if [ -f "$CLT_SWIFT_INC/module.modulemap" ] && [ -f "$CLT_SWIFT_INC/bridging.modulemap" ] &&
  grep -q 'module SwiftBridging' "$CLT_SWIFT_INC/module.modulemap" && grep -q 'module SwiftBridging' "$CLT_SWIFT_INC/bridging.modulemap"; then
  : >"$WORK/empty.modulemap"
  printf '{"version":0,"case-sensitive":"false","roots":[{"type":"file","name":"%s","external-contents":"%s"}]}\n' \
    "$CLT_SWIFT_INC/module.modulemap" "$WORK/empty.modulemap" >"$WORK/overlay.yaml"
  overlay=(-vfsoverlay "$WORK/overlay.yaml" -Xcc -ivfsoverlay -Xcc "$WORK/overlay.yaml")
  echo "Working around the duplicate SwiftBridging module map in Command Line Tools"
fi

echo "Building Baton $VERSION ($BUILD) for: $ARCHS"
bins=()
for arch in $ARCHS; do
  swiftc -parse-as-library -O -whole-module-optimization ${overlay[@]+"${overlay[@]}"} \
    -sdk "$SDK" -target "$arch-apple-macos13.0" \
    "$ROOT"/app/Sources/Baton/*.swift -o "$WORK/Baton-$arch"
  bins+=("$WORK/Baton-$arch")
done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin"
lipo -create "${bins[@]}" -output "$APP/Contents/MacOS/Baton"
cp "$ROOT/bin/baton" "$ROOT/bin/claude" "$APP/Contents/Resources/bin/"
chmod 755 "$APP/Contents/Resources/bin/"*

cat >"$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Baton</string>
  <key>CFBundleDisplayName</key><string>Baton</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Baton</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHumanReadableCopyright</key><string>© $(date +%Y) Baton</string>
</dict>
</plist>
EOF

if [ -n "${SIGN_IDENTITY:-}" ]; then
  echo "Signing with: $SIGN_IDENTITY (hardened runtime)"
  codesign --force --timestamp --options runtime --sign "$SIGN_IDENTITY" "$APP"
else
  echo "Signing ad-hoc (local use only; set SIGN_IDENTITY to distribute)"
  codesign --force --sign - "$APP"
fi
codesign --verify --deep --strict "$APP"
echo "Built $APP"
