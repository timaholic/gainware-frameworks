#!/usr/bin/env bash
# setup-scratch.sh: choose ONE scratch folder for every project that uses the
# Gainware Frameworks, and give each app or plugin its own subfolder.
#
#   setup-scratch.sh                     # pick the folder (Finder picker), save it
#   setup-scratch.sh --root /Volumes/X/Scratch   # set it without the picker
#   setup-scratch.sh --app "My App"      # create this app's subfolders
#   setup-scratch.sh --show              # print the current setting
#
# The choice is saved in ~/.config/gainware-frameworks/config.env as
# GMF_SCRATCH_ROOT. The packaging scripts read it from there. Builds,
# DerivedData, SwiftPM checkouts, DMGs, notarization zips, test VMs and temp
# files go to $GMF_SCRATCH_ROOT/<AppName>/, never to the internal disk.
set -euo pipefail

CONFIG_DIR="$HOME/.config/gainware-frameworks"
CONFIG="$CONFIG_DIR/config.env"

die() { printf 'setup-scratch: %s\n' "$*" >&2; exit 1; }

volume_of() {   # /Volumes/Name/... -> /Volumes/Name ; anything else -> ""
  case "$1" in
    /Volumes/*) printf '/Volumes/%s' "$(printf '%s' "$1" | cut -d/ -f3)" ;;
    *) printf '' ;;
  esac
}

check_root() {  # refuse a root we must not or cannot use
  local root="$1" vol fs
  [ -n "$root" ] || die "no folder given"
  case "$root" in /*) ;; *) die "use an absolute path: $root" ;; esac
  vol="$(volume_of "$root")"
  if [ -n "$vol" ] && ! mount | grep -c >/dev/null " on $vol "; then
    die "$vol is not mounted. Plug the drive in and run this again (nothing falls back to the internal disk)."
  fi
  mkdir -p "$root" 2>/dev/null || die "cannot create $root"
  [ -w "$root" ] || die "$root is not writable"
  # App bundles and frameworks are full of symlinks and extended attributes.
  # exFAT/FAT drives support neither: Sparkle.framework breaks and codesign
  # fails there. Use APFS or Mac OS Extended.
  fs="$(diskutil info "$(df "$root" | awk 'NR==2 {print $1}')" 2>/dev/null | awk -F: '/File System Personality/ {gsub(/^ +/,"",$2); print $2}' || true)"   # a network share has no answer: carry on
  case "$fs" in
    *ExFAT*|*FAT*|*MS-DOS*|*NTFS*)
      die "$root is on a $fs drive. Code signing and app bundles need APFS or Mac OS Extended. Reformat the drive, or pick another one." ;;
  esac
  printf '%s' "$fs"
}

save_root() {
  local root="$1"
  mkdir -p "$CONFIG_DIR"
  {
    echo "# Gainware Frameworks: where build and test junk goes (all projects)."
    echo "# Written by setup-scratch.sh on $(date '+%Y-%m-%d'). Change it by running it again."
    printf 'GMF_SCRATCH_ROOT=%q\n' "$root"
  } > "$CONFIG"
  echo "Saved: GMF_SCRATCH_ROOT=$root  ($CONFIG)"
}

pick_root() {
  osascript -e 'POSIX path of (choose folder with prompt "Pick a scratch folder for build and test files. An external drive (APFS) keeps them off your main disk. Each app gets its own subfolder inside it.")' 2>/dev/null \
    | sed 's:/*$::'
}

make_app_dirs() {
  local root="$1" app="$2" slug dir
  slug="$(printf '%s' "$app" | LC_ALL=C tr -cd 'A-Za-z0-9._-')"
  [ -n "$slug" ] || die "app name '$app' has no usable characters"
  dir="$root/$slug"
  mkdir -p "$dir"/{build,dist,spm,DerivedData,SourcePackages,tmp,vm,feed}
  cat > "$dir/README.txt" <<EOF
Scratch folder for $app (Gainware Frameworks).
Everything here is disposable and can be rebuilt from the source repo.
  build/           assembled .app bundles and .xcarchive
  dist/            DMGs, zips, the last generated appcast.xml
  spm/             SwiftPM build directory (swift build --scratch-path)
  DerivedData/     Xcode DerivedData (xcodebuild -derivedDataPath)
  SourcePackages/  Xcode package checkouts (-clonedSourcePackagesDirPath)
  tmp/             TMPDIR for builds and tests
  vm/              virtual machines and test installs
  feed/            a working clone of the releases repo (the feed)
Don't keep secrets here: an external drive is often unencrypted.
EOF
  echo "App scratch: $dir"
  # Unix domain sockets cap their path at ~104 bytes. Tools that put sockets
  # in TMPDIR (some test runners, simulators) fail with odd errors past that.
  if [ "${#dir}" -gt 60 ]; then
    echo "Note: this path is ${#dir} characters long. Sockets under tmp/ may hit macOS's ~104-character limit; a shorter root avoids that."
  fi
}

ROOT_ARG="" APP_ARG="" SHOW=0
while [ $# -gt 0 ]; do
  case "$1" in
    --root) ROOT_ARG="${2:?--root needs a path}"; shift 2 ;;
    --app)  APP_ARG="${2:?--app needs a name}"; shift 2 ;;
    --show) SHOW=1; shift ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

CURRENT=""
# shellcheck disable=SC1090
[ -f "$CONFIG" ] && CURRENT="$(. "$CONFIG"; printf '%s' "${GMF_SCRATCH_ROOT:-}")"

if [ "$SHOW" = 1 ]; then
  if [ -n "$CURRENT" ]; then echo "GMF_SCRATCH_ROOT=$CURRENT"; else echo "not set (run setup-scratch.sh)"; fi
  exit 0
fi

if [ -n "$ROOT_ARG" ]; then
  fs="$(check_root "$ROOT_ARG")"; save_root "$ROOT_ARG"; echo "File system: ${fs:-unknown}"
  CURRENT="$ROOT_ARG"
elif [ -z "$CURRENT" ]; then
  echo "No scratch folder yet. Opening a folder picker..."
  picked="$(pick_root)" || true
  [ -n "$picked" ] || die "no folder picked. Run again, or pass --root /path."
  fs="$(check_root "$picked")"; save_root "$picked"; echo "File system: ${fs:-unknown}"
  CURRENT="$picked"
else
  check_root "$CURRENT" >/dev/null
  echo "Using GMF_SCRATCH_ROOT=$CURRENT"
fi

[ -n "$APP_ARG" ] && make_app_dirs "$CURRENT" "$APP_ARG"
exit 0
