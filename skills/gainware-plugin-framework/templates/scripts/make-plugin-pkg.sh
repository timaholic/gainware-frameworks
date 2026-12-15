#!/usr/bin/env bash
# make-plugin-pkg.sh: the branded plugin installer. One .pkg with a checkbox
# per format the project ships (AU, VST3, VST2, CLAP, AAX, standalone app),
# each with a Location pop-up (the standard folder, or one the buyer picks),
# the developer's logo, welcome page, EULA and finish page, plus an
# uninstaller. Signed with Developer ID INSTALLER, notarized and stapled.
# Output: <scratch>/dist/<Product>-<version>.pkg
#
#   packaging/make-plugin-pkg.sh
#   SIGNING_MODE=adhoc packaging/make-plugin-pkg.sh   # unsigned preview of the installer UI
#
# Run sign-plugins.sh first: this installs the signed copies in <scratch>/signed/.
#
# Branding (packaging/installer/, each file optional):
#   background.png   600x400 transparent PNG, logo bottom-left
#                    (swift packaging/make-installer-art.swift logo.png)
#   welcome.html  license.html (the EULA, Agree/Disagree)  conclusion.html
#
# Traps handled here:
#   * relocatable bundles: Installer "updates" a stray copy of the plugin
#     somewhere else (a build folder, a backup drive) and the plugin folder
#     stays empty -> BundleIsRelocatable=false on every component
#   * stale files and duplicates: installing over an older bundle merges
#     folders, and a bundle left in last time's custom folder is a second copy
#     the host may load -> preinstall removes exactly the old bundle of the
#     same name in the target folder ($2) and where the location record says
#     the previous install put it
#   * custom folders: Installer passes the folder picked in Customize as $2;
#     postinstall records it so the uninstaller removes the right copy
#   * extras (presets) are never deleted first: users may have saved files there
#   * AU hosts cache components: Logic shows the old version (or none) until
#     the AU registrar restarts -> postinstall restarts it
#   * the standalone app installs root-owned -> postinstall gives it to the user
#   * no darkAqua background: the logo vanishes in Dark Mode
#   * productsign needs the Developer ID INSTALLER certificate, not Application
source "$(dirname "$0")/lib.sh"

RES="$PACKAGING_DIR/installer"
ARCH="${PKG_ARCHS:-arm64,x86_64}"

INSTALLER_ID="${DEVELOPER_ID_INSTALLER:-}"
if [ "$SIGNING_MODE" != "adhoc" ] && [ -z "$INSTALLER_ID" ]; then
  INSTALLER_ID="$(security find-identity -v | grep -m1 'Developer ID Installer' | sed -E 's/.*"(.*)"/\1/' || true)"
  [ -n "$INSTALLER_ID" ] || die "no 'Developer ID Installer' certificate. Create it in Xcode > Settings > Accounts > Manage Certificates (references/apple-developer.md)."
fi

xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'; }
shq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }   # single-quote for sh

WORK="$(mktemp -d "${TMPDIR}gmf.XXXXXX")"; trap 'rm -rf "$WORK"' EXIT
REFS=""; OUTLINE=""; CHOICES=""; IDS=()

SUPPORT="/Library/Application Support/$VENDOR/$PRODUCT_NAME"
# Where each format really went (the default folder or the one the buyer
# picked), one "key<TAB>path" line per format. The next installer's preinstall
# and the uninstaller read it, so a custom folder is never left behind.
RECORD="$SUPPORT/install-locations.txt"
UNINSTALL_LINES=""

