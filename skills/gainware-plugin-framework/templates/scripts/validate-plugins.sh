#!/usr/bin/env bash
# validate-plugins.sh: check the signed bundles the way hosts and Gatekeeper
# will: signature, hardened runtime, timestamp, architectures, then the format
# validators that are installed (auval, pluginval, clap-validator).
#
#   packaging/validate-plugins.sh               # the signed copies in <scratch>/signed
#   packaging/validate-plugins.sh --installed   # the INSTALLED copies (install the .pkg on this Mac
#                                               # first): adds auval, and pluginval on the AU
# AU hosts and pluginval find an AU through the system's registry, not by
# path, so the AU validators only mean something on the installed copy.
# --installed reads where each format went from the installer's location
# record (a folder the buyer picked included), else the standard folder.
# On a test Mac without this project: auval -v <type> <subtype> <manu>, and
# pluginval --strictness-level 5 --validate <installed bundle>.
#
# Free validators worth installing:
#   pluginval       https://github.com/Tracktion/pluginval   (AU + VST3, catches most crashes hosts hit)
#   clap-validator  https://github.com/free-audio/clap-validator
#   auval           built into macOS
source "$(dirname "$0")/lib.sh"

INSTALLED=0; [ "${1:-}" = "--installed" ] && INSTALLED=1
FAIL=0
bad() { printf '    \033[31mFAIL\033[0m %s\n' "$*"; FAIL=1; }
ok()  { printf '    \033[32mok\033[0m   %s\n' "$*"; }

PLUGINVAL="$(command -v pluginval || true)"
[ -z "$PLUGINVAL" ] && [ -x /Applications/pluginval.app/Contents/MacOS/pluginval ] && PLUGINVAL=/Applications/pluginval.app/Contents/MacOS/pluginval

for f in $(shipped_formats); do
  if [ "$INSTALLED" = 1 ]; then
    b="$(format_installed "$f")"
    say "$(format_title "$f") (installed): $b"
    [ -d "$b" ] || { bad "not installed at $b (install the .pkg, or it was unticked)"; continue; }
  else
    b="$(format_signed "$f")"
    say "$(format_title "$f"): $(basename "$b")"
    [ -d "$b" ] || { bad "not signed yet: run sign-plugins.sh"; continue; }
  fi
  codesign --verify --deep --strict "$b" 2>/dev/null && ok "signature valid" || bad "codesign --verify failed"
  info="$(codesign -dvv "$b" 2>&1 || true)"
  if [ "$SIGNING_MODE" = adhoc ]; then
    note "ad-hoc build: skipping the Developer ID checks"
  else
    printf '%s' "$info" | grep -c >/dev/null 'Authority=Developer ID Application' && ok "Developer ID Application" || bad "not signed with Developer ID Application"
    printf '%s' "$info" | grep -c >/dev/null 'runtime' && ok "hardened runtime" || bad "no hardened runtime (sign with --options runtime)"
    printf '%s' "$info" | grep -c >/dev/null 'Timestamp=' && ok "secure timestamp" || bad "no secure timestamp (sign with --timestamp)"
  fi
  exe="$(bundle_exec "$b")"; note "architectures: $(lipo -archs "$exe" 2>/dev/null || echo '?')"
  # Licensing baked in? An empty org id at build time fails open: unlocked for everyone.
  if [ -n "${POLAR_ORG_ID:-}" ] && [ -n "$exe" ]; then
    grep -c -a -F "$POLAR_ORG_ID" "$exe" >/dev/null 2>&1 && ok "POLAR_ORG_ID is in the binary" \
      || warn "POLAR_ORG_ID from release.env is not in $(basename "$exe"): if licensing is compiled in, this build is unlocked for everyone (pass -DPOLAR_ORG_ID in BUILD_CMD, references/plugin-licensing.md)"
  fi
  case "$f" in
    au)
      n="$(/usr/libexec/PlistBuddy -c 'Print :AudioComponents' "$b/Contents/Info.plist" 2>/dev/null | grep -c '    Dict {' || true)"
      [ "${n:-0}" -gt 0 ] || { bad "Info.plist has no AudioComponents entry: no host will find this AU"; continue; }
      for i in $(seq 0 $((n - 1))); do
        t="$(plist_value "$b/Contents/Info.plist" "AudioComponents:$i:type")"
        s="$(plist_value "$b/Contents/Info.plist" "AudioComponents:$i:subtype")"
        m="$(plist_value "$b/Contents/Info.plist" "AudioComponents:$i:manufacturer")"
        note "component $i: $t $s $m"
        printf '%s' "$m" | grep -c >/dev/null '[A-Z]' || warn "manufacturer code '$m' has no capital letter: Apple reserves all-lowercase codes"
        if [ "$INSTALLED" = 1 ]; then
          if auval -v "$t" "$s" "$m" > "$TMPDIR/auval-$i.txt" 2>&1 && grep -c >/dev/null 'AU VALIDATION SUCCEEDED' "$TMPDIR/auval-$i.txt"; then ok "auval passed"
          else bad "auval failed: $TMPDIR/auval-$i.txt (tail below)"; tail -15 "$TMPDIR/auval-$i.txt"; fi
        fi
      done
      [ "$INSTALLED" = 1 ] || note "auval needs the installed AU: install the .pkg, then run with --installed"
      ;;
    clap)
      if command -v clap-validator >/dev/null; then
        clap-validator validate "$b" > "$TMPDIR/clap.txt" 2>&1 && ok "clap-validator passed" || { bad "clap-validator: $TMPDIR/clap.txt"; tail -15 "$TMPDIR/clap.txt"; }
      else note "clap-validator not installed (optional)"; fi ;;
    aax)
      if [ "$SIGNING_MODE" != adhoc ] && command -v wraptool >/dev/null; then
        wraptool verify --in "$b" >/dev/null 2>&1 && ok "PACE signature" || bad "wraptool verify failed"
      fi ;;
  esac
  case "$f" in au|vst3)
    if [ "$f" = au ] && [ "$INSTALLED" = 0 ]; then
      note "pluginval for the AU runs with --installed (it loads the registered AU, not this copy)"
    elif [ -n "$PLUGINVAL" ]; then
      "$PLUGINVAL" --strictness-level 5 --validate "$b" > "$TMPDIR/pluginval-$f.txt" 2>&1 && ok "pluginval (strictness 5) passed" \
        || { bad "pluginval failed: $TMPDIR/pluginval-$f.txt"; tail -20 "$TMPDIR/pluginval-$f.txt"; }
    else note "pluginval not installed (recommended)"; fi ;;
  esac
done

[ "$FAIL" = 0 ] && say "All checks passed" || die "some checks failed (above)"
