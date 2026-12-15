#!/usr/bin/env bash
# sign-plugins.sh: copy each built bundle to <scratch>/signed/<format>/ and sign
# it with Developer ID Application, hardened runtime and a secure timestamp,
# inside-out (nested frameworks/dylibs first). AAX goes through PACE's
# wraptool instead. Optionally notarizes and staples the bundles themselves
# (only needed if you also ship them as a zip; the .pkg is notarized anyway).
#
#   packaging/sign-plugins.sh
#   packaging/sign-plugins.sh --notarize     # also notarize + staple the bundles (zip downloads)
#   SIGNING_MODE=adhoc packaging/sign-plugins.sh   # local test build, no certificate
#
# Never `codesign --deep` to sign: it signs nested code with the wrong options.
# Plugins need no entitlements (they run inside the host and get the host's).
# The standalone app gets packaging/standalone.entitlements (microphone).
source "$(dirname "$0")/lib.sh"

NOTARIZE=0
[ "${1:-}" = "--notarize" ] && NOTARIZE=1
# A bundles zip from an earlier --notarize run would hold the OLD binaries.
[ "$NOTARIZE" = 1 ] || rm -f "$DIST_DIR/$APP_SLUG-$MARKETING_VERSION-bundles.zip"

if [ "$SIGNING_MODE" = "adhoc" ]; then
  ID="-"; OPTS=(--force --sign -)
  warn "ad-hoc signing: for testing on THIS Mac only. Hosts on other Macs will refuse these bundles."
else
  ID="$(dev_id_app)"
  [ -n "$ID" ] || die "no 'Developer ID Application' certificate (references/apple-developer.md)"
  OPTS=(--force --sign "$ID" --options runtime --timestamp)
fi

# Every Mach-O file under a folder, deepest first (wherever it is: notarization
# rejects an unsigned helper in Resources as much as one in MacOS).
mach_o_files() {
  python3 -I - "$1" <<'PY'
import os, struct, sys
out = []
for d, _, names in os.walk(sys.argv[1]):
    for n in names:
        p = os.path.join(d, n)
        if os.path.islink(p) or not os.path.isfile(p): continue
        with open(p, "rb") as f: h = f.read(16)
        if len(h) < 16: continue
        if h[:4] in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe"):
            if struct.unpack("<I", h[12:16])[0] == 1: continue      # a .o file
        elif h[:4] in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
            if struct.unpack(">I", h[4:8])[0] > 30: continue        # a Java class
        else: continue
        out.append(p)
for p in sorted(out, key=lambda p: -p.count("/")): print(p)
PY
}

