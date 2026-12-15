#!/usr/bin/env bash
# publish.sh: the whole release, in the one order that keeps users safe:
#
#   preflight -> build + notarize + staple -> verify the bundle
#   -> GitHub Release (DMG + zip) -> wait until the DMG really downloads
#   -> sign the appcast from those exact bytes -> publish the feed
#   -> wait until the live feed serves it -> (Polar installer download)
#
# The feed goes out LAST. Publishing it before its DMG downloads shows every
# user who checks in that window "an error occurred".
#
#   packaging/publish.sh --dry-run    # say everything, change nothing remote
#   packaging/publish.sh              # release MARKETING_VERSION / BUILD_NUMBER
#
# Env: SKIP_BUILD=1 reuse the DMG in dist/ . FORCE=1 rebuild and re-upload a
# tag that exists (ONLY if that release never reached the feed).
# Resuming: if the GitHub Release for this version exists but the feed doesn't
# have this build yet (a run stopped half-way), just run it again: it reuses
# the DMG in dist/ and carries on from the upload.
#
# Before every release: bump MARKETING_VERSION and BUILD_NUMBER in release.env.
# Optional: release-notes/<version>.md (GitHub) and release-notes/<version>.html
# (shown in the update window).
source "$(dirname "$0")/lib.sh"

DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
run() { if [ "$DRY" = 1 ]; then echo "    DRY: $*"; else "$@"; fi; }
FEED_HOST="${FEED_HOST:-github-pages}"
FEED_PATH="${FEED_PATH:-appcast.xml}"
DOWNLOAD_URL="$DOWNLOAD_PREFIX$(basename "$DMG")"

# --------------------------------------------------------------- preflight
say "Preflight: $APP_NAME $MARKETING_VERSION (build $BUILD_NUMBER), tag $TAG"
[ -n "$RELEASES_REPO" ] || die "RELEASES_REPO is empty in release.env (owner/repo)"
[ -n "$FEED_URL" ] || die "FEED_URL is empty in release.env"
command -v gh >/dev/null || die "GitHub CLI missing: brew install gh"
gh auth status >/dev/null 2>&1 || die "gh is not signed in: gh auth login"
gh repo view "$RELEASES_REPO" >/dev/null 2>&1 || die "can't see $RELEASES_REPO (create it: gh repo create $RELEASES_REPO --public --add-readme)"
[ -z "${POLAR_ORG_ID:-}" ] || [ "${POLAR_ENV:-production}" != sandbox ] || die "POLAR_ENV=sandbox: this build would refuse real customers' keys. Set POLAR_ENV=production in release.env."
RESUME=0
if gh release view "$TAG" --repo "$RELEASES_REPO" >/dev/null 2>&1; then
  if [ "${FORCE:-0}" = 1 ]; then warn "FORCE=1: rebuilding and re-uploading $TAG"; else RESUME=1; fi
fi

# The feed's history. GitHub Pages: a working clone of the releases repo is
# the source of truth (the live URL can lag by minutes).
if [ "$FEED_HOST" = "github-pages" ]; then
  if [ -d "$FEED_DIR/.git" ]; then
    # The clone is disposable: start from what GitHub has. A commit left here by
    # a push that failed must not count as published, or a re-run can't resume.
    { git -C "$FEED_DIR" fetch --quiet && git -C "$FEED_DIR" reset --hard --quiet "@{u}"; } || die "could not update the feed clone at $FEED_DIR"
  else
    rm -rf "$FEED_DIR"
    gh repo clone "$RELEASES_REPO" "$FEED_DIR" -- --quiet || die "could not clone $RELEASES_REPO"
  fi
  if [ -f "$FEED_DIR/$FEED_PATH" ]; then cp "$FEED_DIR/$FEED_PATH" "$DIST_DIR/appcast.xml"
  else rm -f "$DIST_DIR/appcast.xml"; note "no feed yet: this is the first release"; fi
else
  # Only a definite 404 means "first release". Any other failure (offline, a
  # 5xx) would otherwise write a feed with the old releases missing.
  code="$(curl -sSL -o "$DIST_DIR/appcast.xml" -w '%{http_code}' "$FEED_URL" 2>/dev/null || true)"
  case "$code" in
    200) note "seeded from the live feed" ;;
    404) rm -f "$DIST_DIR/appcast.xml"; note "no live feed yet (404): first release" ;;
    *)   rm -f "$DIST_DIR/appcast.xml"; die "could not read the live feed $FEED_URL (HTTP ${code:-none}). Not publishing a feed without its history." ;;
  esac
fi