# component <key> <title> <source> <dest folder> <kind: format|extra>
component() {
  local key="$1" title="$2" src="$3" dest="$4" kind="$5"
  local id="$BUNDLE_ID.$key" name stage scripts custom=0
  name="$(basename "$src")"
  [ -e "$src" ] || die "$title: not found at $src (run sign-plugins.sh)"
  if [ "$SIGNING_MODE" != "adhoc" ] && [ -d "$src/Contents" ]; then
    codesign --verify --deep --strict "$src" 2>/dev/null || die "$name is not validly signed (run sign-plugins.sh)"
  fi
  [ "$kind" = format ] && format_custom "$key" && custom=1
  say "Component: $title -> $dest/$name$([ "$custom" = 1 ] && echo '  (folder can be changed in Customize)')"
  stage="$WORK/stage-$key"; scripts="$WORK/scripts-$key"; mkdir -p "$stage" "$scripts"
  ditto "$src" "$stage/$name"
  xattr -dr com.apple.quarantine "$stage" 2>/dev/null || true
  pkgbuild --analyze --root "$stage" "$WORK/$key.plist" >/dev/null
  python3 -I - "$WORK/$key.plist" <<'PY'
import plistlib, sys
p = sys.argv[1]; items = plistlib.load(open(p, "rb"))
for item in items: item["BundleIsRelocatable"] = False
plistlib.dump(items, open(p, "wb"))
PY
  local qname qkey qrec
  qname="$(shq "$name")"; qkey="$(shq "$key")"; qrec="$(shq "$RECORD")"
  if [ "$kind" = format ]; then
    # Installer passes the folder this component installs into as $2: the
    # default, or the one the buyer picked in Customize. $3 is the volume.
    cat > "$scripts/preinstall" <<PRE
#!/bin/sh
# Remove the previous copy of exactly this bundle, so no stale files survive:
# the one in the folder being installed into, and the one a previous install
# put in another folder (from the location record).
NAME=$qname
REC="\${3%/}"$qrec
rm_bundle() { case "\$1" in /*/"\$NAME") [ -e "\$1" ] && /bin/rm -rf "\$1" ;; esac; }
rm_bundle "\${2%/}/\$NAME"
if [ -f "\$REC" ]; then
  OLD="\$(/usr/bin/awk -F '\t' -v k=$qkey '\$1 == k { p = \$2 } END { print p }' "\$REC")"
  [ -n "\$OLD" ] && rm_bundle "\$OLD"
fi
exit 0
PRE
    { cat <<POST
#!/bin/sh
NAME=$qname
REC="\${3%/}"$qrec
DEST="\${2%/}/\$NAME"
# Record where this format went, replacing the previous line for it.
/bin/mkdir -p "\$(/usr/bin/dirname "\$REC")"
{ [ -f "\$REC" ] && /usr/bin/awk -F '\t' -v k=$qkey '\$1 != k' "\$REC"; printf '%s\t%s\n' $qkey "\$DEST"; } > "\$REC.new" && /bin/mv -f "\$REC.new" "\$REC"
POST
      case "$key" in
        au) echo '# Make AU hosts see the new component without a restart.'
            echo '/usr/bin/killall -9 AudioComponentRegistrar >/dev/null 2>&1 || true' ;;
        app) echo '# Installer runs as root: hand the app to the logged-in user.'
             echo 'U="$(/usr/bin/stat -f%Su /dev/console 2>/dev/null || true)"'
             echo 'if [ -d "$DEST" ] && [ -n "$U" ] && [ "$U" != root ] && [ "$U" != _mbsetupuser ]; then /usr/sbin/chown -R "$U:staff" "$DEST" || true; fi' ;;
      esac
      echo 'exit 0'; } > "$scripts/postinstall"
    UNINSTALL_LINES="${UNINSTALL_LINES}remove $qkey $(shq "$dest/$name") $qname
"
  else
    # Extras (presets, docs) are installed over in place, never deleted first:
    # a folder of factory presets may also hold presets the user saved there.
    printf '#!/bin/sh\nexit 0\n' > "$scripts/preinstall"
    printf '#!/bin/sh\nexit 0\n' > "$scripts/postinstall"
    # The uninstaller gets the exact list of files, for the same reason.
    if [ "$key" != uninstaller ]; then
      local list
      list="$(cd "$stage" && { find . -mindepth 1 ! -type d | sed 's|^\./|f |'; find . -mindepth 1 -depth -type d | sed 's|^\./|d |'; })"
      UNINSTALL_LINES="${UNINSTALL_LINES}remove_extra $(shq "$dest") $qname <<'GMF_FILES'
$list
GMF_FILES
"
    fi
  fi
  chmod +x "$scripts/preinstall" "$scripts/postinstall"
  pkgbuild --root "$stage" --install-location "$dest" --component-plist "$WORK/$key.plist" \
           --scripts "$scripts" --identifier "$id" --version "$MARKETING_VERSION" "$WORK/$key.pkg" >/dev/null
  REFS="$REFS    <pkg-ref id=\"$id\" version=\"$MARKETING_VERSION\" onConclusion=\"none\">$key.pkg</pkg-ref>
"
  OUTLINE="$OUTLINE        <line choice=\"$key\"/>
"
  if [ "$kind" = format ]; then
    local desc="Installs $name in $dest." loc=""
    if [ "$custom" = 1 ]; then
      loc=" customLocation=\"$(xml "$dest")\""
      case "$key" in
        au)  desc="$desc Logic, GarageBand and other AU hosts only look in this folder: keep it unless your host scans another." ;;
        aax) desc="$desc Pro Tools only looks in this folder: keep it unless you know you need another." ;;
        app) desc="$desc Click the location to pick another folder." ;;
        *)   desc="$desc Click the location to pick another folder, then add that folder to your DAW's plugin folders." ;;
      esac
    fi
    CHOICES="$CHOICES    <choice id=\"$key\" title=\"$(xml "$title")\" description=\"$(xml "$desc")\" start_selected=\"true\"$loc>
        <pkg-ref id=\"$id\"/>
    </choice>
"
  else
    CHOICES="$CHOICES    <choice id=\"$key\" visible=\"false\" start_selected=\"true\" enabled=\"false\">
        <pkg-ref id=\"$id\"/>
    </choice>
"
  fi
  IDS+=("$id")
}

# ---- the formats
FMTS="$(shipped_formats)"
[ -n "$FMTS" ] || die "release.env names no plugin bundles"
for f in $FMTS; do
  component "$f" "$(format_title "$f")" "$(format_signed "$f")" "$(format_dest "$f")" format
  exe="$(bundle_exec "$(format_signed "$f")")"
  if [ -n "$exe" ]; then
    archs="$(lipo -archs "$exe" 2>/dev/null || true)"
    for a in $(printf '%s' "$ARCH" | tr ',' ' '); do
      case " $archs " in *" $a "*) ;; *) die "$(basename "$(format_signed "$f")") has no $a slice (it has: ${archs:-none}) but PKG_ARCHS is $ARCH. Build universal, or change PKG_ARCHS." ;; esac
    done
  fi
done

# An extra's installed path must be its OWN item, never a standard folder or
# one of their parents. (A second guard: the uninstaller only removes the files
# it installed, and folders left empty.)
extra_path_ok() {
  local p="$1" f prot
  case "$p" in *"/../"*|*"/./"*|*"/.."|*"/.") return 1 ;; esac
  [ "$(printf '%s' "$p" | tr -cd / | wc -c | tr -d ' ')" -ge 3 ] || return 1
  for f in $FORMATS; do prot="$(format_dest "$f")"
    case "$prot/" in "$p"/*) return 1 ;; esac      # p is that folder or a parent of it
  done
  for prot in /Library/Audio /Library/Application\ Support /Library/Application\ Support/Avid "/Library/Application Support/$VENDOR" /Users/Shared /Library/Frameworks /Library/Preferences /Library/LaunchAgents /Library/LaunchDaemons /System /usr /bin /sbin /private /etc /var; do
    case "$prot/" in "$p"/*) return 1 ;; esac
  done
  return 0
}

# ---- extra files (presets, docs): always installed, at a fixed place
n=0
while IFS= read -r line; do
  line="$(printf '%s' "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [ -z "$line" ] && continue
  case "$line" in *"=>"*) ;; *) die "EXTRA_PAYLOAD line has no '=>': $line" ;; esac
  src="$(printf '%s' "${line%%=>*}" | sed 's/[[:space:]]*$//')"; dest="$(printf '%s' "${line#*=>}" | sed 's/^[[:space:]]*//')"
  case "$dest" in /*) ;; *) die "EXTRA_PAYLOAD destination must be an absolute folder: $dest" ;; esac
  dest="${dest%/}"; extra_path_ok "$dest/$(basename "$src")" || die "EXTRA_PAYLOAD would install $(basename "$src") as $dest/$(basename "$src"), a system or plug-in folder. Put extras in their own folder, e.g. /Library/Application Support/$VENDOR/$PRODUCT_NAME"
  case "$src" in /*) ;; *) src="$ROOT/$src" ;; esac
  n=$((n + 1)); component "extra$n" "$(basename "$src")" "$src" "$dest" extra
done <<< "${EXTRA_PAYLOAD:-}"

# ---- the uninstaller, installed next to the support files and copied to dist
UNINSTALL="$WORK/uninstall/Uninstall $PRODUCT_NAME.command"; mkdir -p "$WORK/uninstall"
{
  echo '#!/bin/bash'
  echo "# Uninstall $PRODUCT_NAME: removes exactly what its installer put on this Mac,"
  echo "# including formats installed into a folder picked in the installer."
  echo "REC=$(shq "$RECORD")"
  cat <<'FN'
recorded() { [ -f "$REC" ] && /usr/bin/awk -F '\t' -v k="$1" '$1 == k { p = $2 } END { print p }' "$REC"; }
# remove <key> <default path> <bundle name>: the recorded folder, else the default.
remove() {
  local p; p="$(recorded "$1")"; [ -n "$p" ] || p="$2"
  case "$p" in /*/"$3") [ -e "$p" ] && { echo "  removing $p"; sudo /bin/rm -rf "$p"; } ;; esac
  [ "$p" = "$2" ] || { [ -e "$2" ] && { echo "  removing $2"; sudo /bin/rm -rf "$2"; }; }
  return 0
}
# remove_extra <folder> <name>, with the installed items on stdin ("f path" or
# "d path", folders deepest first). Removes exactly those files, then the
# folders that are empty: anything you saved there yourself stays.
remove_extra() {
  echo "  removing the installed files of $1/$2"
  sudo /bin/sh -c '
    while IFS= read -r line; do
      p="$1/${line#? }"
      case "$line" in
        f\ *) /bin/rm -f "$p" ;;
        d\ *) [ -d "$p" ] && [ ! -L "$p" ] && { /bin/rm -f "$p/.DS_Store"; /bin/rmdir "$p" 2>/dev/null; } ;;
      esac
    done' sh "$1"
  [ -e "$1/$2" ] && echo "  kept $1/$2 (it holds files the installer did not put there)"
  return 0
}
FN
  echo "echo $(shq "This removes $PRODUCT_NAME (every format) from this Mac.")"
  echo "echo 'Your license stays, so a reinstall needs no key.'"
  echo 'read -r -p "Continue? [y/N] " a; case "$a" in y|Y) ;; *) echo Cancelled.; exit 0 ;; esac'
  echo 'sudo -v || exit 1'
  printf '%s' "$UNINSTALL_LINES"
  printf 'sudo /bin/rm -f %s %s\n' "$(shq "$RECORD")" "$(shq "$SUPPORT/Uninstall $PRODUCT_NAME.command")"
  printf 'sudo /bin/rmdir %s 2>/dev/null\n' "$(shq "$SUPPORT")"
  for id in ${IDS[@]+"${IDS[@]}"} "$BUNDLE_ID.uninstaller"; do echo "sudo /usr/sbin/pkgutil --forget $(shq "$id") >/dev/null 2>&1"; done
  echo '/usr/bin/killall -9 AudioComponentRegistrar >/dev/null 2>&1'
  echo "echo $(shq "$PRODUCT_NAME is uninstalled.")"
} > "$UNINSTALL"
chmod 755 "$UNINSTALL"
/bin/bash -n "$UNINSTALL" || die "the generated uninstaller has a syntax error"
cp "$UNINSTALL" "$DIST_DIR/"
component "uninstaller" "Uninstaller" "$UNINSTALL" "$SUPPORT" extra

