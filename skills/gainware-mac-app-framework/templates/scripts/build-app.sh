#!/usr/bin/env bash
# build-app.sh: build and sign <scratch>/build/<App>.app.
#
#   packaging/build-app.sh                       # Developer ID (DEVELOPER_ID_APP)
#   SIGNING_MODE=adhoc packaging/build-app.sh    # ad-hoc, for local runs/tests
#   UNIVERSAL=1 packaging/build-app.sh           # arm64 + x86_64 (SwiftPM; needs Xcode.app)
#
# BUILD_SYSTEM=spm   : plain SwiftPM. SwiftPM has no idea what an app bundle
#                      is, so this script IS the "Archive" step: binary +
#                      Info.plist + resources + Sparkle.framework, signed
#                      inside-out.
# BUILD_SYSTEM=xcode : xcodebuild archive + export (Developer ID), or a plain
#                      Release build when ad-hoc. Xcode embeds and signs
#                      Sparkle itself.
# The version comes ONLY from release.env.
source "$(dirname "$0")/lib.sh"

# A relative ENTITLEMENTS is relative to the project. Set but missing stops the
# build: signing without them silently breaks microphone, camera and the like.
if [ -n "${ENTITLEMENTS:-}" ]; then
  case "$ENTITLEMENTS" in /*) ;; *) ENTITLEMENTS="$ROOT/$ENTITLEMENTS" ;; esac
  [ -f "$ENTITLEMENTS" ] || die "ENTITLEMENTS not found: $ENTITLEMENTS"
else ENTITLEMENTS="$PACKAGING_DIR/app.entitlements"; fi
if [ "$SIGNING_MODE" != "adhoc" ]; then
  [ -n "${DEVELOPER_ID_APP:-}" ] || die "DEVELOPER_ID_APP is empty in release.env (or use SIGNING_MODE=adhoc for a local build)"
fi

# =========================================================================== Xcode
if [ "$BUILD_SYSTEM" = "xcode" ]; then
  if [[ "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* ]] && [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  fi
  if [ -n "${XCODE_WORKSPACE:-}" ]; then CONTAINER=(-workspace "$ROOT/$XCODE_WORKSPACE")
  else CONTAINER=(-project "$ROOT/${XCODE_PROJECT:?set XCODE_PROJECT or XCODE_WORKSPACE in release.env}")
  fi
  SCHEME="${XCODE_SCHEME:?set XCODE_SCHEME in release.env}"
  COMMON=("${CONTAINER[@]}" -scheme "$SCHEME" -configuration Release
          -derivedDataPath "$DD_DIR" -clonedSourcePackagesDirPath "$XC_PKG_DIR"
          MARKETING_VERSION="$MARKETING_VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER")
  rm -rf "$APP"
  if [ "$SIGNING_MODE" = "adhoc" ]; then
    say "xcodebuild build (ad-hoc)"
    xcodebuild "${COMMON[@]}" CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
               ENABLE_HARDENED_RUNTIME=NO build | tail -5
    BUILT="$DD_DIR/Build/Products/Release/$APP_NAME.app"
    [ -d "$BUILT" ] || die "no $APP_NAME.app under $DD_DIR/Build/Products/Release (does the product name match APP_NAME?)"
    ditto "$BUILT" "$APP"
  else
    ARCHIVE="$BUILD_DIR/$APP_SLUG.xcarchive"
    EXPORT="$BUILD_DIR/export"
    rm -rf "$ARCHIVE" "$EXPORT"
    say "xcodebuild archive"
    xcodebuild "${COMMON[@]}" -archivePath "$ARCHIVE" archive | tail -5
    OPTS_SRC="$PACKAGING_DIR/ExportOptions.plist"
    [ -f "$OPTS_SRC" ] || die "missing $OPTS_SRC (copy templates/ExportOptions.plist)"
    # teamID comes from TEAM_ID in release.env (a placeholder left in the file
    # fails the export with an obscure "No Team Found").
    OPTS="$BUILD_DIR/ExportOptions.plist"; cp "$OPTS_SRC" "$OPTS"
    if [ -n "${TEAM_ID:-}" ]; then /usr/libexec/PlistBuddy -c "Set :teamID $TEAM_ID" "$OPTS"
    else
      case "$(plist_value "$OPTS" teamID)" in ""|YOUR_TEAM_ID) die "set TEAM_ID in release.env (your 10-character Apple team id)";; esac
    fi
    say "xcodebuild -exportArchive (Developer ID)"
    xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT" \
               -exportOptionsPlist "$OPTS" | tail -5
    [ -d "$EXPORT/$APP_NAME.app" ] || die "export produced no $APP_NAME.app"
    ditto "$EXPORT/$APP_NAME.app" "$APP"
  fi
  codesign --verify --deep --strict "$APP" || die "the exported app does not verify"
  say "Built $APP"
  note "Version $(plist_value "$APP/Contents/Info.plist" CFBundleShortVersionString) (build $(plist_value "$APP/Contents/Info.plist" CFBundleVersion))"
  exit 0
fi

# =========================================================================== SwiftPM
PRODUCT="${SPM_PRODUCT:-$APP_NAME}"
cd "$ROOT"   # swift build looks for Package.swift in the current folder
if [ -n "${UNIVERSAL:-}" ] && [ "${UNIVERSAL}" != 0 ]; then
  # Two --arch flags route SwiftPM through XCBuild, which ships only in Xcode.app.
  if [[ "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* ]] && [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  fi
  say "swift build (universal: arm64 + x86_64)"
  swift build -c release --product "$PRODUCT" --scratch-path "$SPM_DIR" --arch arm64 --arch x86_64
  BIN_DIR="$SPM_DIR/apple/Products/Release"
else
  say "swift build (native: $(uname -m))"
  swift build -c release --product "$PRODUCT" --scratch-path "$SPM_DIR"
  BIN_DIR="$(swift build -c release --product "$PRODUCT" --scratch-path "$SPM_DIR" --show-bin-path)"
fi
BUILT="$BIN_DIR/$PRODUCT"
[ -x "$BUILT" ] || die "the build produced no executable at $BUILT"

say "Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

PLIST_SRC="$(source_plist)"
[ -n "$PLIST_SRC" ] || die "no Info.plist template at packaging/Info.plist (copy templates/Info.plist from the skill)"
# Placeholders: __VERSION__ __BUILD__ __BUNDLE_ID__ __EXECUTABLE__ __APP_NAME__
# __MACOS_MIN__ __FEED_URL__ __SPARKLE_PUBLIC_ED_KEY__ __UPDATE_CHECK_INTERVAL__
# __POLAR_ORG_ID__ __POLAR_CHECKOUT_URL__ __POLAR_PORTAL_URL__
# __POLAR_ACCEPTED_BENEFIT_IDS__ __POLAR_ENV__
# Values are XML-escaped: a checkout URL with "&" would otherwise break the plist.
P__VERSION__="$MARKETING_VERSION" P__BUILD__="$BUILD_NUMBER" P__BUNDLE_ID__="$BUNDLE_ID" \
P__EXECUTABLE__="$PRODUCT" P__APP_NAME__="$APP_NAME" P__MACOS_MIN__="${MACOS_MIN:-13.0}" \
P__FEED_URL__="${FEED_URL:-}" P__SPARKLE_PUBLIC_ED_KEY__="${SPARKLE_PUBLIC_ED_KEY:-}" \
P__UPDATE_CHECK_INTERVAL__="${UPDATE_CHECK_INTERVAL:-86400}" \
P__POLAR_ORG_ID__="${POLAR_ORG_ID:-}" P__POLAR_CHECKOUT_URL__="${POLAR_CHECKOUT_URL:-}" \
P__POLAR_PORTAL_URL__="${POLAR_PORTAL_URL:-}" P__POLAR_ACCEPTED_BENEFIT_IDS__="${POLAR_ACCEPTED_BENEFIT_IDS:-}" \
P__POLAR_ENV__="${POLAR_ENV:-production}" \
python3 -I - "$PLIST_SRC" "$APP/Contents/Info.plist" <<'PY'
import html, os, sys
src, dst = sys.argv[1], sys.argv[2]
text = open(src).read()
for name, value in os.environ.items():
    if name.startswith("P__") and name.endswith("__"):
        text = text.replace(name[1:], html.escape(value.strip(), quote=True))
open(dst, "w").write(text)
PY
if grep -q "__[A-Z_]*__" "$APP/Contents/Info.plist"; then
  die "unfilled placeholders in Info.plist: $(grep -o '__[A-Z_]*__' "$APP/Contents/Info.plist" | sort -u | tr '\n' ' ')"
fi
plutil -lint -s "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

cp "$BUILT" "$APP/Contents/MacOS/$PRODUCT"
chmod +x "$APP/Contents/MacOS/$PRODUCT"

# SwiftPM resource bundles (Bundle.module) belong in Contents/Resources. At the
# bundle root they break the code signature ("unsealed contents").
for b in "$BIN_DIR"/*.bundle; do
  [ -d "$b" ] || continue
  cp -R "$b" "$APP/Contents/Resources/"
  note "resources: $(basename "$b")"
done

# App icon: packaging/AppIcon.icns, or built from packaging/icon-1024.png.
if [ -f "$PACKAGING_DIR/AppIcon.icns" ]; then
  cp "$PACKAGING_DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
elif [ -f "$PACKAGING_DIR/icon-1024.png" ]; then
  ICONSET="$TMPDIR/AppIcon.iconset"; rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z "$s" "$s" "$PACKAGING_DIR/icon-1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2)); sips -z "$d" "$d" "$PACKAGING_DIR/icon-1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
  rm -rf "$ICONSET"
fi

# Sparkle.framework. SwiftPM delivers it as a binary artifact. The binary links
# @rpath/Sparkle.framework, and Package.swift must add the rpath
# @executable_path/../Frameworks. Miss either and the app dies in dyld at
# launch, before its first log line. cp -R (never -L) keeps the framework's
# symlinks.
if otool -L "$BUILT" | grep -c >/dev/null "Sparkle.framework"; then
  FW="$(find "$SPM_DIR/artifacts" -type d -path '*macos*' -name Sparkle.framework 2>/dev/null | head -1)"
  [ -d "$FW" ] || die "the binary links Sparkle but Sparkle.framework is not under $SPM_DIR/artifacts (swift package resolve --scratch-path \"$SPM_DIR\")"
  cp -R "$FW" "$APP/Contents/Frameworks/Sparkle.framework"
  note "embedded Sparkle.framework"
fi

# Files from external or synced drives can carry Finder info / resource forks,
# which codesign rejects as "detritus".
xattr -cr "$APP" 2>/dev/null || true

# ---- Sign, inside-out. Never --deep to sign: it stamps the app's entitlements
# onto Sparkle's XPC services and helpers.
if [ "$SIGNING_MODE" = "adhoc" ]; then
  say "Signing ad-hoc (local use only)"
  # No hardened runtime ad-hoc: library validation would refuse to load
  # Sparkle (no Team ID to match).
  SIGN=(--force --sign -)
  APP_SIGN=(--force --sign -)
else
  say "Signing: $DEVELOPER_ID_APP (hardened runtime)"
  SIGN=(--force --options runtime --timestamp --sign "$DEVELOPER_ID_APP")
  APP_SIGN=(--force --options runtime --timestamp --sign "$DEVELOPER_ID_APP")
  if [ -f "$ENTITLEMENTS" ]; then APP_SIGN+=(--entitlements "$ENTITLEMENTS"); else warn "no packaging/app.entitlements: signing without entitlements"; fi
fi

SP="$APP/Contents/Frameworks/Sparkle.framework"
if [ -d "$SP" ]; then
  V="$(readlink "$SP/Versions/Current" 2>/dev/null || echo B)"
  for piece in XPCServices/Downloader.xpc XPCServices/Installer.xpc Autoupdate Updater.app; do
    p="$SP/Versions/$V/$piece"
    [ -e "$p" ] || die "Sparkle piece missing: $piece"
    if [ "$piece" = "XPCServices/Downloader.xpc" ]; then
      codesign "${SIGN[@]}" --preserve-metadata=entitlements "$p"   # keeps its own sandbox entitlement
    else
      codesign "${SIGN[@]}" "$p"
    fi
  done
  codesign "${SIGN[@]}" "$SP"
  note "signed Sparkle.framework and its 4 helpers"
fi
# Any other embedded frameworks/dylibs.
find "$APP/Contents/Frameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) ! -name Sparkle.framework -print0 2>/dev/null |
  while IFS= read -r -d '' f; do codesign "${SIGN[@]}" "$f"; note "signed $(basename "$f")"; done

codesign "${APP_SIGN[@]}" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

say "Built $APP"
note "Version $MARKETING_VERSION (build $BUILD_NUMBER)  signed: ${SIGNING_MODE:-Developer ID}"
note "Next: packaging/verify-bundle.sh"
