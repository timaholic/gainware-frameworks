# shellcheck shell=bash
# lib.sh: sourced by every packaging script. Loads release.env and the scratch
# folder, and defines the paths and helpers the scripts share.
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
# Exported (set -a), so BUILD_CMD can pass values like POLAR_ORG_ID on to the
# compiler: -DPOLAR_ORG_ID="$POLAR_ORG_ID" (references/plugin-licensing.md).
set -a
# shellcheck disable=SC1091
source "$ROOT/release.env"
set +a

: "${PRODUCT_NAME:?PRODUCT_NAME missing from release.env}"
: "${VENDOR:?VENDOR missing from release.env}"
: "${BUNDLE_ID:?BUNDLE_ID missing from release.env}"
: "${MARKETING_VERSION:?MARKETING_VERSION missing from release.env}"
SIGNING_MODE="${SIGNING_MODE:-}"         # "adhoc" for local test builds
APP_NAME="$PRODUCT_NAME"                 # the shared Polar scripts call it APP_NAME
# File names and the scratch subfolder: plain ASCII, the same in every locale.
APP_SLUG="${PRODUCT_SLUG:-$(printf '%s' "$PRODUCT_NAME" | LC_ALL=C tr -cd 'A-Za-z0-9._-')}"
case "$APP_SLUG" in ''|.|..|*[!A-Za-z0-9._-]*) die "PRODUCT_NAME has no plain letters or digits to name files with: set PRODUCT_SLUG (A-Z a-z 0-9 . _ -) in release.env" ;; esac
TAG="v$MARKETING_VERSION"
case "$MARKETING_VERSION" in *[!0-9A-Za-z.+-]*|'') die "MARKETING_VERSION must look like 1.2.3";; esac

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
BUILD_DIR="$SCRATCH/build"        # the plugin build (CMake / Xcode output)
SIGNED_DIR="$SCRATCH/signed"      # signed copies of the bundles, what the .pkg installs
DIST_DIR="$SCRATCH/dist"          # the .pkg, zips, uninstaller
mkdir -p "$BUILD_DIR" "$SIGNED_DIR" "$DIST_DIR" "$SCRATCH/tmp"
export TMPDIR="$SCRATCH/tmp/"
PKG="$DIST_DIR/$APP_SLUG-$MARKETING_VERSION.pkg"

# ---- the formats --------------------------------------------------------------------
# FORMATS: every format key the scripts know, in installer order. A product
# ships the ones whose *_BUNDLE is set in release.env.
FORMATS="au vst3 vst clap aax app"

# The release.env variable that names each format's built bundle.
format_var() { case "$1" in au) echo AU_BUNDLE;; vst3) echo VST3_BUNDLE;; vst) echo VST_BUNDLE;; clap) echo CLAP_BUNDLE;; aax) echo AAX_BUNDLE;; app) echo STANDALONE_APP;; esac; }
format_title() { case "$1" in au) echo "Audio Unit (AU)";; vst3) echo "VST3";; vst) echo "VST (VST2)";; clap) echo "CLAP";; aax) echo "AAX (Pro Tools)";; app) echo "Standalone app";; esac; }
format_ext() { case "$1" in au) echo component;; vst3) echo vst3;; vst) echo vst;; clap) echo clap;; aax) echo aaxplugin;; app) echo app;; esac; }
# Where each format installs by default (system-wide, every user of the Mac).
# The buyer can pick another folder per format in the installer's Customize
# pane (see format_custom), unless release.env turns that off.
format_dest() {
  case "$1" in
    au)   echo "/Library/Audio/Plug-Ins/Components" ;;
    vst3) echo "/Library/Audio/Plug-Ins/VST3" ;;
    vst)  echo "/Library/Audio/Plug-Ins/VST" ;;
    clap) echo "/Library/Audio/Plug-Ins/CLAP" ;;
    aax)  echo "/Library/Application Support/Avid/Audio/Plug-Ins" ;;
    app)  echo "/Applications" ;;
  esac
}
# Whether the installer offers a folder choice for a format: CUSTOM_LOCATIONS
# in release.env lists the keys (default: every format; "" turns it off).
format_custom() { case " ${CUSTOM_LOCATIONS-au vst3 vst clap aax app} " in *" $1 "*) return 0;; *) return 1;; esac; }

# The built bundle for a format, or nothing if this product doesn't ship it.
# Relative paths are tried against the scratch build dir, then the project.
format_src() {
  local var; var="$(format_var "$1")"; local p="${!var:-}"
  [ -n "$p" ] || return 0
  case "$p" in /*) printf '%s' "$p"; return ;; esac
  if [ -e "$BUILD_DIR/$p" ]; then printf '%s' "$BUILD_DIR/$p"; else printf '%s' "$ROOT/$p"; fi
}

# The signed copy make-plugin-pkg.sh installs.
# (These helpers end in "return 0": a last test that fails would otherwise make
# "x=$(helper)" stop the script under set -e, with no message.)
format_signed() { local s; s="$(format_src "$1")"; [ -n "$s" ] && printf '%s' "$SIGNED_DIR/$1/$(basename "$s")"; return 0; }

shipped_formats() { local f; for f in $FORMATS; do [ -n "$(format_src "$f")" ] && printf '%s ' "$f"; done; return 0; }

# Where a format is installed on this Mac: the folder its installer recorded
# (the buyer may have picked one), else the standard folder.
format_installed() {
  local s name rec p=""; s="$(format_src "$1")"; [ -n "$s" ] || return 0
  name="$(basename "$s")"; rec="/Library/Application Support/$VENDOR/$PRODUCT_NAME/install-locations.txt"
  [ -f "$rec" ] && p="$(awk -F '\t' -v k="$1" '$1 == k { p = $2 } END { print p }' "$rec")"
  [ -n "$p" ] || p="$(format_dest "$1")/$name"
  printf '%s' "$p"; return 0
}

# The main executable inside a bundle.
bundle_exec() {
  local b="$1" e
  e="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$b/Contents/Info.plist" 2>/dev/null || true)"
  [ -n "$e" ] && [ -f "$b/Contents/MacOS/$e" ] && printf '%s' "$b/Contents/MacOS/$e"
  return 0
}

plist_value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null || true; }

# The Developer ID Application identity (release.env, else the first in the Keychain).
dev_id_app() {
  if [ -n "${DEVELOPER_ID_APP:-}" ]; then printf '%s' "$DEVELOPER_ID_APP"; return; fi
  security find-identity -v -p codesigning | grep -m1 'Developer ID Application' | sed -E 's/.*"(.*)"/\1/' || true
}