# ---- Distribution
PANES=""
[ -f "$RES/background.png" ] && PANES="$PANES    <background file=\"background.png\" mime-type=\"image/png\" alignment=\"bottomleft\" scaling=\"none\"/>
    <background-darkAqua file=\"background.png\" mime-type=\"image/png\" alignment=\"bottomleft\" scaling=\"none\"/>
"
for p in welcome license conclusion; do
  [ -f "$RES/$p.html" ] || continue
  grep -c >/dev/null "__[A-Z_]*__" "$RES/$p.html" && die "installer/$p.html still has double-underscore placeholders"
  PANES="$PANES    <$p file=\"$p.html\" mime-type=\"text/html\"/>
"
done
[ -f "$RES/license.html" ] || warn "no installer/license.html: the installer shows no EULA (references/installer-and-eula.md)"
cat > "$WORK/distribution.xml" <<EOF2
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="1">
    <title>$(xml "$PRODUCT_NAME $MARKETING_VERSION")</title>
$PANES    <options customize="allow" require-scripts="false" rootVolumeOnly="true" hostArchitectures="$ARCH"/>
    <domains enable_localSystem="true"/>
    <volume-check>
        <allowed-os-versions><os-version min="${MACOS_MIN:-11.0}"/></allowed-os-versions>
    </volume-check>
    <choices-outline>
