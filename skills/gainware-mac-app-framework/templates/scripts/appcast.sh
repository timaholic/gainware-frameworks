#!/usr/bin/env bash
# appcast.sh: sign THIS release's DMG into the Sparkle feed.
# Output: <scratch>/dist/appcast.xml (seeded from the previous feed).
#
# Run it LAST, after make-dmg.sh. The entry carries the length and EdDSA
# signature of the exact DMG bytes. Rebuild the DMG afterwards and every
# user's update fails with "an error occurred".
#
#   packaging/appcast.sh
#   SPARKLE_KEY_FILE=/path/key packaging/appcast.sh   # sign with a key file (CI) instead of the Keychain
#   ALLOW_UNSTAPLED=1 ...                             # local rehearsals with an ad-hoc DMG only
#
# Release notes (optional): release-notes/<version>.html is embedded in the
# feed and shown in Sparkle's update window.
source "$(dirname "$0")/lib.sh"

BIN="$(sparkle_bin)" || die "Sparkle's tools not found. Build once (swift build / Xcode resolves the package), or set SPARKLE_BIN."
[ -n "$FEED_URL" ] || die "FEED_URL is empty in release.env"
[ -f "$DMG" ] || die "$DMG not found. Run notarize.sh and make-dmg.sh first."
if [ "${ALLOW_UNSTAPLED:-0}" != 1 ]; then
  # An unstapled DMG installs on a Mac that can reach Apple and fails on one
  # that can't.
  xcrun stapler validate "$DMG" >/dev/null 2>&1 || die "$DMG is not stapled (run make-dmg.sh)."
fi

# The key that signs must be the key every shipped copy trusts. A mismatch is
# invisible until every user's update fails, so refuse here.
SHIPPED="$(shipped_public_key)"
[ -n "$SHIPPED" ] || die "no SUPublicEDKey (release.env SPARKLE_PUBLIC_ED_KEY or the Info.plist)"
SIGNING="$(signing_public_key "$BIN")"
[ -n "$SIGNING" ] || [ -z "${SPARKLE_KEY_FILE:-}" ] || die "can't read a Sparkle private key from SPARKLE_KEY_FILE ($SPARKLE_KEY_FILE). It must be a file made by generate_keys -x."
[ -n "$SIGNING" ] || die "no Sparkle private key on this Mac. Create one (\"$BIN/generate_keys\") or import a backup (\"$BIN/generate_keys\" -f file). The first run shows a Keychain prompt: click Always Allow."
[ "$SIGNING" = "$SHIPPED" ] || die "key mismatch: the app trusts $SHIPPED but this Mac would sign with $SIGNING. Every update would be rejected."
note "signing key OK ($SHIPPED)"

DMG_NAME="$(basename "$DMG")"
WORK="$(mktemp -d "${TMPDIR}gmf.XXXXXX")"   # a bare mktemp -d ignores TMPDIR
trap 'rm -rf "$WORK"' EXIT
# ONLY the new DMG plus the previous feed. generate_appcast applies
# --download-url-prefix to every archive it sees and our prefix is per-release
# (a GitHub tag URL): staging old DMGs would rewrite their URLs onto this tag
# and 404 every old version. Old entries carry over from the seed verbatim.
cp "$DMG" "$WORK/"
SEED="$DIST_DIR/appcast.xml"
OLD_URLS=""
if [ -f "$SEED" ]; then
  cp "$SEED" "$WORK/appcast.xml"
  OLD_URLS="$(grep -o 'url="[^"]*"' "$SEED" | grep -v "$DMG_NAME" || true)"
  note "seeded with the previous feed ($(grep -c '<item>' "$SEED") item(s))"
fi

# --maximum-versions 0 keeps every release in the feed (generate_appcast keeps
# only 3 by default, and the old-URL check below would then stop release #4).
ARGS=(--download-url-prefix "$DOWNLOAD_PREFIX" --maximum-deltas 0 --maximum-versions 0)
[ -n "${PRODUCT_URL:-}" ] && ARGS+=(--link "$PRODUCT_URL")
[ -n "${SPARKLE_KEY_FILE:-}" ] && ARGS+=(--ed-key-file "$SPARKLE_KEY_FILE")
[ -z "${SPARKLE_KEY_FILE:-}" ] && [ -n "${SPARKLE_KEY_ACCOUNT:-}" ] && ARGS+=(--account "$SPARKLE_KEY_ACCOUNT")
NOTES="$ROOT/release-notes/$MARKETING_VERSION.html"
if [ -f "$NOTES" ]; then
  cp "$NOTES" "$WORK/${DMG_NAME%.dmg}.html"
  ARGS+=(--embed-release-notes)
  note "embedding release-notes/$MARKETING_VERSION.html"
fi

say "generate_appcast"
"$BIN/generate_appcast" "${ARGS[@]}" "$WORK"
OUT="$WORK/appcast.xml"
[ -f "$OUT" ] || die "generate_appcast wrote no appcast.xml"

# ---- checks before anything is published
ITEM="$(python3 -I - "$OUT" "$DMG_NAME" <<'PY'
import re, sys
xml, name = open(sys.argv[1]).read(), sys.argv[2]
for item in re.findall(r"<item>.*?</item>", xml, re.S):
    if name in item:
        print(item); break
PY
)"
[ -n "$ITEM" ] || die "the feed has no item for $DMG_NAME"
printf '%s' "$ITEM" | grep -c >/dev/null 'sparkle:edSignature=' || die "the new item is UNSIGNED. generate_appcast skips signing silently when the Keychain prompt was denied, the key doesn't match SUPublicEDKey, or the app fails codesign --verify."
printf '%s' "$ITEM" | grep -Ec >/dev/null "<sparkle:version>$BUILD_NUMBER</sparkle:version>|sparkle:version=\"$BUILD_NUMBER\"" || die "the new item's sparkle:version isn't $BUILD_NUMBER. Did BUILD_NUMBER go up?"
printf '%s' "$ITEM" | grep -c >/dev/null "url=\"$DOWNLOAD_PREFIX$DMG_NAME\"" || die "the new item doesn't point at $DOWNLOAD_PREFIX$DMG_NAME"
while IFS= read -r old; do
  [ -z "$old" ] && continue
  grep -qF "$old" "$OUT" || die "an old release's URL was rewritten or dropped: $old"
done <<< "$OLD_URLS"

cp "$OUT" "$DIST_DIR/appcast.xml"
say "Feed ready: $DIST_DIR/appcast.xml"
note "item: $MARKETING_VERSION (build $BUILD_NUMBER) -> $DOWNLOAD_PREFIX$DMG_NAME (signed)"
