---
name: gainware-mac-app-framework
description: Ships a macOS Swift app outside the App Store, end to end. It covers Apple Developer setup (Developer ID, app-specific password, notarization, so users see no "unidentified developer" warning), Sparkle 2 auto-updates from a signed appcast with installers on GitHub Releases, a branded DMG and .pkg installer with the developer's logo and a EULA, a one-command release script, and Polar.sh license keys (checkout, seats, activation, offline grace, installer downloads). It also sets up a scratch folder (an external drive works) for build and test junk. Use it to add "Check for Updates…", publish updates, notarize, build an installer, sell license keys or set up releases for a Mac app. It also covers fixing Sparkle, notarization or Polar problems. For AU/VST3/CLAP/AAX plugins use gainware-plugin-framework.
license: Unlicense (public domain). See LICENSE in the repository.
---

# Gainware Mac App Framework

Takes a macOS app (Xcode project or plain SwiftPM) from "it builds on my Mac"
to a product people can download, trust, buy and keep updated:

1. **Scratch folder.** Builds, DerivedData, package checkouts, DMGs and test
   VMs go to a folder the developer picks (an external drive works). Set once,
   shared by every project.
2. **Apple Developer setup.** Developer ID certificate, app-specific password,
   notarization: no warnings when users open the app.
3. **Sparkle 2 updates.** "Check for Updates…", a signed appcast on GitHub
   Pages, installers as GitHub Release assets.