# BUILD_NUMBER must beat every build already in the feed.
if [ -f "$DIST_DIR/appcast.xml" ]; then
  grep -c >/dev/null '<rss' "$DIST_DIR/appcast.xml" || die "the current feed is not an appcast (no <rss> in it). If it's a placeholder or your site's home page, delete it or make $FEED_URL answer 404 until the first release."
  HIGHEST="$(grep -oE '<sparkle:version>[0-9.]+</sparkle:version>|sparkle:version="[0-9.]+"' "$DIST_DIR/appcast.xml" | grep -oE '[0-9.]+' | sort -t. -k1,1n -k2,2n -k3,3n | tail -1 || true)"
  if [ -n "$HIGHEST" ]; then
    NEWEST="$(printf '%s\n%s\n' "$HIGHEST" "$BUILD_NUMBER" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)"
    { [ "$NEWEST" = "$BUILD_NUMBER" ] && [ "$HIGHEST" != "$BUILD_NUMBER" ]; } || die "BUILD_NUMBER $BUILD_NUMBER is not higher than the feed's newest build ($HIGHEST). Sparkle would never offer it."
    note "feed's newest build: $HIGHEST -> this release: $BUILD_NUMBER"
  fi
fi

if [ "$RESUME" = 1 ]; then
  # The build check above passed, so the feed doesn't have this build yet.
  [ -f "$DMG" ] || die "$TAG exists on $RELEASES_REPO but $(basename "$DMG") is not in dist/ to resume with. If that release never reached the feed: FORCE=1 packaging/publish.sh. Otherwise bump MARKETING_VERSION and BUILD_NUMBER."
  warn "$TAG exists but the feed doesn't have build $BUILD_NUMBER yet: resuming with the DMG in dist/"
  SKIP_BUILD=1
fi

if BIN="$(sparkle_bin)"; then
  SHIPPED="$(shipped_public_key)"; SIGNING="$(signing_public_key "$BIN")"
  [ -n "$SHIPPED" ] && [ "$SIGNING" = "$SHIPPED" ] || die "Sparkle key check failed (app trusts '${SHIPPED:-nothing}', this Mac signs with '${SIGNING:-nothing}'). See references/sparkle.md, 'The signing key'."
  note "Sparkle signing key OK"
else
  note "Sparkle tools not resolved yet; appcast.sh checks the key after the build"
fi

# --------------------------------------------------------------- build
if [ "${SKIP_BUILD:-0}" = 1 ] && [ -f "$DMG" ]; then
  say "SKIP_BUILD=1: reusing $(basename "$DMG")"
elif [ "$DRY" = 1 ]; then
  say "DRY: would run notarize.sh and make-dmg.sh"
else
  say "Build, notarize, staple"
  "$PACKAGING_DIR/notarize.sh"
  "$PACKAGING_DIR/make-dmg.sh"
fi
if [ "$DRY" = 0 ]; then
  xcrun stapler validate "$DMG" >/dev/null 2>&1 || die "$DMG is not stapled"
  "$PACKAGING_DIR/verify-bundle.sh" "$APP" || die "the bundle check failed"
fi
# POLAR_UPLOAD_FILE: what buyers download from Polar. dmg (default) or pkg (the
# branded installer with the EULA). The pkg is always built fresh, and before
# anything is public: dist/ may hold an ad-hoc preview or an older build.
POLAR_UPLOAD=0
if [ -n "${POLAR_INSTALLER_BENEFIT_ID:-}" ] && { [ -n "${POLAR_ACCESS_TOKEN:-}" ] || [ -f "$ROOT/.polar-token" ]; }; then POLAR_UPLOAD=1; fi
POLAR_FILE="$DMG"
if [ "$POLAR_UPLOAD" = 1 ] && [ "${POLAR_UPLOAD_FILE:-dmg}" = pkg ]; then
  POLAR_FILE="$DIST_DIR/$APP_SLUG-$MARKETING_VERSION.pkg"
  if [ "$DRY" = 1 ]; then echo "    DRY: would run make-pkg.sh"
  else
    "$PACKAGING_DIR/make-pkg.sh"
    xcrun stapler validate "$POLAR_FILE" >/dev/null 2>&1 || die "$POLAR_FILE is not stapled"
  fi
fi

# --------------------------------------------------------------- GitHub Release
say "GitHub Release $TAG on $RELEASES_REPO"
ASSETS=("$DMG"); [ -f "$ZIP" ] && ASSETS+=("$ZIP")
NOTES_MD="$ROOT/release-notes/$MARKETING_VERSION.md"
if gh release view "$TAG" --repo "$RELEASES_REPO" >/dev/null 2>&1; then
  run gh release upload "$TAG" --repo "$RELEASES_REPO" --clobber ${ASSETS[@]+"${ASSETS[@]}"}
