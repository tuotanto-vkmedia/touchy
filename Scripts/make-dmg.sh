#!/bin/bash
# Packs dist/Touchy.app into dist/Touchy-<version>.dmg with an Applications link.
set -euo pipefail
source "$(dirname "$0")/config.sh"
[ -d "$APP" ] || { echo "Run Scripts/build.sh first"; exit 1; }
DMG="$DIST/$NAME-$VERSION.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp "$ROOT/LICENSE" "$STAGE/LICENSE.txt"
cp "$ROOT/Scripts/uninstall.sh" "$STAGE/Uninstall Touchy.command"
chmod +x "$STAGE/Uninstall Touchy.command"
cat > "$STAGE/READ ME FIRST.txt" <<TXT
Touchy – touchscreen driver for macOS

1. Drag Touchy into Applications.
2. Open Applications, right-click Touchy → Open → Open.
   (If macOS still refuses: System Settings → Privacy & Security → "Open Anyway".)
3. Follow the setup window: allow Accessibility (and Input Monitoring if
   it's still unchecked). On recent macOS, Accessibility covers Input Monitoring
   too, so Touchy may not appear in that list. That's fine.
4. Plug in the touchscreen's USB cable. Touchy finds it and asks which
   display it belongs to (tap the screen that lights up).

Uninstall: double-click "Uninstall Touchy.command".
TXT
rm -f "$DMG"
hdiutil create -volname "$NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
echo "==> $DMG"
