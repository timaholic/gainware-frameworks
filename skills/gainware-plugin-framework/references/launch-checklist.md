# Launch checklist: what new plugin developers miss

Go through this with the developer before the first public release.

## Accounts and keys
- [ ] Apple Developer Program membership active (renews yearly; if it lapses,
      notarizing stops, but shipped plugins keep working).
- [ ] **Developer ID Application AND Developer ID Installer** certificates,
      both **exported as .p12 and backed up** offline.
- [ ] AAX: Avid developer approval, PACE account, wrap GUID, iLok. Start
      weeks before launch.
- [ ] Polar payouts set up, so sales actually pay out.
- [ ] Every secret is in the Keychain or a git-ignored file
      (`git log -p | grep -E 'polar_oat_[A-Za-z0-9]{10,}|BEGIN [A-Z ]*PRIVATE KEY'` finds none).

## Permanent choices (decided on purpose)
- [ ] AU manufacturer code (with a capital letter) and plugin code.
- [ ] VST3 class ids / CLAP id / AAX ids (JUCE derives VST3's from the codes).
- [ ] Bundle file names and bundle id.
- [ ] `UPDATES_URL`, if used.

## The plugin
- [ ] Universal binary (arm64 + x86_64), or "Apple silicon only" stated on
      the website and `PKG_ARCHS=arm64`.
- [ ] Minimum macOS stated, and matching `MACOS_MIN`.
- [ ] pluginval at strictness 10 passes for AU and VST3; `auval` passes;
      clap-validator passes for CLAP.
- [ ] Old sessions reopen with the same sound (state versioning), including
      on an unlicensed machine.
- [ ] Unlicensed behaviour decided and gentle: no crash, no refusing to load,
      no surprise silence in a mix.
- [ ] License panel: Buy, key field, Activate, "Find my key", Deactivate
      This Computer.
- [ ] Tested in at least: Logic or GarageBand (AU), REAPER or Live (VST3),
      a CLAP host if shipping CLAP, Pro Tools if shipping AAX. Mono and
      stereo, 44.1 and 96 kHz, small and large buffers, offline bounce.
- [ ] Standalone app (if shipped): microphone permission prompt appears,
      input works in the notarized build.

## The store and the website
- [ ] Product page: what it does, audio demos, screenshots, formats, system
      requirements, price, Buy (Polar checkout), demo download.
- [ ] EULA page, privacy policy (license checks to Polar, update check to
      GitHub), refund policy, support email.
- [ ] "VST is a trademark of Steinberg Media Technologies GmbH" wherever VST3
      is named; any JUCE splash/credit your JUCE licence requires.
- [ ] A sandbox purchase walked end to end (polar-setup.md test matrix).

## Before telling anyone
- [ ] Downloaded the `.pkg` in Safari **on a different Mac or a clean VM**:
      no developer warning; each format loads in a host.
- [ ] Installed over the previous version: the host shows the new version,
      sessions still open.
- [ ] Ran the uninstaller: every format gone, license kept.
- [ ] Activated a real license, reopened offline, deactivated.
- [ ] `publish-plugin.sh --dry-run` clean. Then release.
