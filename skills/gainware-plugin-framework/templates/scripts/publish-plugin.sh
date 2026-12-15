#!/usr/bin/env bash
# publish-plugin.sh: the whole plugin release, in a safe order:
#
#   preflight -> build -> sign -> validate -> branded .pkg (notarized + stapled)
#   -> GitHub Release with the .pkg -> wait until it really downloads
#   -> (optional) updates.json on GitHub Pages, so the plugin can say
#      "version X is available" -> (optional) Polar: the buyers' download
#
# Plugins don't self-update (a host has them loaded, and they live in
# root-owned folders), so there is no Sparkle here: users run the new
# installer. updates.json only tells them a new one exists.
#
#   packaging/publish-plugin.sh --dry-run    # say everything, change nothing remote
#   packaging/publish-plugin.sh
#
# NOTARIZE_BUNDLES=1 (release.env): also notarize the bundles and attach them as a zip.
# Env: SKIP_BUILD=1 reuse the .pkg in dist/ . FORCE=1 re-publish a tag that exists.
# Before every release: bump MARKETING_VERSION in release.env.
# Optional: release-notes/<version>.md (the GitHub Release text and updates.json's notes).
source "$(dirname "$0")/lib.sh"

DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
run() { if [ "$DRY" = 1 ]; then echo "    DRY: $*"; else "$@"; fi; }
DOWNLOAD_URL="https://github.com/${RELEASES_REPO:-}/releases/download/$TAG/$(basename "$PKG")"
NOTES_MD="$ROOT/release-notes/$MARKETING_VERSION.md"
FEED_DIR="$SCRATCH/feed"

# --------------------------------------------------------------- preflight
say "Preflight: $PRODUCT_NAME $MARKETING_VERSION, tag $TAG"
[ -n "${RELEASES_REPO:-}" ] || die "RELEASES_REPO is empty in release.env (owner/repo)"
command -v gh >/dev/null || die "GitHub CLI missing: brew install gh"
gh auth status >/dev/null 2>&1 || die "gh is not signed in: gh auth login"
gh repo view "$RELEASES_REPO" >/dev/null 2>&1 || die "can't see $RELEASES_REPO (create it: gh repo create $RELEASES_REPO --public --add-readme)"
if gh release view "$TAG" --repo "$RELEASES_REPO" >/dev/null 2>&1; then
  [ "${FORCE:-0}" = 1 ] || die "$TAG already exists on $RELEASES_REPO. Bump MARKETING_VERSION in release.env."
  warn "FORCE=1: re-publishing over $TAG"
fi
[ -z "${POLAR_ORG_ID:-}" ] || [ "${POLAR_ENV:-production}" != sandbox ] || die "POLAR_ENV=sandbox: this build would refuse real customers' keys. Set POLAR_ENV=production in release.env and rebuild."
if [ "${UPDATES_JSON:-0}" = 1 ]; then
  [ -n "${UPDATES_URL:-}" ] || die "UPDATES_JSON=1 needs UPDATES_URL in release.env"
fi

# --------------------------------------------------------------- build + package
if [ "${SKIP_BUILD:-0}" = 1 ] && [ -f "$PKG" ]; then
  say "SKIP_BUILD=1: reusing $(basename "$PKG")"
elif [ "$DRY" = 1 ]; then
  say "DRY: would run build-plugins.sh, sign-plugins.sh, validate-plugins.sh, make-plugin-pkg.sh"
else
  "$PACKAGING_DIR/build-plugins.sh"
  if [ "${NOTARIZE_BUNDLES:-0}" = 1 ]; then "$PACKAGING_DIR/sign-plugins.sh" --notarize; else "$PACKAGING_DIR/sign-plugins.sh"; fi
  "$PACKAGING_DIR/validate-plugins.sh"
  "$PACKAGING_DIR/make-plugin-pkg.sh"
fi
if [ "$DRY" = 0 ]; then
  [ "$SIGNING_MODE" = adhoc ] && die "SIGNING_MODE=adhoc builds never ship"
  xcrun stapler validate "$PKG" >/dev/null 2>&1 || die "$PKG is not stapled"
  pkgutil --check-signature "$PKG" | grep -c >/dev/null 'Developer ID Installer' || die "$PKG is not signed with Developer ID Installer"
fi