$OUTLINE    </choices-outline>
$CHOICES$REFS</installer-gui-script>
EOF2
cp "$WORK/distribution.xml" "$SCRATCH/tmp/distribution.xml"   # for inspection

say "productbuild"
RESARGS=(); [ -d "$RES" ] && RESARGS=(--resources "$RES")
rm -f "$PKG"
productbuild --distribution "$WORK/distribution.xml" ${RESARGS[@]+"${RESARGS[@]}"} --package-path "$WORK" "$WORK/unsigned.pkg" >/dev/null

if [ "$SIGNING_MODE" = "adhoc" ]; then
  mv "$WORK/unsigned.pkg" "$PKG"
  say "Unsigned preview: $PKG  (open it to check the pages, the format checkboxes and Location pop-ups under Customize, and the logo; don't ship it)"
  exit 0
fi

say "productsign: $INSTALLER_ID"
productsign --sign "$INSTALLER_ID" --timestamp "$WORK/unsigned.pkg" "$PKG"
: "${NOTARY_PROFILE:?NOTARY_PROFILE missing from release.env}"
say "Notarizing the installer"
xcrun notarytool submit "$PKG" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 | tee "$TMPDIR/pkg-notary.txt" || true
if ! grep -c >/dev/null "status: Accepted" "$TMPDIR/pkg-notary.txt"; then
  sub="$(awk '/^  id:/ {print $2; exit}' "$TMPDIR/pkg-notary.txt")"
  [ -n "$sub" ] && xcrun notarytool log "$sub" --keychain-profile "$NOTARY_PROFILE" || true
  die "the installer was not accepted by notarization (the log above says which file and why)"
