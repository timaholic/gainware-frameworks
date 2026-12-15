#!/usr/bin/env bash
# make-dmg.sh: drag-to-Applications DMG from the (already notarized) app,
# then sign, notarize and staple the DMG itself.
# Output: <scratch>/dist/<App>-<version>.dmg
#
#   packaging/make-dmg.sh                      # signed + notarized
#   SIGNING_MODE=adhoc packaging/make-dmg.sh   # unsigned preview, no notarization
#
# Run AFTER notarize.sh: the app inside must carry its own stapled ticket
# (the DMG's ticket doesn't cover the app once it is copied out).
source "$(dirname "$0")/lib.sh"

[ -d "$APP" ] || die "$APP not found. Run packaging/notarize.sh (or SIGNING_MODE=adhoc packaging/build-app.sh) first."

# The volume name must differ from the app name: macOS App Management
# protection makes `hdiutil create -volname "<AppName>"` fail with "Operation
# not permitted". "<AppName> Installer" is also clearer for the user.
VOL="$APP_NAME Installer"
# Staged under $HOME: the same protection can trip when the image is built
# from an external volume. The stage is a copy of one app and is deleted after.
STAGE="$(mktemp -d "$HOME/.gmf-dmg.XXXXXX")"
RW=""; DEV=""
# On any exit: detach the writable image if it is still mounted, delete it and
# the stage. A leftover mounted "<App> Installer" makes the next run's volume
# "<App> Installer 1", and Finder would lay out the wrong disk.
cleanup() {
  [ -n "$DEV" ] && hdiutil detach "$DEV" -force >/dev/null 2>&1
  [ -n "$RW" ] && rm -f "$RW"
  rm -rf "$STAGE"
}
trap cleanup EXIT
# A volume of that name still mounted from an interrupted run: detach it.
[ -d "/Volumes/$VOL" ] && hdiutil detach "/Volumes/$VOL" -force >/dev/null 2>&1

ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
BG="$PACKAGING_DIR/dmg-background.png"   # 640x400 (swift packaging/make-installer-art.swift logo.png)
rm -f "$DMG"

if [ -f "$BG" ]; then
  # Branded window: a writable image, Finder lays out the window over the
  # background, then it is compressed. Finder must be allowed to be scripted
  # (the first run may ask: Privacy & Security > Automation).
  mkdir -p "$STAGE/.background"; cp "$BG" "$STAGE/.background/background.png"
  RW="$(mktemp -u "$HOME/.gmf-dmg-rw.XXXXXX").dmg"
  hdiutil create -volname "$VOL" -srcfolder "$STAGE" -ov -format UDRW -fs HFS+ "$RW" >/dev/null
  DEV="$(hdiutil attach "$RW" -noautoopen | awk '/Apple_HFS/ {print $1; exit}')"
  sleep 1
  if ! osascript <<APPLESCRIPT
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 840, 520}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set background picture of opts to file ".background:background.png"
    set position of item "$APP_NAME.app" of container window to {160, 200}
    set position of item "Applications" of container window to {480, 200}
    update without registering applications
    delay 1
    close
  end tell
end tell
APPLESCRIPT
  then
    warn "Finder couldn't lay out the window (Automation permission?). The DMG works, just unstyled."
  fi
  sync; hdiutil detach "$DEV" -force >/dev/null 2>&1 || true; DEV=""
  hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
  rm -f "$RW"
else
  say "Creating $DMG"
  hdiutil create -volname "$VOL" -srcfolder "$STAGE" -ov -format UDZO -imagekey zlib-level=9 "$DMG" >/dev/null
fi

if [ "$SIGNING_MODE" = "adhoc" ] || [ -z "${DEVELOPER_ID_APP:-}" ]; then
  say "Unsigned preview DMG (not notarized): $DMG"
  exit 0
fi

: "${NOTARY_PROFILE:?NOTARY_PROFILE missing from release.env}"
codesign --force --timestamp --sign "$DEVELOPER_ID_APP" "$DMG"
say "Notarizing the DMG"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait | tee "$TMPDIR/dmg-notary.txt"
grep -q "status: Accepted" "$TMPDIR/dmg-notary.txt" || die "DMG notarization was not accepted"
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl -a -t open --context context:primary-signature -vv "$DMG" 2>&1 || true
say "DMG: $DMG ($(du -h "$DMG" | awk '{print $1}'))"
note "This DMG's bytes are what the appcast signs. If you rebuild it, re-run appcast.sh."