# --------------------------------------------------------------- GitHub Release
say "GitHub Release $TAG on $RELEASES_REPO"
ASSETS=("$PKG")
# The uninstaller ships INSIDE the .pkg (/Library/Application Support/<Vendor>/<Product>/).
# A downloaded copy would be quarantined and unsigned, and Gatekeeper blocks it.
BZIP="$DIST_DIR/$APP_SLUG-$MARKETING_VERSION-bundles.zip"; [ -f "$BZIP" ] && ASSETS+=("$BZIP")
if gh release view "$TAG" --repo "$RELEASES_REPO" >/dev/null 2>&1; then
  run gh release upload "$TAG" --repo "$RELEASES_REPO" --clobber ${ASSETS[@]+"${ASSETS[@]}"}
elif [ -f "$NOTES_MD" ]; then
  run gh release create "$TAG" --repo "$RELEASES_REPO" --title "$PRODUCT_NAME $MARKETING_VERSION" --notes-file "$NOTES_MD" ${ASSETS[@]+"${ASSETS[@]}"}
else
  run gh release create "$TAG" --repo "$RELEASES_REPO" --title "$PRODUCT_NAME $MARKETING_VERSION" \
      --notes "$PRODUCT_NAME $MARKETING_VERSION. Download the installer and run it; it replaces the previous version." ${ASSETS[@]+"${ASSETS[@]}"}
fi
# An upload that was cut off leaves a draft, whose files answer 404 forever.
run gh release edit "$TAG" --repo "$RELEASES_REPO" --draft=false >/dev/null

say "Waiting until $DOWNLOAD_URL downloads"
if [ "$DRY" = 1 ]; then echo "    DRY: would poll for HTTP 200"; else
  for i in $(seq 1 20); do
    code="$(curl -s -o /dev/null -w '%{http_code}' -I -L "$DOWNLOAD_URL" || true)"
    [ "$code" = 200 ] && { note "reachable (try $i)"; break; }
    [ "$i" = 20 ] && die "the installer never became downloadable (HTTP $code). updates.json was NOT published; re-run with SKIP_BUILD=1 FORCE=1."
    sleep 15
  done
fi

# --------------------------------------------------------------- updates.json
if [ "${UPDATES_JSON:-0}" = 1 ]; then
  say "updates.json -> $UPDATES_URL"
  if [ -d "$FEED_DIR/.git" ]; then { git -C "$FEED_DIR" fetch --quiet && git -C "$FEED_DIR" reset --hard --quiet "@{u}"; } || die "could not update the feed clone at $FEED_DIR"
  else rm -rf "$FEED_DIR"; gh repo clone "$RELEASES_REPO" "$FEED_DIR" -- --quiet; fi
  NOTES=""; [ -f "$NOTES_MD" ] && NOTES="$(cat "$NOTES_MD")"
  GMF_V="$MARKETING_VERSION" GMF_URL="${PRODUCT_URL:-$DOWNLOAD_URL}" GMF_PKG="$DOWNLOAD_URL" GMF_NOTES="$NOTES" \
  python3 -I - "$FEED_DIR/updates.json" <<'PY'
import json, os, sys, datetime
json.dump({"version": os.environ["GMF_V"],
           "url": os.environ["GMF_URL"],
           "download": os.environ["GMF_PKG"],
           "notes": os.environ["GMF_NOTES"][:2000],
           "date": datetime.date.today().isoformat()},
          open(sys.argv[1], "w"), indent=2)
PY
  cat "$FEED_DIR/updates.json"
  if [ "$DRY" = 1 ]; then echo "    DRY: would commit and push updates.json"; git -C "$FEED_DIR" checkout -- updates.json 2>/dev/null || rm -f "$FEED_DIR/updates.json"
  else
    git -C "$FEED_DIR" add updates.json
    git -C "$FEED_DIR" commit -q -m "$PRODUCT_NAME $MARKETING_VERSION" || note "updates.json unchanged"
    git -C "$FEED_DIR" push -q
    for i in $(seq 1 20); do
      curl -fsSL "$UPDATES_URL?t=$(date +%s)" 2>/dev/null | grep -c >/dev/null "\"$MARKETING_VERSION\"" && { note "live (try $i)"; break; }
      [ "$i" = 20 ] && warn "updates.json isn't live yet (GitHub Pages can take a few minutes). Check $UPDATES_URL later."
      sleep 15
    done
  fi
fi

# --------------------------------------------------------------- Polar
if [ -n "${POLAR_INSTALLER_BENEFIT_ID:-}" ]; then
  say "Polar: buyers' download"
  if [ "$DRY" = 1 ]; then echo "    DRY: would run polar-upload.sh $PKG"; else "$PACKAGING_DIR/polar-upload.sh" "$PKG"; fi
fi

[ "$DRY" = 1 ] && { say "Dry run done: nothing was published"; exit 0; }
say "Released $PRODUCT_NAME $MARKETING_VERSION"
note "Installer: $DOWNLOAD_URL"
