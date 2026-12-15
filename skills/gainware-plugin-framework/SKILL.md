---
name: gainware-plugin-framework
description: Ships macOS audio plugins (AU, VST3, CLAP, AAX, VST2 for licensed developers, plus a standalone app) end to end. It covers Apple Developer setup (Developer ID Application and Installer certificates, app-specific password, notarization, so hosts and Gatekeeper show no warnings), signing every format including PACE wraptool for AAX, validation (auval, pluginval, clap-validator), a branded .pkg installer with the developer's logo, a EULA, a checkbox and an install-folder choice per format, and an uninstaller, one-command releases to GitHub with an optional "update available" notice, and Polar.sh license keys inside the plugin (a JUCE header, one seat per computer shared by every format and DAW, never blocking the audio thread). It also sets up a scratch folder (an external drive works) for build junk. Use it to sign, notarize, package, release or license a VST/AU/CLAP/AAX plugin, or to fix plugins a host or Gatekeeper rejects. For regular Mac apps use gainware-mac-app-framework.
license: Unlicense (public domain). See LICENSE in the repository.
---

# Gainware Plugin Framework

Takes an audio plugin (JUCE, iPlug2, or anything that builds `.component` /
`.vst3` / `.clap` / `.aaxplugin` bundles) from "it loads in my DAW" to a
product people can download, trust, buy and keep current:

1. **Scratch folder.** Build trees, signed copies, installers and test VMs go
   to a folder the developer picks (an external drive works). Set once,
   shared by every project.
2. **Apple Developer setup.** Developer ID Application + Installer
   certificates, app-specific password, notarization.
3. **Signing every format.** Inside-out with hardened runtime and timestamp;
   AAX through PACE's wraptool.
4. **Validation.** Signature checks, auval, pluginval, clap-validator.
5. **A branded installer.** One `.pkg`: the developer's logo, welcome page,
   EULA (Claude drafts it), a checkbox per format with the buyer's choice
   of the standard folder or their own, AU cache refresh, an uninstaller.
6. **One release command** (`publish-plugin.sh`): GitHub Release, optional
   `updates.json` for an in-plugin "new version" link, Polar download.
7. **Polar.sh licensing in the plugin.** A JUCE header: one activation per
   computer for every format and host, offline grace, nothing on the audio
   thread.

No Sparkle here: plugins live inside other apps' processes and in root-owned
folders, so users run the new installer instead (the plugin can tell them one
exists).

## This is a starting point: check it against today's tools

These steps and templates were written and tested in December 2026. The tools
they rely on (JUCE, the plugin SDKs and validators, Apple's signing and notarization tools, Polar's API, PACE) change over time. At Step 1, and whenever something fails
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
- Then `setup-scratch.sh --app "<Product Name>"`.

### Step 1: Survey (read-only, no questions yet)

Also check what has changed since this framework was written: the current
versions of the tools this project will use, per
[staying-current.md](references/staying-current.md).

| What | How |
|---|---|
| Framework | `CMakeLists.txt` with `juce_add_plugin` / a `.jucer` file → JUCE; `iplug2` → iPlug2; else ask how it builds |
| Formats built | `FORMATS` in CMake / Projucer exporters; look in the build output for `.component` `.vst3` `.vst` `.clap` `.aaxplugin` `.app` |
| Identity | AU manufacturer + plugin codes, bundle id, product name (permanent once shipped) |
| Architectures | `lipo -archs` on each bundle's binary; `CMAKE_OSX_ARCHITECTURES` |
| Minimum macOS | `CMAKE_OSX_DEPLOYMENT_TARGET` / the Xcode target |
| Existing licensing / installer | grep `license`, `Polar`, `pkgbuild`, `Packages` (`.pkgproj`) |
| Apple setup | `security find-identity -v` (Developer ID Application? Installer?) |
| AAX tools | `command -v wraptool` |
| GitHub | `gh auth status` |
| Git | `git status`. Don't pile onto someone's uncommitted work without saying so. |

### Step 2: One round of questions

Only what the project can't tell you:
- Which parts: signing + installer, releases, licensing, all?
- Apple Developer Program: already a member? (If not:
  [references/apple-developer.md](references/apple-developer.md) step 1
  first. Enrollment can take days, so start it now.)
- Formats to ship. If AAX: Avid/PACE approval done? (If not, it takes weeks:
  [references/plugin-formats.md](references/plugin-formats.md) "AAX". Ship
  the other formats first.) VST2 only with a Steinberg VST2 license.
- Install folders: let buyers pick another folder per format in the
  installer (the default), or always use the standard folders
  (`CUSTOM_LOCATIONS`)?
