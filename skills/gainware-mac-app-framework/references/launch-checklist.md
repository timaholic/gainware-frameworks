# Launch checklist: what new Mac developers miss

Go through this with the developer before the first public release. Each
line has caught a real launch.

## Accounts and keys
- [ ] Apple Developer Program membership active (renews yearly; if it lapses,
      notarizing new builds stops, but shipped apps keep working).
- [ ] Developer ID Application (+ Installer if shipping a .pkg) certificate
      **exported as .p12 and backed up** offline.
- [ ] **Sparkle private key backed up** offline (`generate_keys -x`). Losing
      it means no shipped copy can ever update again.
- [ ] Polar payouts set up (Stripe Connect), so sales actually pay out.
- [ ] Every secret is in the Keychain, the CI secret store or a git-ignored
      file. Run `git log -p | grep -E 'polar_oat_[A-Za-z0-9]{10,}|BEGIN [A-Z ]*PRIVATE KEY'` to check.

## Permanent choices (decided on purpose)
- [ ] Bundle id.
- [ ] Feed URL (`SUFeedURL`): ideally on a domain the developer owns.
- [ ] Sparkle public key.

## The app
- [ ] `CFBundleVersion` scheme: a plain integer that goes up every release.
- [ ] Every Info.plist usage string the app needs (microphone, camera, local
      network, Apple Events…) and the matching hardened-runtime
      entitlements. Missing ones fail **silently** in notarized builds.
- [ ] "Check for Updates…" in the app menu, and a settings toggle for
      automatic checks.
- [ ] Ask to move to /Applications if launched from elsewhere (Sparkle can't
      update an app running from the DMG or Downloads).
- [ ] License screen: Buy first, then the key field, then "Find my key". A
      Manage License view with Deactivate This Mac.
- [ ] A log users can send (`os.Logger`, or a file in `~/Library/Logs/<App>.log`)
      with update and license events.
- [ ] Intel Macs: universal build (`UNIVERSAL=1`), or say "Apple silicon
      only" on the website and in the installer.
- [ ] Minimum macOS version stated on the website.

## The store and the website
- [ ] Product page: what it does, screenshots, system requirements, price,
      Buy button (the Polar checkout link), Download (GitHub Release / Polar).
- [ ] EULA page, privacy policy (what the app sends: license checks to
      Polar, update checks to the feed), refund policy, support email.
- [ ] Polar product description links the EULA. The receipt email tells
      buyers where the key and download are.
- [ ] A sandbox purchase walked end to end (polar-setup.md test matrix).

## Before telling anyone
- [ ] Downloaded the DMG/pkg in Safari **on a different Mac or a clean VM**:
      opens with no "unidentified developer" warning.
- [ ] Installed the previous build and updated it to this one through Sparkle.
- [ ] Activated a real license, relaunched offline, deactivated.
- [ ] `publish.sh --dry-run` clean. Then release.
