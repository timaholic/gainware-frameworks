# The branded plugin installer and the EULA

Plugin buyers expect one double-click installer: Introduction → License
(Agree) → Installation Type (pick formats) → Install → Summary. With the
developer's logo in the corner, in light and dark mode.

`make-plugin-pkg.sh` builds exactly that from the signed bundles:

| Page / part | Source |
|---|---|
| Logo, bottom-left | `packaging/installer/background.png` (made by `make-installer-art.swift`) |
| Introduction | `packaging/installer/welcome.html` |
| License (Agree / Disagree) | `packaging/installer/license.html`, the EULA |
| Installation Type → **Customize** | one checkbox per format the project ships (Audio Unit, VST3, VST2, CLAP, AAX, Standalone app), each with a **Location** pop-up: the standard folder, or one the buyer picks |
| Summary | `packaging/installer/conclusion.html` |
| Always installed, hidden | `EXTRA_PAYLOAD` (factory presets, docs) and the uninstaller |

## The logo art (one command)

Ask the developer for a logo: a square PNG with transparency (the plugin's
icon or the company logo, 1024×1024 is ideal). Then:

```sh
swift packaging/make-installer-art.swift path/to/logo.png "My Plugin"
```

It writes `packaging/installer/background.png`: 600×400, **transparent**, the
logo trimmed of empty margins and set in a 128-point box with even margins
in the window's bottom-left corner, under the step list. `make-plugin-pkg.sh`
declares it as both `<background>` and `<background-darkAqua>`; without the
dark one the logo disappears in Dark Mode. (It also writes a DMG background,
which plugins don't use; delete it or ignore it.)

Open the PNG and look at it before building. A designer can replace it with
their own 600×400 art.

## The pages

Copy `templates/installer/welcome.html` and `conclusion.html` into
`packaging/installer/` and replace every double-underscore placeholder
(`make-plugin-pkg.sh` refuses to build while one is left):

- **welcome:** one sentence about the plugin, the macOS requirement, the
  formats, "Customize lets you choose formats", "close your music software
  first".
- **conclusion:** rescan in the DAW, how to activate, where the key is (the
  Polar portal), how to update (run the next installer) and uninstall, and
  support contact.

Preview without signing:

```sh
SIGNING_MODE=adhoc packaging/sign-plugins.sh
SIGNING_MODE=adhoc packaging/make-plugin-pkg.sh
open "<scratch>/dist/MyPlugin-1.0.0.pkg"      # click through; don't install unless on a test Mac
```

Check the logo in light AND dark mode (System Settings → Appearance), the
EULA page, and the format checkboxes under Customize.

## The EULA: Claude drafts it

Write `packaging/installer/license.html` from
`templates/installer/license-template.html`. **Ask the developer** (one
round):

1. Legal name of the seller (person or company), country/state, contact email.
2. What a license allows: personal or commercial use (music released
   commercially with the plugin must be allowed; say so plainly), how many
   computers per key (match the Polar activation limit), one person or a
   whole studio.
3. Demo terms: what the unlicensed plugin does.
4. Updates: all future versions, or until the next major version?
5. Refund policy (Polar's terms apply at checkout; say what the developer
   adds).
6. Data: anything sent besides license checks and the optional update check?
7. Third-party code: JUCE (its licence terms depend on the developer's JUCE
   plan; name it), the VST3 SDK (MIT since SDK 3.8; older SDKs: Steinberg's
   licence or GPLv3. Either way: "VST is a trademark of Steinberg Media
   Technologies GmbH"), CLAP (MIT), AAX (Avid's terms), any
   others.

Write each section in plain language: 1 License grant (including that
**audio made with the plugin belongs to the user**) · 2 License keys,
activations, demo · 3 Restrictions (no reverse engineering, redistribution,
key sharing, circumventing the license check) · 4 Updates · 5 Ownership and
third-party software (with the trademark notices) · 6 Data and privacy
(license checks send the key and a computer name to Polar; the update check
reads a file from GitHub) · 7 Refunds and termination · 8 No warranty · 9
Limitation of liability · 10 Governing law · 11 Contact.

Rules:
- Tell the developer plainly: **this is a draft written by an AI, not legal
  advice.** Have a lawyer review it, especially for selling in the EU or to
  businesses.
- Keep it consistent with the Polar product (seats, refund window) and with
  what the plugin actually does.
- Put the same text where buyers see it before paying: an `/eula` page on the
  website, linked from the Polar product description.

## What make-plugin-pkg.sh handles

- **One component package per format** the project ships (each `*_BUNDLE`
  set in release.env), each its own visible choice, selected by default.
  Buyers untick what they don't use: AAX without Pro Tools, VST2 when their
  DAW takes VST3.
- **A folder per format:** each choice has `customLocation`, so Customize
  shows a **Location** pop-up next to it. It starts at the standard folder;
  "Other…" picks another on the startup disk. The choice's description says
  what that means: AU hosts and Pro Tools only scan their standard folders,
  and a VST/VST3/CLAP folder of the buyer's own must be added to the DAW's
  plug-in folders. `CUSTOM_LOCATIONS` in release.env lists the formats that
  get the pop-up (default all; `""` for none). Other drives are not offered:
  `rootVolumeOnly`.
- **Location record:** each format's postinstall writes where it really went
  (`key<TAB>path`) to
  `/Library/Application Support/<Vendor>/<Product>/install-locations.txt`.
  Installer passes the chosen folder to the scripts as `$2`, so this is
  exact. The next installer and the uninstaller read it.
- **Non-relocatable bundles:** otherwise Installer "upgrades" a stray copy of
  the plugin elsewhere on disk (a build folder, a backup drive) and the
  plug-in folder stays empty. Checked again after signing.
- **No stale files, no duplicates:** each format's preinstall removes the
  previous bundle of exactly the same name in the folder being installed
  into, and the one the location record says a previous install put in
  another folder. A host never finds two copies.
- **AU cache refresh:** the AU component's postinstall restarts
  `AudioComponentRegistrar`, so Logic and GarageBand see the new version.
- **Standalone app ownership:** it installs as root; the postinstall hands it
  to the logged-in user (otherwise trashing it asks for an admin password).
- **Architectures and macOS floor:** `hostArchitectures` from `PKG_ARCHS`
  (and it refuses to build if a bundle lacks a slice PKG_ARCHS promises), and
  `MACOS_MIN` in `volume-check`. `rootVolumeOnly`: plugins go on the startup
  disk.
- **Uninstaller:** `Uninstall <Product>.command`, installed into
  `/Library/Application Support/<Vendor>/<Product>/` and copied to `dist/`.
  For each format it removes the recorded path (a custom folder included),
  else the standard one, and only a path ending in the bundle's exact name.
  Then the extras (only the files the installer put there, then folders left
  empty), the record, and the package receipts. It keeps the license
  file, so a reinstall needs no key. Users run the installed copy (a
  downloaded `.command` would be quarantined and blocked).
- **Signing:** Developer ID **Installer** (not Application), notarized,
  stapled, verified with `pkgutil --check-signature` and `spctl -t install`.

`EXTRA_PAYLOAD` items install at their fixed folder, copied over the previous
version and never deleted first, so a user file saved inside survives an
update. Factory presets belong there; users' own presets belong in
`~/Music/<Vendor>/<Product>` or
`~/Library/Application Support/<Vendor>/<Product>`, which the installer and
uninstaller never touch.

### Test the choices without clicking

```sh
installer -pkg "<scratch>/dist/<Product>-<version>.pkg" -target / -showChoiceChangesXML
```

lists every format's choice and its default `customLocation`. To see the
pages and the Location pop-ups, open the `SIGNING_MODE=adhoc` preview and
click Customize (don't install a preview).