- Vendor/company name, a logo file (square PNG), support email.
- GitHub owner for the public **releases repo**; an "update available"
  notice in the plugin (needs a permanent `UPDATES_URL`)?
- Polar: org created yet? Price, computers per key, and what the unlicensed
  plugin does (periodic silence, noise, limited features, locked).

### Step 3: Build it

| Part | Read | Templates (copy into the project) |
|---|---|---|
| Release config + scripts | [release.md](references/release.md) | `templates/release.env.example` → `release.env`; `templates/scripts/*` → `packaging/`; `templates/gitignore.snippet` → `.gitignore` |
| Apple account, certificates, notarization | [apple-developer.md](references/apple-developer.md) | `sign-plugins.sh`, `templates/standalone.entitlements` → `packaging/` |
| Formats, AAX/PACE, validators | [plugin-formats.md](references/plugin-formats.md) | `build-plugins.sh`, `validate-plugins.sh` |
| Installer, logo, EULA, uninstaller | [installer-and-eula.md](references/installer-and-eula.md) | `make-installer-art.swift`, `make-plugin-pkg.sh`, `templates/installer/*` → `packaging/installer/` |
| Polar store | [polar-setup.md](references/polar-setup.md) | `polar-setup.sh`, `polar-upload.sh` |
| Licensing in the plugin | [plugin-licensing.md](references/plugin-licensing.md) | `templates/juce/PolarLicense.h` |
| "Update available" notice | [release.md](references/release.md) | `templates/juce/UpdateCheck.h` |
| Something broken | [troubleshooting.md](references/troubleshooting.md) | `doctor.sh`, `validate-plugins.sh` |

Run `packaging/doctor.sh` early and again at the end. It names every missing
prerequisite and the exact fix.

### Step 4: Prove it

- `export SIGNING_MODE=adhoc`, then `packaging/sign-plugins.sh &&
  packaging/validate-plugins.sh` passes (the variable must reach both).
- `SIGNING_MODE=adhoc packaging/make-plugin-pkg.sh`, then open the `.pkg`
  and click through it: logo in light and dark mode, EULA, a checkbox and a
  Location pop-up per format under Customize. (Install it only on a test Mac
  or VM.)
- With the real, notarized `.pkg`: install it on the developer's Mac and run
  `packaging/validate-plugins.sh --installed` (auval and pluginval on the
  installed copies). On a test Mac without the project: install, run
  `auval -v <type> <subtype> <manu>` (validate-plugins.sh prints the codes),
  load every format in a host, run the uninstaller.
- Licensing: the sandbox matrix in polar-setup.md plus the plugin rows in
  plugin-licensing.md.
- `packaging/publish-plugin.sh --dry-run` is clean.
- Walk [launch-checklist.md](references/launch-checklist.md) with the
  developer before the first public release.

## Steps that need a human (or computer use)

Browser and system-dialog steps: Apple Developer enrollment and both
certificates, the app-specific password, Avid and PACE sign-up, Polar
sign-up / payouts / access token, the first Keychain "Always Allow" prompt,
opening a host to load the plugin. If computer use is available (Claude
desktop app), offer to click through them with the developer watching.
Otherwise give exact click paths and wait. **Never ask for a secret in the
chat.** The developer types passwords into the prompts themselves (notary
profile, PACE password), and tokens go straight to the Keychain or a
git-ignored file.

## Rules that are never broken

1. **Permanent values:** AU manufacturer and plugin codes, VST3/CLAP/AAX
   ids, bundle names and id, `UPDATES_URL`. Confirm them with the developer
   and say they're permanent.
2. **Sign inside-out, never `codesign --deep` to sign,** and never `codesign`
   an AAX after wraptool.
3. **The `.pkg` is signed with Developer ID Installer,** notarized and
   stapled. Ad-hoc builds never ship (`publish-plugin.sh` refuses them).
4. **Publish order:** the installer downloads before `updates.json` points
   at it.
5. **Secrets never in the repo, the plugin or the chat.** The plugin ships
   only public values (Polar org id, checkout and portal URLs).
6. **Nothing slow on the audio thread.** It reads one atomic flag.
7. **Licensing fails open until the store exists, network trouble never
   takes a license away, and nothing locks mid-session.**
8. **Never install outside the standard plug-in folders,** and never delete
   anything but the exact bundles the product installs.
9. **Scratch is disposable.** Nothing worth keeping lives only there.
10. **The EULA is a draft, not legal advice.** Say so, and suggest a lawyer's
    review.

## Done means

Tell the developer: the commands they run from now on, which values are
permanent, where each secret lives and how it's backed up (both Developer ID
`.p12` files, the PACE account), and what you couldn't verify yet (for
example, AAX signing needs PACE's tools, and Gatekeeper's verdict needs a
download on another Mac).
