#!/usr/bin/env bash
# notarize.sh: Developer ID build, notarize, staple the .app, and pack the
# stapled app into <scratch>/dist/<App>-<version>.zip.
#
# One-time setup (stores an app-specific password in the Keychain, never in
# a file; create the password at account.apple.com > Sign-In and Security):
#   xcrun notarytool store-credentials "<NOTARY_PROFILE>" \
#        --apple-id "<your Apple ID>" --team-id "<TEAM_ID>"
#   (it asks for the app-specific password itself; don't put it on the command line)
#
#   packaging/notarize.sh              # builds first
#   SKIP_BUILD=1 packaging/notarize.sh # notarize the app already built
source "$(dirname "$0")/lib.sh"

[ "$SIGNING_MODE" = "adhoc" ] && die "ad-hoc builds cannot be notarized. Unset SIGNING_MODE."
: "${NOTARY_PROFILE:?NOTARY_PROFILE missing from release.env}"

if [ "${SKIP_BUILD:-0}" != 1 ]; then "$PACKAGING_DIR/build-app.sh"; fi
[ -d "$APP" ] || die "$APP not found"

codesign --verify --deep --strict "$APP" || die "signature does not verify"
# Hardened runtime is required for notarization.
codesign -dv "$APP" 2>&1 | grep -c >/dev/null "flags=.*runtime" || die "$APP is not signed with the hardened runtime (--options runtime / ENABLE_HARDENED_RUNTIME)"

rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

say "Submitting to Apple's notary service (profile $NOTARY_PROFILE). This usually takes 1 to 10 minutes."
OUT="$(xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)" || true
echo "$OUT"
if ! printf '%s' "$OUT" | grep -c >/dev/null "status: Accepted"; then
  ID="$(printf '%s' "$OUT" | awk '/^  id:/ {print $2; exit}')"
  [ -n "$ID" ] && xcrun notarytool log "$ID" --keychain-profile "$NOTARY_PROFILE" || true
  die "notarization was not accepted. The log above names each file Apple rejected."
fi

say "Stapling"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"     # re-pack so the zip holds the stapled app
spctl --assess --type execute --verbose "$APP"
say "Notarized: $APP"
note "Zip: $ZIP"
note "Next: packaging/make-dmg.sh"
