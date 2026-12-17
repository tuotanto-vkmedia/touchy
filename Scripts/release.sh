#!/bin/bash
# Full distribution build: Developer ID signing + notarization + stapling.
# Requires (never commit these values):
#   TEAM_ID         your Apple team ID
#   NOTARY_PROFILE  name of a keychain profile made with
#                   xcrun notarytool store-credentials <profile> --apple-id ... --team-id ...
set -euo pipefail
source "$(dirname "$0")/config.sh"
: "${TEAM_ID:?set TEAM_ID}"
: "${NOTARY_PROFILE:?set NOTARY_PROFILE}"

ID="$(security find-identity -v -p codesigning | grep -o "\"Developer ID Application: [^\"]*($TEAM_ID)\"" | head -1 | tr -d '"' || true)"
[ -n "$ID" ] || { echo "No Developer ID Application identity for team $TEAM_ID in the keychain"; exit 1; }

SIGN_IDENTITY="$ID" "$ROOT/Scripts/build.sh"
# Re-sign with a secure timestamp (required for notarization).
ENT="$ROOT/Resources/Touchy.entitlements"
codesign --force --options runtime --timestamp --entitlements "$ENT" -s "$ID" "$APP/Contents/MacOS/touchy-cli"
codesign --force --options runtime --timestamp --entitlements "$ENT" -s "$ID" "$APP"

"$ROOT/Scripts/make-dmg.sh"
DMG="$DIST/$NAME-$VERSION.dmg"
codesign --force --timestamp -s "$ID" "$DMG"
echo "==> notarizing (this takes a few minutes)"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"
spctl -a -t open --context context:primary-signature -v "$DMG"
echo "==> release ready: $DMG"
