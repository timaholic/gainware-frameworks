#!/usr/bin/env bash
# doctor.sh: check every prerequisite for building, signing, notarizing,
# releasing and licensing. Changes nothing. Prints the fix for each problem.
#
#   packaging/doctor.sh
source "$(dirname "$0")/lib.sh"
set +e
P=0; F=0
ok()   { printf '  ok    %s\n' "$1"; P=$((P+1)); }
miss() { printf '  MISS  %s\n        fix: %s\n' "$1" "$2"; F=$((F+1)); }
info() { printf '  --    %s\n' "$1"; }

echo "Gainware Mac App Framework doctor: $APP_NAME $MARKETING_VERSION (build $BUILD_NUMBER), $BUILD_SYSTEM"
echo
echo "Scratch"
if [ -n "${GMF_SCRATCH_ROOT:-}" ]; then ok "scratch folder: $SCRATCH"
else miss "no scratch folder chosen (using $SCRATCH)" "run the skill's setup-scratch.sh, then setup-scratch.sh --app \"$APP_NAME\""; fi
case "$SCRATCH" in "$ROOT"/*)
  git -C "$ROOT" check-ignore -q .scratch 2>/dev/null && ok ".scratch is git-ignored" || miss ".scratch is not git-ignored" "add .scratch/ to .gitignore" ;;
esac

echo; echo "Toolchain"
xcode-select -p >/dev/null 2>&1 && ok "developer tools: $(xcode-select -p)" || miss "no developer tools" "xcode-select --install (or install Xcode)"
[ "$BUILD_SYSTEM" = "xcode" ] && { [ -d /Applications/Xcode.app ] && ok "Xcode.app" || miss "Xcode.app missing" "install Xcode from the App Store"; }
command -v gh >/dev/null && ok "gh $(gh --version | head -1 | awk '{print $3}')" || miss "GitHub CLI" "brew install gh"
gh auth status >/dev/null 2>&1 && ok "gh signed in" || miss "gh not signed in" "gh auth login"
command -v python3 >/dev/null && ok "python3" || miss "python3" "xcode-select --install"

echo; echo "Signing + notarization"
if [ -n "${DEVELOPER_ID_APP:-}" ]; then
  security find-identity -v -p codesigning | grep -cF >/dev/null "$DEVELOPER_ID_APP" && ok "identity: $DEVELOPER_ID_APP" \
    || miss "'$DEVELOPER_ID_APP' not in the Keychain" "Xcode > Settings > Accounts > Manage Certificates > + Developer ID Application"
else
  ids="$(security find-identity -v -p codesigning | grep 'Developer ID Application' | sed 's/.*"\(.*\)"/\1/')"
  if [ -n "$ids" ]; then miss "DEVELOPER_ID_APP empty in release.env" "set it to one of: $(echo "$ids" | paste -sd ';' -)"
  else miss "no Developer ID Application certificate" "needs a paid Apple Developer account; Xcode > Settings > Accounts > Manage Certificates"; fi
fi
if [ -n "${NOTARY_PROFILE:-}" ]; then
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 && ok "notary profile '$NOTARY_PROFILE' works" \
    || miss "notary profile '$NOTARY_PROFILE' missing or invalid" "xcrun notarytool store-credentials \"$NOTARY_PROFILE\" --apple-id <id> --team-id ${TEAM_ID:-<TEAM_ID>} (app-specific password from account.apple.com)"
else miss "NOTARY_PROFILE empty in release.env" "pick a name, e.g. ${APP_SLUG}-notary, and store credentials under it"; fi

echo; echo "Updates (Sparkle)"
if [ -n "$FEED_URL" ]; then
  case "$FEED_URL" in https://*) ok "FEED_URL $FEED_URL" ;; *) miss "FEED_URL is not https" "Sparkle requires https" ;; esac
  code="$(curl -s -o /dev/null -w '%{http_code}' "$FEED_URL")"
  [ "$code" = 200 ] && ok "feed answers (HTTP 200)" || info "feed answers HTTP $code (normal before the first release)"
  [ -n "$RELEASES_REPO" ] && { gh repo view "$RELEASES_REPO" >/dev/null 2>&1 && ok "releases repo $RELEASES_REPO" || miss "releases repo $RELEASES_REPO not found" "gh repo create $RELEASES_REPO --public --add-readme"; }
  if BIN="$(sparkle_bin)"; then
    ok "Sparkle tools: $BIN"
    S="$(shipped_public_key)"
    [ -n "$S" ] && ok "SUPublicEDKey set" || miss "no SUPublicEDKey" "\"$BIN/generate_keys\" prints it; put it in release.env SPARKLE_PUBLIC_ED_KEY"
    info "key match is checked by appcast.sh/publish.sh (reading the Keychain can show a prompt)"
  else miss "Sparkle tools not found" "build once so the Sparkle package resolves"; fi
else info "FEED_URL empty: updates not set up"; fi

echo; echo "Licensing (Polar)"
if [ -n "${POLAR_ORG_ID:-}" ]; then
  ok "POLAR_ORG_ID set (${POLAR_ENV:-production})"
  [ -n "${POLAR_CHECKOUT_URL:-}" ] && ok "checkout URL set (gate armed in release builds)" || info "no POLAR_CHECKOUT_URL: gate stays off (fails open)"
  [ -n "${POLAR_PORTAL_URL:-}" ] && ok "portal URL set" || info "no POLAR_PORTAL_URL (customers can't self-serve seats from the app)"
else info "POLAR_ORG_ID empty: licensing off"; fi
git -C "$ROOT" check-ignore -q .polar-token 2>/dev/null && ok ".polar-token is git-ignored" || miss ".polar-token is not git-ignored" "echo .polar-token >> .gitignore"
if git -C "$ROOT" ls-files --error-unmatch .polar-token >/dev/null 2>&1; then miss ".polar-token is COMMITTED" "git rm --cached .polar-token, then revoke the token in Polar and make a new one"; fi
if git -C "$ROOT" grep -qE 'polar_oat_[A-Za-z0-9]{10,}' 2>/dev/null; then miss "a Polar access token is in tracked files" "remove it, revoke it in Polar, make a new one"; fi

echo; echo "$P ok, $F to fix"
[ "$F" = 0 ]