# A bundle's main executable is signed with its bundle, not on its own.
is_main_exec() {
  local i="$1" b
  case "$i" in
    */Contents/MacOS/*) b="${i%/Contents/MacOS/*}"; [ "$(bundle_exec "$b")" = "$i" ] && return 0 ;;
  esac
  case "$i" in
    *.framework/*) b="${i%.framework/*}"; [ "$(basename "$b")" = "$(basename "$i")" ] && return 0 ;;
  esac
  return 1
}

sign_nested() {   # deepest first: loose binaries, then the bundles that hold them
  local b="$1" item
  while IFS= read -r item; do
    is_main_exec "$item" && continue
    codesign "${OPTS[@]}" "$item" >/dev/null || die "could not sign $item"
  done < <(mach_o_files "$b/Contents")
  while IFS= read -r item; do
    codesign "${OPTS[@]}" "$item" >/dev/null || die "could not sign $item"
  done < <(find "$b/Contents" -depth \( -name '*.framework' -o -name '*.bundle' -o -name '*.xpc' -o -name '*.appex' -o -name '*.app' \) ! -type l 2>/dev/null)
  return 0
}

sign_aax() {
  local b="$1"
  if [ "$SIGNING_MODE" = "adhoc" ]; then
    warn "AAX: ad-hoc only. Only Pro Tools Developer loads unsigned AAX plugins; retail Pro Tools needs PACE signing."
    sign_nested "$b"; codesign "${OPTS[@]}" "$b" >/dev/null; return
  fi
  command -v wraptool >/dev/null || die "AAX needs PACE's wraptool (Eden SDK, from PACE once Avid approves you as an AAX developer). See references/plugin-formats.md."
  : "${PACE_ACCOUNT:?PACE_ACCOUNT missing from release.env}"
  : "${PACE_WCGUID:?PACE_WCGUID missing from release.env}"
  local pw
  pw="$(security find-generic-password -s "${PACE_KEYCHAIN_SERVICE:-pace-wraptool}" -a "$PACE_ACCOUNT" -w 2>/dev/null)" \
    || die "no PACE password in the Keychain. Have the developer run in their own Terminal: security add-generic-password -s ${PACE_KEYCHAIN_SERVICE:-pace-wraptool} -a $PACE_ACCOUNT -w   (it prompts)"
  sign_nested "$b"
  # wraptool wraps the binary for PACE and codesigns with your Developer ID.
  # The .pkg is notarized, so the AAX needs hardened runtime + a timestamp too:
  # --extrasigningoptions hands those to codesign (PACE_SIGNING_OPTIONS). Flags
  # change between Eden SDK versions: check PACE's guide and put any others in
  # PACE_EXTRA_ARGS. (wraptool takes the password as an argument; it is read
  # from the Keychain here, never written to a file or release.env.)
  # shellcheck disable=SC2086
  wraptool sign --verbose --account "$PACE_ACCOUNT" --password "$pw" --wcguid "$PACE_WCGUID" \
    --signid "$ID" --extrasigningoptions "${PACE_SIGNING_OPTIONS:---options runtime --timestamp}" \
    ${PACE_EXTRA_ARGS:-} --in "$b" --out "$b" || die "wraptool failed on $b"
  wraptool verify --verbose --in "$b" || die "wraptool verify failed on $b"
}

FMTS="$(shipped_formats)"
[ -n "$FMTS" ] || die "release.env names no plugin bundles"
# Start clean: a renamed or dropped format must not end up in the bundles zip.
rm -rf "$SIGNED_DIR"; mkdir -p "$SIGNED_DIR"
for f in $FMTS; do
  src="$(format_src "$f")"; [ -d "$src" ] || die "$(format_title "$f") not built: $src (run build-plugins.sh)"
  dst="$(format_signed "$f")"
  say "$(format_title "$f"): $(basename "$src")"
  rm -rf "$dst"; mkdir -p "$(dirname "$dst")"
  ditto "$src" "$dst"
  xattr -cr "$dst" 2>/dev/null || true     # Finder info / resource forks break codesign
  case "$f" in
    aax) sign_aax "$dst" ;;
    app)
      sign_nested "$dst"
      ENT=(); [ -f "$PACKAGING_DIR/standalone.entitlements" ] && [ "$SIGNING_MODE" != adhoc ] && ENT=(--entitlements "$PACKAGING_DIR/standalone.entitlements")
      codesign "${OPTS[@]}" ${ENT[@]+"${ENT[@]}"} "$dst" >/dev/null ;;
    *)
      sign_nested "$dst"
      codesign "${OPTS[@]}" "$dst" >/dev/null ;;
  esac
  codesign --verify --deep --strict "$dst" || die "$(basename "$dst") failed verification"
  note "signed: $dst"
done

if [ "$NOTARIZE" = 1 ]; then
  [ "$SIGNING_MODE" = "adhoc" ] && die "--notarize needs a Developer ID build"
  : "${NOTARY_PROFILE:?NOTARY_PROFILE missing from release.env}"
  ZIP="$DIST_DIR/$APP_SLUG-$MARKETING_VERSION-bundles.zip"
  say "Notarizing the bundles"
  rm -f "$ZIP"; (cd "$SIGNED_DIR" && ditto -c -k --sequesterRsrc . "$ZIP")
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 | tee "$TMPDIR/bundles-notary.txt" || true
  if ! grep -c >/dev/null "status: Accepted" "$TMPDIR/bundles-notary.txt"; then
    sub="$(awk '/^  id:/ {print $2; exit}' "$TMPDIR/bundles-notary.txt")"
    [ -n "$sub" ] && xcrun notarytool log "$sub" --keychain-profile "$NOTARY_PROFILE" || true
    die "notarization rejected (the log above says which file and why)"
  fi
  for f in $FMTS; do
    dst="$(format_signed "$f")"
    xcrun stapler staple "$dst" >/dev/null 2>&1 && note "stapled $(basename "$dst")" || warn "could not staple $(basename "$dst") (fine inside a notarized .pkg)"
  done
  rm -f "$ZIP"
  (cd "$SIGNED_DIR" && ditto -c -k --sequesterRsrc . "$ZIP")
  say "Zip of the notarized bundles: $ZIP"
fi
say "Signed bundles in $SIGNED_DIR. Next: packaging/make-plugin-pkg.sh"
