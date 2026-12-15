# The release pipeline: GitHub Releases + appcast

## Layout

```
<project>/
  release.env              public release settings (from templates/release.env.example)
  release-notes/1.2.0.md   optional: GitHub release notes
  release-notes/1.2.0.html optional: shown in Sparkle's update window
  packaging/               scripts copied from templates/scripts/
    lib.sh build-app.sh notarize.sh make-dmg.sh verify-bundle.sh make-pkg.sh
    appcast.sh publish.sh doctor.sh polar-setup.sh polar-upload.sh setup-scratch.sh
    make-installer-art.swift
    installer/             (optional .pkg) background.png, welcome/license/conclusion.html
    Info.plist             (SwiftPM apps) from templates/Info.plist
    app.entitlements       from templates/app.entitlements
    ExportOptions.plist    (Xcode apps) from templates/ExportOptions.plist
    icon-1024.png          (SwiftPM apps) 1024x1024 app icon, or AppIcon.icns
```

Append `templates/gitignore.snippet` to `.gitignore`. Make the scripts
executable (`chmod +x packaging/*.sh`; `lib.sh` is sourced, not run).

## Where things are hosted

| Thing | Where | Why |
|---|---|---|
| Source code | the developer's repo (can be private) | — |
| DMG + zip | **GitHub Release assets** on a public `<app>-releases` repo | free, fast, permanent URLs per version |
| `appcast.xml` | **GitHub Pages** on that releases repo (or the developer's own site) | a stable https URL that `publish.sh` updates by a git push |

One-time setup (ask before creating anything on GitHub):

In the scratch path, `<App>` is the app name without spaces ("My App" → `MyApp`):

```sh
. ~/.config/gainware-frameworks/config.env     # sets GMF_SCRATCH_ROOT
gh repo create <owner>/<app>-releases --public \
  --description "<App> installers and update feed"
# seed it so Pages has a branch to serve
git clone https://github.com/<owner>/<app>-releases "$GMF_SCRATCH_ROOT/<App>/feed"
cd "$GMF_SCRATCH_ROOT/<App>/feed"
printf '# <App> releases\n\nDownloads: see Releases. The update feed is appcast.xml.\n' > README.md
touch .nojekyll        # serve files as-is
git add . && git commit -m "Releases repo" && git push
# turn on Pages from main, root
gh api -X POST repos/<owner>/<app>-releases/pages -f "source[branch]=main" -f "source[path]=/"
```

Feed URL: `https://<owner>.github.io/<app>-releases/appcast.xml`. With a
custom domain: add it under the repo's Settings → Pages, plus a CNAME DNS
record. Then the feed URL is `https://updates.example.com/appcast.xml` and
survives a repo rename.

GitHub Pages caches for up to 10 minutes. Users may see a new release a few
minutes after `publish.sh` finishes. That's normal.

## Every release

```sh
# 1. bump both in release.env: MARKETING_VERSION=1.2.0  BUILD_NUMBER=13
# 2. optional notes: release-notes/1.2.0.md and/or .html
packaging/publish.sh --dry-run
packaging/publish.sh
```

`publish.sh` stops at the first failure. Running it again resumes: when the
GitHub Release for this version exists but the feed doesn't have this build
yet, it reuses the DMG in `dist/` (same bytes, no rebuild), re-uploads it and
carries on. That includes a feed push that failed: the local feed clone is
reset to what GitHub has. `FORCE=1` rebuilds and re-uploads instead (only for a release
that never reached the feed). Once the feed has the build, bump the version.

| Step | Guard |
|---|---|
| preflight | `BUILD_NUMBER` must beat the feed's newest (an existing tag whose build isn't in the feed is resumed); the signing key must match the shipped `SUPublicEDKey`; a custom-hosted feed that can't be read (anything but 200 or 404) stops the run; `POLAR_ENV=sandbox` is refused |
| build + notarize + staple (app, then DMG) | Apple must say Accepted; the log is printed if not |
| verify-bundle | framework, rpath, nested signatures, feed keys, hardened runtime |
| GitHub Release | DMG + zip uploaded to tag `v<version>` |
| wait for the DMG URL | HTTP 200 before any feed points at it |
| appcast.sh | built from the new DMG + the previous feed only; signed; every old entry kept (`--maximum-versions 0`) and untouched |
| publish feed | commit + push `appcast.xml` to the releases repo |
| wait for the live feed | polls until the new version shows |
| Polar | uploads the purchase download (if configured): the DMG, or the branded `.pkg` with `POLAR_UPLOAD_FILE=pkg` (built fresh before anything is public) |

## The appcast traps (what appcast.sh protects against)

- **Generate from the new DMG alone, seeded with the previous feed.**
  `generate_appcast --download-url-prefix` rewrites the URL of every archive
  it sees. The prefix is per-version (`…/releases/download/v1.2.0/`), so
  staging old DMGs would point every old entry at the new tag (404s for
  anyone on an old version).
- **Never rebuild the DMG after signing the feed.** The feed carries the
  DMG's exact length and signature.
- **An unsigned item = silent failure for everyone.** `generate_appcast`
  skips signing without error when the Keychain prompt was denied, the key
  doesn't match, or the app fails `codesign --verify`. appcast.sh refuses to
  continue without `sparkle:edSignature` on the new item.
- **No binary deltas** (`--maximum-deltas 0`). Deltas need the old archives
  next to the new one, which the trap above forbids. Full DMGs are simpler.
- **Only the DMG is an enclosure.** The zip is for direct downloads.
- **Keep every version** (`--maximum-versions 0`). `generate_appcast` keeps
  only the newest 3 by default; the 4th release would drop the 1st, and
  appcast.sh refuses a feed that lost an old entry.

## SwiftPM apps: resource bundles

`swift build` puts each target's resources in a `<Package>_<Target>.bundle`.
build-app.sh copies those into `Contents/Resources`: at the bundle root they
break the code signature. But the `Bundle.module` that `swift build`
generates only looks at the `.app` root and the build folder on the
developer's Mac. It works there and **crashes on every customer's Mac**.

- **Your own code:** use `Bundle.appResources("<Package>_<Target>")` from
  `templates/swift/ResourceBundle.swift` instead of `Bundle.module`.
- **A dependency that uses `Bundle.module`** (any package with resources, e.g.
  localized strings): build the app with Xcode (`BUILD_SYSTEM=xcode`; an
  Xcode project can wrap the package). Xcode's generated accessor looks in
  `Contents/Resources`.
- `verify-bundle.sh` fails when the binary carries SwiftPM's accessor. If you
  are sure it is never reached, `ALLOW_SPM_BUNDLE_MODULE=1` lets it pass.
- Test like a customer: run the notarized app on a Mac (or VM) that never
  had the source.

## CI (optional)

The scripts run unattended when: the notary profile uses an App Store
Connect API key, `SPARKLE_KEY_FILE` points at the private key file (exported
with `generate_keys -x`, stored in the CI secret store), the Developer ID
`.p12` is imported into a temporary keychain, and `gh` has a token with
`repo` scope. Start with local releases. Move to CI only when releases are
frequent.
