# shellcheck shell=bash
# lib.sh: sourced by every packaging script. Loads release.env and the
# scratch folder, and defines the paths and helpers the scripts share.
#
# Layout it expects:
#   <project>/release.env        public settings (committed)
#   <project>/packaging/*.sh     these scripts
#   ~/.config/gainware-frameworks/config.env   GMF_SCRATCH_ROOT (per Mac)
set -euo pipefail

PACKAGING_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$PACKAGING_DIR/.." && pwd)"

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
note() { printf '    %s\n' "$*"; }
warn() { printf '\033[33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

[ -f "$ROOT/release.env" ] || die "missing $ROOT/release.env (copy release.env.example from the skill and fill it in)"
_universal="${UNIVERSAL:-}"
# shellcheck disable=SC1091
source "$ROOT/release.env"
[ -z "$_universal" ] || UNIVERSAL="$_universal"   # "UNIVERSAL=1 build-app.sh" beats release.env

: "${APP_NAME:?APP_NAME missing from release.env}"
: "${BUNDLE_ID:?BUNDLE_ID missing from release.env}"
: "${MARKETING_VERSION:?MARKETING_VERSION missing from release.env}"
: "${BUILD_NUMBER:?BUILD_NUMBER missing from release.env}"
BUILD_SYSTEM="${BUILD_SYSTEM:-spm}"
SIGNING_MODE="${SIGNING_MODE:-}"         # "adhoc" for local test builds
# File names and the scratch subfolder: plain ASCII, the same in every locale.
APP_SLUG="${PRODUCT_SLUG:-$(printf '%s' "$APP_NAME" | LC_ALL=C tr -cd 'A-Za-z0-9._-')}"
case "$APP_SLUG" in ''|.|..|*[!A-Za-z0-9._-]*) die "APP_NAME has no plain letters or digits to name files with: set PRODUCT_SLUG (A-Z a-z 0-9 . _ -) in release.env" ;; esac
TAG="v$MARKETING_VERSION"

case "$BUILD_NUMBER" in
  ''|*[!0-9.]*) die "BUILD_NUMBER must be a number (got '$BUILD_NUMBER'). Sparkle compares it to decide what is newer." ;;
esac

# ---- scratch folder -----------------------------------------------------------
GMF_CONFIG="${GMF_CONFIG:-$HOME/.config/gainware-frameworks/config.env}"
# shellcheck disable=SC1090
[ -f "$GMF_CONFIG" ] && source "$GMF_CONFIG"
if [ -n "${GMF_SCRATCH_ROOT:-}" ]; then
  case "$GMF_SCRATCH_ROOT" in
    /Volumes/*)
      _vol="/Volumes/$(printf '%s' "$GMF_SCRATCH_ROOT" | cut -d/ -f3)"
      mount | grep -c >/dev/null " on $_vol " || die "the scratch drive $_vol is not mounted. Plug it in (or run setup-scratch.sh to pick another folder). Builds never fall back to the internal disk."
      ;;
  esac
  SCRATCH="$GMF_SCRATCH_ROOT/$APP_SLUG"
else
  # No scratch folder configured (CI, or a Mac that never ran setup-scratch):
  # keep everything inside the project, in a git-ignored folder.
  SCRATCH="$ROOT/.scratch"
fi
BUILD_DIR="$SCRATCH/build"
DIST_DIR="$SCRATCH/dist"
SPM_DIR="$SCRATCH/spm"
DD_DIR="$SCRATCH/DerivedData"
XC_PKG_DIR="$SCRATCH/SourcePackages"
FEED_DIR="$SCRATCH/feed"
mkdir -p "$BUILD_DIR" "$DIST_DIR" "$SCRATCH/tmp"
export TMPDIR="$SCRATCH/tmp/"

APP="$BUILD_DIR/$APP_NAME.app"
DMG="$DIST_DIR/$APP_SLUG-$MARKETING_VERSION.dmg"
ZIP="$DIST_DIR/$APP_SLUG-$MARKETING_VERSION.zip"

# ---- release + feed -------------------------------------------------------------
RELEASES_REPO="${RELEASES_REPO:-}"
FEED_URL="${FEED_URL:-}"
DOWNLOAD_PREFIX="${DOWNLOAD_PREFIX:-https://github.com/$RELEASES_REPO/releases/download/$TAG/}"

# ---- Sparkle tools ------------------------------------------------------------------
# SwiftPM and Xcode both unpack Sparkle's binary artifact, tools included
# (generate_keys, generate_appcast, sign_update), under their package dirs.
sparkle_bin() {
  local f
  for d in "$SPM_DIR/artifacts" "$XC_PKG_DIR/artifacts" "$ROOT/.build/artifacts"; do
    [ -d "$d" ] || continue
    f="$(find "$d" -type f -name generate_appcast -perm -u+x 2>/dev/null | head -1)"
    [ -n "$f" ] && { dirname "$f"; return 0; }
  done
  [ -n "${SPARKLE_BIN:-}" ] && [ -x "$SPARKLE_BIN/generate_appcast" ] && { printf '%s' "$SPARKLE_BIN"; return 0; }
  return 1
}

# The Info.plist the app is built from (SwiftPM template or Xcode target).
source_plist() {
  if [ -n "${INFO_PLIST:-}" ]; then printf '%s' "$ROOT/$INFO_PLIST"
  elif [ -f "$PACKAGING_DIR/Info.plist" ]; then printf '%s' "$PACKAGING_DIR/Info.plist"
  else printf ''; fi
}

# The public EdDSA key the app ships with: release.env wins, else the plist.
shipped_public_key() {
  if [ -n "${SPARKLE_PUBLIC_ED_KEY:-}" ]; then printf '%s' "$SPARKLE_PUBLIC_ED_KEY"; return; fi
  local p; p="$(source_plist)"
  [ -n "$p" ] && /usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$p" 2>/dev/null || true
}

# The public half of the private key this Mac would sign with.
# SPARKLE_KEY_FILE (CI / throwaway tests) or the login Keychain.
signing_public_key() {
  local bin="$1"
  if [ -n "${SPARKLE_KEY_FILE:-}" ]; then
    # Sparkle's private key file is base64 of the 32-byte Ed25519 seed, or (the
    # older format) of 96 bytes: a 64-byte expanded private key followed by the
    # 32-byte public key. macOS's LibreSSL has no Ed25519, so CryptoKit derives
    # the public half from a seed; the old format carries it at the end.
    swift - "$SPARKLE_KEY_FILE" 2>/dev/null <<'SWIFT' || true
import CryptoKit
import Foundation
let text = (try? String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)) ?? ""
guard let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { exit(1) }
if raw.count == 96 { print(raw.suffix(32).base64EncodedString()); exit(0) }
guard raw.count == 32, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { exit(1) }
print(key.publicKey.rawRepresentation.base64EncodedString())
SWIFT
  else
    "$bin/generate_keys" ${SPARKLE_KEY_ACCOUNT:+--account "$SPARKLE_KEY_ACCOUNT"} -p 2>/dev/null || true
  fi
}

plist_value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null || true; }