fi
xcrun stapler staple "$PKG" || die "could not staple the installer"

say "Checking"
SIG="$(pkgutil --check-signature "$PKG" 2>&1 || true)"; printf '%s\n' "$SIG" | sed -n '1,5p'
printf '%s' "$SIG" | grep -c >/dev/null 'Developer ID Installer' || die "the installer is not signed with Developer ID Installer"
GK="$(spctl -a -vvv -t install "$PKG" 2>&1 || true)"; printf '%s\n' "$GK" | sed -n '1,3p'
printf '%s' "$GK" | grep -c >/dev/null 'accepted' || die "Gatekeeper does not accept the installer (above)"
EXP="$WORK/expanded"; pkgutil --expand "$PKG" "$EXP"
for f in "$EXP"/*.pkg/PackageInfo; do
  rel="$(xmllint --xpath 'count(//relocate/bundle)' "$f" 2>/dev/null || echo 0)"
  [ "$rel" = 0 ] || die "a component is still relocatable ($f)"
done
say "Installer: $PKG ($(du -h "$PKG" | awk '{print $1}'))"
note "Uninstaller copy: $DIST_DIR/Uninstall $PRODUCT_NAME.command"
note "Buyers' download: packaging/polar-upload.sh   then   packaging/publish-plugin.sh"
