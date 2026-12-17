#!/bin/bash
# Removes Touchy completely: app, login item, settings, permissions.
BUNDLE_ID="fi.vkmedia.touchy"
echo "Uninstalling Touchy…"
osascript -e 'tell application id "fi.vkmedia.touchy" to quit' >/dev/null 2>&1
pkill -x Touchy >/dev/null 2>&1
sleep 1
for p in "/Applications/Touchy.app" "$HOME/Applications/Touchy.app"; do
  [ -d "$p" ] && { rm -rf "$p" && echo "removed $p"; }
done
rm -rf "$HOME/Library/Application Support/Touchy"
defaults delete "$BUNDLE_ID" >/dev/null 2>&1
rm -f "$HOME/Library/Preferences/$BUNDLE_ID.plist"
for s in Accessibility ListenEvent PostEvent; do
  tccutil reset "$s" "$BUNDLE_ID" >/dev/null 2>&1
done
echo "Done. Touchy has been removed."
