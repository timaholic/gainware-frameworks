#!/usr/bin/env bash
# doctor.sh: check every prerequisite for building, signing, notarizing,
# packaging, releasing and licensing the plugin. Changes nothing. Prints the
# fix for each problem.
#
#   packaging/doctor.sh
source "$(dirname "$0")/lib.sh"
set +e
P=0; F=0
ok()   { printf '  ok    %s\n' "$1"; P=$((P+1)); }
miss() { printf '  MISS  %s\n        fix: %s\n' "$1" "$2"; F=$((F+1)); }
info() { printf '  --    %s\n' "$1"; }

echo "Gainware Plugin Framework doctor: $PRODUCT_NAME $MARKETING_VERSION ($VENDOR)"
echo
echo "Scratch"
if [ -n "${GMF_SCRATCH_ROOT:-}" ]; then ok "scratch folder: $SCRATCH"
else miss "no scratch folder chosen (using $SCRATCH)" "run the skill's setup-scratch.sh, then setup-scratch.sh --app \"$PRODUCT_NAME\""; fi
case "$SCRATCH" in "$ROOT"/*)
  git -C "$ROOT" check-ignore -q .scratch 2>/dev/null && ok ".scratch is git-ignored" || miss ".scratch is not git-ignored" "add .scratch/ to .gitignore" ;;
esac

echo; echo "Toolchain"
xcode-select -p >/dev/null 2>&1 && ok "developer tools: $(xcode-select -p)" || miss "no developer tools" "xcode-select --install (or install Xcode)"
[ -d /Applications/Xcode.app ] && ok "Xcode.app" || info "no Xcode.app (JUCE/CMake builds with -G Xcode need it)"
command -v cmake >/dev/null && ok "cmake $(cmake --version | head -1 | awk '{print $3}')" || info "no cmake (brew install cmake), if the project builds with CMake"
command -v gh >/dev/null && ok "gh" || miss "GitHub CLI" "brew install gh"
gh auth status >/dev/null 2>&1 && ok "gh signed in" || miss "gh not signed in" "gh auth login"
command -v python3 >/dev/null && ok "python3" || miss "python3" "xcode-select --install"

echo; echo "Bundles (release.env)"
FMTS="$(shipped_formats)"
[ -n "$FMTS" ] && ok "formats: $FMTS" || miss "no *_BUNDLE set" "set AU_BUNDLE / VST3_BUNDLE / VST_BUNDLE / CLAP_BUNDLE / AAX_BUNDLE / STANDALONE_APP"
for f in $FMTS; do
  s="$(format_src "$f")"
  [ -d "$s" ] && ok "$(format_title "$f"): $(basename "$s")" || info "$(format_title "$f") not built yet: $s"
done

echo; echo "Signing + notarization"
id="$(dev_id_app)"
[ -n "$id" ] && ok "signing identity: $id" || miss "no Developer ID Application certificate" "paid Apple Developer account; Xcode > Settings > Accounts > Manage Certificates > + (references/apple-developer.md)"
[ -n "${DEVELOPER_ID_APP:-}" ] || { [ -n "$id" ] && info "DEVELOPER_ID_APP empty in release.env (the first one in the Keychain is used)"; }
if security find-identity -v | grep -c >/dev/null 'Developer ID Installer'; then ok "Developer ID Installer certificate"
else miss "no Developer ID Installer certificate (plugin installers need it)" "Xcode > Settings > Accounts > Manage Certificates > + Developer ID Installer (Account Holder only)"; fi
if [ -n "${NOTARY_PROFILE:-}" ]; then
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 && ok "notary profile '$NOTARY_PROFILE' works" \
    || miss "notary profile '$NOTARY_PROFILE' missing or invalid" "xcrun notarytool store-credentials \"$NOTARY_PROFILE\" --apple-id <id> --team-id ${TEAM_ID:-<TEAM_ID>} (app-specific password from account.apple.com)"
else miss "NOTARY_PROFILE empty in release.env" "pick a name, e.g. ${APP_SLUG}-notary, and store credentials under it"; fi

case " $FMTS " in *" aax "*)
  echo; echo "AAX"
  command -v wraptool >/dev/null && ok "wraptool" || miss "PACE wraptool missing" "AAX needs Avid's developer approval and PACE's Eden tools (references/plugin-formats.md)"
  [ -n "${PACE_ACCOUNT:-}" ] && ok "PACE_ACCOUNT set" || miss "PACE_ACCOUNT empty" "your PACE Central (iLok) account name"
  [ -n "${PACE_WCGUID:-}" ] && ok "PACE_WCGUID set" || miss "PACE_WCGUID empty" "the wrap GUID PACE assigned to this product"
  [ -n "${PACE_ACCOUNT:-}" ] && { security find-generic-password -s "${PACE_KEYCHAIN_SERVICE:-pace-wraptool}" -a "$PACE_ACCOUNT" >/dev/null 2>&1 && ok "PACE password in the Keychain" \
    || miss "no PACE password in the Keychain" "in your own Terminal: security add-generic-password -s ${PACE_KEYCHAIN_SERVICE:-pace-wraptool} -a $PACE_ACCOUNT -w"; } ;;
esac

echo; echo "Validators (optional)"
{ command -v pluginval >/dev/null || [ -x /Applications/pluginval.app/Contents/MacOS/pluginval ]; } && ok "pluginval" || info "pluginval not installed (recommended: github.com/Tracktion/pluginval)"
case " $FMTS " in *" clap "*) command -v clap-validator >/dev/null && ok "clap-validator" || info "clap-validator not installed (github.com/free-audio/clap-validator)";; esac

echo; echo "Releases"
if [ -n "${RELEASES_REPO:-}" ]; then
  gh repo view "$RELEASES_REPO" >/dev/null 2>&1 && ok "releases repo $RELEASES_REPO" || miss "releases repo $RELEASES_REPO not found" "gh repo create $RELEASES_REPO --public --add-readme"
else miss "RELEASES_REPO empty" "a PUBLIC owner/repo for the installers"; fi
if [ "${UPDATES_JSON:-0}" = 1 ]; then
  case "${UPDATES_URL:-}" in https://*) ok "UPDATES_URL $UPDATES_URL";; *) miss "UPDATES_URL empty or not https" "https://<owner>.github.io/<repo>/updates.json";; esac
fi

echo; echo "Licensing (Polar)"
if [ -n "${POLAR_ORG_ID:-}" ]; then
  ok "POLAR_ORG_ID set (${POLAR_ENV:-production})"
  [ -n "${POLAR_CHECKOUT_URL:-}" ] && ok "checkout URL set" || miss "POLAR_ORG_ID is set but POLAR_CHECKOUT_URL is empty: unlicensed users are locked with nowhere to buy" "fill in POLAR_CHECKOUT_URL, or leave POLAR_ORG_ID empty until the store exists (empty = licensing off)"
else info "POLAR_ORG_ID empty: licensing off"; fi
git -C "$ROOT" check-ignore -q .polar-token 2>/dev/null && ok ".polar-token is git-ignored" || miss ".polar-token is not git-ignored" "echo .polar-token >> .gitignore"
if git -C "$ROOT" ls-files --error-unmatch .polar-token >/dev/null 2>&1; then miss ".polar-token is COMMITTED" "git rm --cached .polar-token, then revoke the token in Polar and make a new one"; fi
if git -C "$ROOT" grep -qE 'polar_oat_[A-Za-z0-9]{10,}' 2>/dev/null; then miss "a Polar access token is in tracked files" "remove it, revoke it in Polar, make a new one"; fi

echo; echo "$P ok, $F to fix"
[ "$F" = 0 ]
