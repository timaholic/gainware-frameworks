#!/usr/bin/env bash
# make-pkg.sh: a branded, step-through Installer package (.pkg), signed with
# Developer ID INSTALLER, notarized and stapled.
# Output: <scratch>/dist/<App>-<version>.pkg
#
# Use it for: plugins (AU/VST3/CLAP), apps with helpers or several bundles,
# or any app whose buyers expect "double-click the installer". (For a plain
# app, the DMG from make-dmg.sh is simpler; Sparkle updates always use the DMG.)
#
#   packaging/make-pkg.sh
#   SIGNING_MODE=adhoc packaging/make-pkg.sh    # unsigned local preview of the installer UI
#
# What gets installed: PKG_PAYLOAD in release.env, one "source => folder" per
# line (source relative to the scratch build dir or absolute). Default: the app.
#   PKG_PAYLOAD="MyApp.app => /Applications"
#   PKG_PAYLOAD="MyPlugin.component => /Library/Audio/Plug-Ins/Components
#   MyPlugin.vst3 => /Library/Audio/Plug-Ins/VST3"
#
# Branding (packaging/installer/, all optional but all-or-nothing per file):
#   background.png   600x400 transparent PNG, logo bottom-left
#                    (swift packaging/make-installer-art.swift logo.png)
#   welcome.html     first page          (template: templates/installer/welcome.html)
#   license.html     the EULA, with Agree / Disagree (see references/installer-and-eula.md)
#   conclusion.html  last page
#
# Traps handled here (each one shipped broken at least once somewhere):
#   * relocatable bundles: Installer "updates" a stray copy elsewhere on disk
#     instead of installing to the folder you chose -> BundleIsRelocatable=false
#   * a .pkg installs as root: an app in /Applications ends up root-owned and
#     Finder asks for an admin password to trash it -> postinstall chowns
#     apps back to the logged-in user (plugins in /Library stay root's)
#   * no darkAqua background: the logo vanishes in Dark Mode
#   * executable bits: never strip them (Sparkle's Autoupdate isn't in MacOS/)
#   * productsign needs the Developer ID INSTALLER certificate, not Application
source "$(dirname "$0")/lib.sh"

RES="$PACKAGING_DIR/installer"
PKG="$DIST_DIR/$APP_SLUG-$MARKETING_VERSION.pkg"
PKG_ID_BASE="${PKG_ID:-$BUNDLE_ID}"
PAYLOAD="${PKG_PAYLOAD:-$APP_NAME.app => /Applications}"
case "$MARKETING_VERSION" in *[!0-9A-Za-z.+-]*) die "MARKETING_VERSION has characters a package version can't carry";; esac

INSTALLER_ID="${DEVELOPER_ID_INSTALLER:-}"
if [ "$SIGNING_MODE" != "adhoc" ] && [ -z "$INSTALLER_ID" ]; then
  INSTALLER_ID="$(security find-identity -v | grep -m1 'Developer ID Installer' | sed -E 's/.*"(.*)"/\1/' || true)"
  [ -n "$INSTALLER_ID" ] || die "no 'Developer ID Installer' certificate. Create it in Xcode > Settings > Accounts > Manage Certificates (references/apple-developer.md)."
fi

xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'; }
shq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }   # single-quote for sh
WORK="$(mktemp -d "${TMPDIR}gmf.XXXXXX")"; trap 'rm -rf "$WORK"' EXIT