elif [ -f "$NOTES_MD" ]; then
  run gh release create "$TAG" --repo "$RELEASES_REPO" --title "$APP_NAME $MARKETING_VERSION" --notes-file "$NOTES_MD" ${ASSETS[@]+"${ASSETS[@]}"}
else
  run gh release create "$TAG" --repo "$RELEASES_REPO" --title "$APP_NAME $MARKETING_VERSION" \
      --notes "$APP_NAME $MARKETING_VERSION. Download the DMG, or update from inside the app." ${ASSETS[@]+"${ASSETS[@]}"}
fi
# An upload that was cut off leaves a draft, whose files answer 404 forever.
run gh release edit "$TAG" --repo "$RELEASES_REPO" --draft=false >/dev/null

say "Waiting until $DOWNLOAD_URL downloads"
if [ "$DRY" = 1 ]; then echo "    DRY: would poll for HTTP 200"; else
  for i in $(seq 1 20); do
    code="$(curl -s -o /dev/null -w '%{http_code}' -I -L "$DOWNLOAD_URL" || true)"
    [ "$code" = 200 ] && { note "reachable (try $i)"; break; }
    [ "$i" = 20 ] && die "the DMG never became downloadable (HTTP $code). The feed was NOT published; run packaging/publish.sh again to resume."
    sleep 15
  done
fi

# --------------------------------------------------------------- appcast
say "Sign the appcast"
if [ "$DRY" = 1 ]; then echo "    DRY: would run appcast.sh (prefix $DOWNLOAD_PREFIX)"; else "$PACKAGING_DIR/appcast.sh"; fi

# --------------------------------------------------------------- publish the feed
say "Publish the feed ($FEED_HOST)"
if [ "$DRY" = 1 ]; then
  echo "    DRY: would publish dist/appcast.xml to $FEED_URL"
elif [ "$FEED_HOST" = "github-pages" ]; then
  mkdir -p "$(dirname "$FEED_DIR/$FEED_PATH")"
  cp "$DIST_DIR/appcast.xml" "$FEED_DIR/$FEED_PATH"
  git -C "$FEED_DIR" add "$FEED_PATH"
  if git -C "$FEED_DIR" diff --cached --quiet; then note "feed unchanged"
  else
    git -C "$FEED_DIR" commit --quiet -m "appcast: $APP_NAME $MARKETING_VERSION (build $BUILD_NUMBER)"
    git -C "$FEED_DIR" push --quiet
  fi
else
  # FEED_HOST=custom: your own site. FEED_COPY_TO is where the file goes,
  # FEED_DEPLOY_CMD deploys it (e.g. "cd ~/site && npm run deploy").
  : "${FEED_COPY_TO:?FEED_HOST=custom needs FEED_COPY_TO in release.env}"
  cp "$DIST_DIR/appcast.xml" "$FEED_COPY_TO"
  [ -n "${FEED_DEPLOY_CMD:-}" ] && bash -c "$FEED_DEPLOY_CMD"
fi

say "Waiting for $FEED_URL to serve $MARKETING_VERSION"
if [ "$DRY" = 1 ]; then echo "    DRY: would poll the live feed"; else
  for i in $(seq 1 40); do
    curl -fsSL "$FEED_URL?nocache=$(date +%s)" 2>/dev/null | grep -c >/dev/null "$(basename "$DMG")" && { note "live (try $i)"; break; }
    [ "$i" = 40 ] && { warn "the live feed doesn't show $MARKETING_VERSION after 10 minutes. Check GitHub Pages (Settings > Pages) or your deploy."; exit 2; }
    sleep 15
  done
fi

# --------------------------------------------------------------- Polar installer
if [ -n "${POLAR_INSTALLER_BENEFIT_ID:-}" ]; then
  say "Polar installer download"
  if [ "$DRY" = 1 ]; then echo "    DRY: would run polar-upload.sh"
  elif [ "$POLAR_UPLOAD" = 1 ]; then
    "$PACKAGING_DIR/polar-upload.sh" "$POLAR_FILE" || die "the release is live, but the Polar upload failed. Run just that step again: packaging/polar-upload.sh \"$POLAR_FILE\""
  else note "no Polar token: buyers keep the previous installer. Run packaging/polar-upload.sh later."; fi
fi

say "Released $APP_NAME $MARKETING_VERSION"
note "Installer: $DOWNLOAD_URL"
note "Feed:      $FEED_URL"
note "Next time: bump MARKETING_VERSION and BUILD_NUMBER in release.env, then run this again."
