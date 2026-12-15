#!/usr/bin/env bash
# verify-bundle.sh: can this built app actually update itself and license?
# Each failure here is SILENT in the field:
#   framework missing           -> dyld kills the app at launch, no log line
#   rpath missing               -> same; `swift build` never notices
#   a nested piece unsigned     -> notarization rejects the whole upload
#   feed key missing/wrong      -> the app runs and never updates, forever
#
#   packaging/verify-bundle.sh [path/to/App.app]
source "$(dirname "$0")/lib.sh"
set +e
TARGET="${1:-$APP}"
PLIST="$TARGET/Contents/Info.plist"
EXE="$TARGET/Contents/MacOS/$(plist_value "$PLIST" CFBundleExecutable)"
FW="$TARGET/Contents/Frameworks/Sparkle.framework"
FAILED=0
ok()   { printf '  ok   %s\n' "$1"; }
bad()  { printf '  FAIL %s\n' "$1"; FAILED=1; }
info() { printf '  --   %s\n' "$1"; }

echo "==> Verifying $TARGET"
[ -d "$TARGET" ] || { echo "not found: $TARGET" >&2; exit 2; }
[ -x "$EXE" ] && ok "executable $(basename "$EXE")" || bad "CFBundleExecutable does not name an executable in Contents/MacOS"

[ "$(plist_value "$PLIST" CFBundleIdentifier)" = "$BUNDLE_ID" ] && ok "bundle id $BUNDLE_ID" || bad "bundle id is '$(plist_value "$PLIST" CFBundleIdentifier)', release.env says $BUNDLE_ID"
[ "$(plist_value "$PLIST" CFBundleVersion)" = "$BUILD_NUMBER" ] && ok "CFBundleVersion $BUILD_NUMBER" || bad "CFBundleVersion is '$(plist_value "$PLIST" CFBundleVersion)', release.env says $BUILD_NUMBER"
[ "$(plist_value "$PLIST" CFBundleShortVersionString)" = "$MARKETING_VERSION" ] && ok "version $MARKETING_VERSION" || bad "CFBundleShortVersionString is '$(plist_value "$PLIST" CFBundleShortVersionString)', release.env says $MARKETING_VERSION"

# SwiftPM command-line builds generate a Bundle.module that only looks at the
# .app ROOT and the developer's own build folder. Resource bundles live in
# Contents/Resources (at the root they break the signature), so on a customer's
# Mac the first Bundle.module access is a fatalError. Xcode builds generate an
# accessor that looks in Contents/Resources and are fine.
if [ -f "$EXE" ] && grep -c -a >/dev/null 'could not load resource bundle: from' "$EXE"; then
  if [ "${ALLOW_SPM_BUNDLE_MODULE:-0}" = 1 ]; then
    info "the binary has SwiftPM's Bundle.module accessor (ALLOW_SPM_BUNDLE_MODULE=1: you checked it is never reached)"
  else
    bad "the binary uses SwiftPM's Bundle.module, which crashes on customers' Macs: use Bundle.appResources(\"<Package>_<Target>\") (templates/swift/ResourceBundle.swift) in your code, or build with Xcode if a dependency uses it (references/release-pipeline.md)"
  fi
fi

if otool -L "$EXE" 2>/dev/null | grep -c >/dev/null "Sparkle.framework"; then
  [ -d "$FW" ] && ok "Sparkle.framework embedded" || bad "the app links Sparkle but Contents/Frameworks/Sparkle.framework is missing"
  if otool -L "$EXE" | grep -c >/dev/null "@rpath/Sparkle.framework"; then
    otool -l "$EXE" | grep -A2 LC_RPATH | grep -c >/dev/null "@executable_path/../Frameworks\|@loader_path/../Frameworks" \
      && ok "rpath @executable_path/../Frameworks" \
      || bad "no LC_RPATH @executable_path/../Frameworks (SwiftPM: add the -rpath linker flag)"
  fi
  if [ -d "$FW" ]; then
    V="$(readlink "$FW/Versions/Current" 2>/dev/null || echo B)"
    for piece in Updater.app Autoupdate XPCServices/Downloader.xpc XPCServices/Installer.xpc; do
      p="$FW/Versions/$V/$piece"
      [ -e "$p" ] || { bad "Sparkle piece missing: $piece"; continue; }
      codesign --verify --strict "$p" >/dev/null 2>&1 && ok "signed: $piece" || bad "not signed / invalid: $piece"
    done
  fi
  FEED="$(plist_value "$PLIST" SUFeedURL)"
  case "$FEED" in
    https://*) ok "SUFeedURL $FEED" ;;
    "") bad "SUFeedURL missing: the app never checks for updates" ;;
    *) bad "SUFeedURL is not https: $FEED (Sparkle refuses insecure feeds)" ;;
  esac
  [ -n "$FEED_URL" ] && [ "$FEED" != "$FEED_URL" ] && bad "SUFeedURL differs from release.env FEED_URL ($FEED_URL)"
  KEY="$(plist_value "$PLIST" SUPublicEDKey)"
  if [ -z "$KEY" ]; then bad "SUPublicEDKey missing: Sparkle can't verify any update"
  elif [ "${#KEY}" -ne 44 ]; then bad "SUPublicEDKey is not a 44-character base64 Ed25519 key: $KEY"
  else ok "SUPublicEDKey $KEY"; fi
  [ "$(plist_value "$PLIST" SUEnableAutomaticChecks)" = "true" ] && ok "SUEnableAutomaticChecks" || info "SUEnableAutomaticChecks not true (Sparkle will ask the user on the 2nd launch)"
else
  info "the app does not link Sparkle (no auto-updates)"
fi

codesign --verify --deep --strict "$TARGET" >/dev/null 2>&1 && ok "codesign --verify --deep --strict" || { bad "codesign verification failed"; codesign --verify --deep --strict --verbose=2 "$TARGET" 2>&1 | sed 's/^/       /'; }
if codesign -dv "$TARGET" 2>&1 | grep -c >/dev/null "Signature=adhoc"; then
  info "ad-hoc signed (fine for local tests; releases need Developer ID)"
else
  codesign -dv "$TARGET" 2>&1 | grep -c >/dev/null "flags=.*runtime" && ok "hardened runtime" || bad "no hardened runtime (notarization will reject it)"
  xcrun stapler validate "$TARGET" >/dev/null 2>&1 && ok "notarization ticket stapled" || info "no stapled ticket yet (normal before notarize.sh)"
fi

ORG="$(plist_value "$PLIST" PolarOrganizationID)"
if [ -n "$ORG" ]; then
  ok "Polar org id present"
  [ -n "$(plist_value "$PLIST" PolarCheckoutURL)" ] && ok "Polar checkout URL present (license gate armed)" || info "no PolarCheckoutURL: the license gate stays OFF (fails open)"
  [ "$(plist_value "$PLIST" PolarEnvironment)" = sandbox ] && info "Polar SANDBOX: real customers' keys are refused (publish.sh won't release this)"
else
  info "no PolarOrganizationID: licensing off"
fi

echo
[ "$FAILED" = 0 ] && echo "==> Bundle OK" || echo "==> Bundle NOT shippable: see FAIL lines" >&2
exit "$FAILED"
