#!/usr/bin/env bash
# build-plugins.sh: run BUILD_CMD from release.env with the build going to the
# scratch folder, then check every bundle release.env names exists and say
# which architectures each one carries.
#
#   packaging/build-plugins.sh
#
# Projects that build in Xcode by hand can skip this: point the *_BUNDLE lines
# in release.env at the built bundles (absolute paths work) and go straight to
# sign-plugins.sh.
source "$(dirname "$0")/lib.sh"

if [ -n "${BUILD_CMD:-}" ]; then
  say "Building into $BUILD_DIR"
  export BUILD_DIR MACOS_MIN
  (cd "$ROOT" && bash -c "$BUILD_CMD")
else
  note "no BUILD_CMD in release.env: checking the bundles it names"
fi

say "Bundles"
[ -n "$(shipped_formats)" ] || die "release.env names no plugin bundles (AU_BUNDLE, VST3_BUNDLE, VST_BUNDLE, CLAP_BUNDLE, AAX_BUNDLE, STANDALONE_APP)"
for f in $(shipped_formats); do
  src="$(format_src "$f")"
  [ -d "$src" ] || die "$(format_title "$f"): not found at $src"
  case "$src" in *."$(format_ext "$f")") ;; *) warn "$src doesn't end in .$(format_ext "$f")";; esac
  exe="$(bundle_exec "$src")"
  [ -n "$exe" ] || die "$src has no executable (Contents/MacOS/<CFBundleExecutable>)"
  archs="$(lipo -archs "$exe" 2>/dev/null || echo '?')"
  note "$(format_title "$f"): $(basename "$src")  [$archs]"
  for a in $(printf '%s' "${PKG_ARCHS:-arm64,x86_64}" | tr ',' ' '); do
    case " $archs " in *" $a "*) ;; *) warn "$(basename "$src") has no $a slice but PKG_ARCHS is ${PKG_ARCHS:-arm64,x86_64}. Build universal, or change PKG_ARCHS." ;; esac
  done
done
