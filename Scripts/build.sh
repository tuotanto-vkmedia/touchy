#!/bin/bash
# Builds dist/Touchy.app (universal by default) and signs it.
#   ARCHS="arm64"          build for one arch only (much faster)
#   SIGN_IDENTITY="..."    codesign identity; default: Developer ID if present,
#                          else Apple Development, else ad-hoc ("-")
set -euo pipefail
source "$(dirname "$0")/config.sh"
cd "$ROOT"

ARCHS="${ARCHS:-arm64 x86_64}"
ARCH_FLAGS=()
for a in $ARCHS; do ARCH_FLAGS+=(--arch "$a"); done

echo "==> swift build -c release ($ARCHS)"
swift build -c release "${ARCH_FLAGS[@]}" --product "$NAME"
swift build -c release "${ARCH_FLAGS[@]}" --product touchy-cli
BIN="$(swift build -c release "${ARCH_FLAGS[@]}" --show-bin-path)"

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/$NAME" "$APP/Contents/MacOS/$NAME"
cp "$BIN/touchy-cli" "$APP/Contents/MacOS/touchy-cli"
cp "$ROOT/Resources/quirks.json" "$APP/Contents/Resources/"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE.txt"

if [ ! -f "$ROOT/Resources/AppIcon.icns" ]; then
  swift "$ROOT/Scripts/make-icon.swift" "$ROOT/Resources"
fi
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Copyright © $(date +%Y) Veikko Luukkonen. MIT License.</string>
</dict>
</plist>
PLIST

if [ -z "${SIGN_IDENTITY:-}" ]; then
  IDS="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  SIGN_IDENTITY="$(echo "$IDS" | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true)"
  [ -z "$SIGN_IDENTITY" ] && SIGN_IDENTITY="$(echo "$IDS" | grep -o '"Apple Development: [^"]*"' | head -1 | tr -d '"' || true)"
  [ -z "$SIGN_IDENTITY" ] && SIGN_IDENTITY="-"
fi
echo "==> signing with: $SIGN_IDENTITY"
ENT="$ROOT/Resources/Touchy.entitlements"
codesign --force --options runtime --timestamp=none --entitlements "$ENT" -s "$SIGN_IDENTITY" "$APP/Contents/MacOS/touchy-cli"
codesign --force --options runtime --timestamp=none --entitlements "$ENT" -s "$SIGN_IDENTITY" "$APP"
codesign --verify --strict --verbose=1 "$APP"
lipo -info "$APP/Contents/MacOS/$NAME"
echo "==> done: $APP"