# ---- one component package per payload line
REFS=""; CHOICES=""; i=0
while IFS= read -r line; do
  line="$(printf '%s' "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [ -z "$line" ] && continue
  src="${line%%=>*}"; dest="${line#*=>}"
  src="$(printf '%s' "$src" | sed 's/[[:space:]]*$//')"; dest="$(printf '%s' "$dest" | sed 's/^[[:space:]]*//')"
  case "$src" in /*) ;; *) src="$BUILD_DIR/$src" ;; esac
  [ -e "$src" ] || die "payload not found: $src"
  i=$((i + 1)); id="$PKG_ID_BASE.pkg$i"; name="$(basename "$src")"
  say "Component $i: $name -> $dest"
  if [ "$SIGNING_MODE" != "adhoc" ]; then
    codesign --verify --deep --strict "$src" || die "$name is not validly signed (sign it with Developer ID first)"
    case "$name" in *.app) xcrun stapler validate "$src" >/dev/null 2>&1 || warn "$name has no stapled ticket: run notarize.sh first so it opens offline" ;; esac
  fi
  STAGE="$WORK/stage$i"; mkdir -p "$STAGE"
  ditto "$src" "$STAGE/$name"          # ditto keeps signatures, symlinks, xattrs
  xattr -dr com.apple.quarantine "$STAGE" 2>/dev/null || true
  pkgbuild --analyze --root "$STAGE" "$WORK/c$i.plist" >/dev/null
  # The key may be missing from --analyze output (newer macOS), so add it.
  python3 -I - "$WORK/c$i.plist" <<'PY'
import plistlib, sys
p = sys.argv[1]; items = plistlib.load(open(p, "rb"))
for item in items: item["BundleIsRelocatable"] = False
plistlib.dump(items, open(p, "wb"))
PY
  SCRIPTS=()
  if [ "$dest" = "/Applications" ]; then
    mkdir -p "$WORK/scripts$i"
    cat > "$WORK/scripts$i/postinstall" <<POST
#!/bin/sh
# Hand the app to the logged-in user (Installer runs as root).
APP="\${3%/}/Applications/"$(shq "$name")
U="\$(/usr/bin/stat -f%Su /dev/console 2>/dev/null || true)"
if [ -d "\$APP" ] && [ -n "\$U" ] && [ "\$U" != root ] && [ "\$U" != _mbsetupuser ]; then
  /usr/sbin/chown -R "\$U:staff" "\$APP" || true
fi
exit 0
POST
    chmod +x "$WORK/scripts$i/postinstall"; SCRIPTS=(--scripts "$WORK/scripts$i")
  fi
  pkgbuild --root "$STAGE" --install-location "$dest" --component-plist "$WORK/c$i.plist" \
           --identifier "$id" --version "$MARKETING_VERSION" ${SCRIPTS[@]+"${SCRIPTS[@]}"} "$WORK/c$i.pkg" >/dev/null
  REFS="$REFS    <pkg-ref id=\"$id\" version=\"$MARKETING_VERSION\" onConclusion=\"none\">c$i.pkg</pkg-ref>
"
  CHOICES="$CHOICES        <pkg-ref id=\"$id\"/>
"
done <<< "$PAYLOAD"
[ "$i" -gt 0 ] || die "PKG_PAYLOAD is empty"

# ---- Distribution: title, branding, macOS floor, the components
PANES=""
[ -f "$RES/background.png" ] && PANES="$PANES    <background file=\"background.png\" mime-type=\"image/png\" alignment=\"bottomleft\" scaling=\"none\"/>
    <background-darkAqua file=\"background.png\" mime-type=\"image/png\" alignment=\"bottomleft\" scaling=\"none\"/>
"
for p in welcome license conclusion; do
  [ -f "$RES/$p.html" ] || continue
  grep -c >/dev/null "__[A-Z_]*__" "$RES/$p.html" && die "installer/$p.html still has __PLACEHOLDERS__"
  PANES="$PANES    <$p file=\"$p.html\" mime-type=\"text/html\"/>
"
done
[ -f "$RES/license.html" ] || warn "no installer/license.html: the installer shows no EULA (references/installer-and-eula.md)"
# Which Macs may install: a native SwiftPM build runs only on this Mac's
# architecture (the others would install an app that can't run). Override with PKG_ARCHS.
ARCH="${PKG_ARCHS:-arm64,x86_64}"
[ -z "${PKG_ARCHS:-}" ] && [ "$BUILD_SYSTEM" = spm ] && [ "${UNIVERSAL:-0}" = 0 ] && ARCH="$(uname -m)"
cat > "$WORK/distribution.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="1">
    <title>$(xml "$APP_NAME $MARKETING_VERSION")</title>
$PANES    <options customize="never" require-scripts="false" hostArchitectures="$ARCH"/>
    <domains enable_localSystem="true"/>
    <volume-check>
        <allowed-os-versions><os-version min="${MACOS_MIN:-13.0}"/></allowed-os-versions>
    </volume-check>
    <choices-outline><line choice="default"/></choices-outline>
    <choice id="default" visible="false">
$CHOICES    </choice>
$REFS</installer-gui-script>
EOF

say "productbuild"
RESARGS=(); [ -d "$RES" ] && RESARGS=(--resources "$RES")
rm -f "$PKG"
productbuild --distribution "$WORK/distribution.xml" ${RESARGS[@]+"${RESARGS[@]}"} --package-path "$WORK" "$WORK/unsigned.pkg" >/dev/null

if [ "$SIGNING_MODE" = "adhoc" ]; then
  mv "$WORK/unsigned.pkg" "$PKG"
  say "Unsigned preview: $PKG  (open it to check the pages and logo; don't ship it)"
  exit 0
fi

say "productsign: $INSTALLER_ID"
productsign --sign "$INSTALLER_ID" --timestamp "$WORK/unsigned.pkg" "$PKG"
: "${NOTARY_PROFILE:?NOTARY_PROFILE missing from release.env}"
say "Notarizing the installer"
xcrun notarytool submit "$PKG" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 | tee "$TMPDIR/pkg-notary.txt" || true
grep -c >/dev/null "status: Accepted" "$TMPDIR/pkg-notary.txt" || die "the installer was not accepted by notarization"
xcrun stapler staple "$PKG"

say "Checking"
pkgutil --check-signature "$PKG" | head -5
spctl -a -vvv -t install "$PKG" 2>&1 | head -3
EXP="$WORK/expanded"; pkgutil --expand "$PKG" "$EXP"
for f in "$EXP"/*.pkg/PackageInfo; do
  rel="$(xmllint --xpath 'count(//relocate/bundle)' "$f" 2>/dev/null || echo 0)"
  [ "$rel" = 0 ] || die "a component is still relocatable ($f)"
done
say "Installer: $PKG ($(du -h "$PKG" | awk '{print $1}'))"
note "Buyers' download: packaging/polar-upload.sh \"$PKG\""