4. **Branded installers.** A DMG window and/or a `.pkg` with the developer's
   logo, welcome page and EULA (Claude drafts it from the developer's answers).
5. **One release command** (`publish.sh`) in the only safe order, resumable,
   with `--dry-run`.
6. **Polar.sh licensing.** Checkout, license keys with seat limits, in-app
   activation, offline grace, the installer as the purchase download.

All of it was used to ship real commercial Mac apps. Each trap listed cost a
failed release or a silent bug in the field before it was written down.

## This is a starting point: check it against today's tools

These steps and templates were written and tested in December 2026. The tools
they rely on (Sparkle, Apple's signing and notarization tools, Polar's API, `gh`, Xcode) change over time. At Step 1, and whenever something fails
in a way the troubleshooting guide doesn't cover, check the part you're using
against its current official documentation (see
[references/staying-current.md](references/staying-current.md)). Where they
disagree, follow the current docs, adapt the copied template and tell the
developer what changed. The safety rules below still apply.

## How to run this skill

Work in order. Do only the parts the developer wants. Read the project before
asking anything.

### Step 0: Scratch folder

Follow [references/scratch.md](references/scratch.md):
- `~/.config/gainware-frameworks/config.env` exists and its drive is mounted
  → use it.
- Set but the drive is unplugged → **stop and ask**. Never fall back to the
  internal disk.
- Not set → explain why in one sentence, then run
  `templates/scripts/setup-scratch.sh` (a Finder folder picker).
- Then `setup-scratch.sh --app "<AppName>"`.

### Step 1: Survey (read-only, no questions yet)

Also check what has changed since this framework was written: the current
versions of the tools this project will use, per
[staying-current.md](references/staying-current.md).

| What | How |
|---|---|
| Build system | `*.xcodeproj`/`*.xcworkspace` → Xcode; `Package.swift` with an executable → SwiftPM |
| App kind | regular, menu-bar (`LSUIElement`), or actually a plugin → switch to **gainware-plugin-framework** |
| Sandboxed? | `com.apple.security.app-sandbox` in `.entitlements` |
| Uses mic/camera/network/Apple Events? | Info.plist usage strings, code (they need hardened-runtime entitlements) |
| Minimum macOS, architectures | deployment target / `platforms:` |
| Existing Sparkle / licensing | grep `Sparkle`, `SUFeedURL`, `license` |
| Apple setup | `security find-identity -v -p codesigning` (Developer ID Application? Installer?) |
| GitHub | `gh auth status` |
| Git | `git status`. Don't pile onto someone's uncommitted work without saying so. |

### Step 2: One round of questions

Only what the project can't tell you:
- Which parts: updates, installer, licensing, all?
- Apple Developer Program: already a member? (If not:
  [references/apple-developer.md](references/apple-developer.md) step 1 first.
  Enrollment can take days, so start it now.)
- GitHub owner for the public **releases repo**. Feed on GitHub Pages
  (default) or their own domain (better if they have one; it's permanent).
- Installer: DMG, `.pkg`, or both? A logo file (square PNG, the app icon is
  fine)?
- Polar: org created yet? Price, one-time or subscription, Macs per key, and
  what an unlicensed user gets (locked, demo, trial keys).

### Step 3: Build it

| Part | Read | Templates (copy into the project) |
|---|---|---|
| Release config + scripts | [release-pipeline.md](references/release-pipeline.md) | `templates/release.env.example` → `release.env`; `templates/scripts/*` → `packaging/`; `templates/gitignore.snippet` → `.gitignore`; SwiftPM apps with resources: `templates/swift/ResourceBundle.swift` |
| Apple account, certificates, notarization | [apple-developer.md](references/apple-developer.md) | `build-app.sh`, `notarize.sh`, `templates/app.entitlements`, `templates/ExportOptions.plist` |
| Sparkle | [sparkle.md](references/sparkle.md) | `templates/swift/UpdaterController.swift`, `templates/Info.plist` (SwiftPM) or `Info.plist.keys.xml` (Xcode) |
| Installers, logo, EULA | [installer-and-eula.md](references/installer-and-eula.md) | `make-installer-art.swift`, `make-dmg.sh`, `make-pkg.sh`, `templates/installer/*` |
| Polar store | [polar-setup.md](references/polar-setup.md) | `polar-setup.sh`, `polar-upload.sh` |
| Licensing in the app | [polar-licensing.md](references/polar-licensing.md) | `templates/swift/PolarLicensing.swift`, `templates/swift/LicenseView.swift` |
| Something broken | [troubleshooting.md](references/troubleshooting.md) | `doctor.sh`, `verify-bundle.sh` |

Run `packaging/doctor.sh` early and again at the end. It names every missing
prerequisite and the exact fix.

### Step 4: Prove it

- `SIGNING_MODE=adhoc packaging/build-app.sh && packaging/verify-bundle.sh`
  passes, and the app launches.
- Installer previews (`SIGNING_MODE=adhoc` make-dmg / make-pkg) opened and
  checked: logo in light and dark mode, the EULA shown.
- Updates: an older build finds and installs the new one (sparkle.md
  "Rehearse").
- Licensing: the sandbox test matrix in polar-setup.md.
- `packaging/publish.sh --dry-run` is clean.
- Walk [launch-checklist.md](references/launch-checklist.md) with the
  developer before the first public release.

## Steps that need a human (or computer use)

Browser and system-dialog steps: Apple Developer enrollment and certificates,
the app-specific password, Polar sign-up / payouts / access token, the first
Keychain "Always Allow" prompt, the Finder Automation prompt for the DMG
layout. If computer use is available (Claude desktop app), offer to click
through them with the developer watching. Otherwise give exact click paths and
wait. **Never ask for a secret in the chat.** The developer types passwords into
the prompts themselves, and tokens go straight to the Keychain or a
git-ignored file.

## Rules that are never broken

1. **Permanent values:** bundle id, `SUFeedURL`, `SUPublicEDKey`. Confirm them
   with the developer and say they're permanent.
2. **`BUILD_NUMBER` goes up every release.** Sparkle compares it.
3. **Publish order:** notarized + stapled DMG → GitHub Release → the asset
   downloads → sign the appcast from those bytes → publish the feed.
4. **Sign inside-out, never `codesign --deep` to sign.** Use `--deep` only to
   verify.
5. **Secrets never in the repo, the app or the chat.** The app ships only
   public values (Polar org id, checkout and portal URLs, Sparkle public key).
6. **Licensing fails open until the store exists.**
7. **Network trouble never takes a license away**, and a lost license never
   interrupts a running session.
8. **Scratch is disposable.** Nothing worth keeping lives only there.
9. **The EULA is a draft, not legal advice.** Say so, and suggest a lawyer's
   review.

## Done means

Tell the developer: the commands they run from now on, which values are
permanent, where each secret lives and how it's backed up (Developer ID
`.p12`, Sparkle private key), and what you couldn't verify yet (for
example, a live update needs the first real release).
