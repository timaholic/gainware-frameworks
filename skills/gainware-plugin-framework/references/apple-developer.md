# Apple Developer account, signing and notarization (plugins)

Goal: a user runs the installer, opens their DAW, and the plugin loads, with
**no "unidentified developer" warning and no "malware" block**. For plugins
that takes:

1. a **Developer ID Application** certificate to sign every bundle
   (`.component`, `.vst3`, `.clap`, the standalone `.app`),
2. a **Developer ID Installer** certificate to sign the `.pkg`
   (plugins almost always ship as a `.pkg`, so this one is required),
3. the **hardened runtime** and a secure timestamp on every bundle,
4. **notarization** of the `.pkg` (it covers every bundle inside), stapled.

Skip any one and some hosts refuse the plugin, or macOS shows "can't be
opened because Apple cannot check it for malicious software" the first time a
host scans it.

AAX for Pro Tools needs a further step, PACE signing: see
[plugin-formats.md](plugin-formats.md).

## 1. Join the Apple Developer Program (one time)

- Needs an Apple Account with **two-factor authentication** on.
- Enroll at **developer.apple.com/programs/enroll**. It costs **US$99 a year**.
  Developer ID and notarization are not available on a free account.
- **Individual**: your legal name is shown as the developer. Usually approved
  within a day or two.
- **Organization**: the company name is shown. It needs a **D-U-N-S number**
  for the legal entity (free from Dun & Bradstreet, can take a week or more),
  and the enrolling person must be able to sign for the company.
- Enrolling through the **Apple Developer app** (iPhone/iPad/Mac) is often
  faster than the website.
- The **Team ID** (10 characters) is at developer.apple.com → Account →
  Membership details. Put it in `release.env` as `TEAM_ID`.

## 2. Create the Developer ID certificates

Only the **Account Holder** can create Developer ID certificates (other team
roles can't).

**In Xcode (easiest):** Xcode → Settings → Accounts → add the Apple Account →
select the team → **Manage Certificates…** → **+** → **Developer ID
Application**. Add **Developer ID Installer** too if you ship a `.pkg`
(plugins, installers with helpers).

**Without Xcode:** developer.apple.com → Certificates, IDs & Profiles →
Certificates → + → Developer ID Application. It asks for a Certificate
Signing Request: Keychain Access → Certificate Assistant → Request a
Certificate From a Certificate Authority → "Saved to disk". Upload it,
download the `.cer`, and double-click it to install.

Check it:

```sh
security find-identity -v -p codesigning
#  1) ABCDEF... "Developer ID Application: Jane Doe (TEAMID1234)"
```

Copy the quoted name into `release.env` as `DEVELOPER_ID_APP`.

**Back it up now.** Keychain Access → My Certificates → right-click the
Developer ID Application identity (it has a private key under it) → Export →
`.p12` with a strong password. Store it offline (password manager, encrypted
drive). Apple limits how many Developer ID certificates you can create. A lost
private key means a new certificate, and existing builds stay valid either
way.

A Developer ID certificate is valid for 5 years. Apps signed with a
timestamp (`--timestamp`, which the scripts always use) keep working after it
expires. Only new builds need the new certificate.

## 3. App-specific password + notary profile (one time per Mac)

Notarization logs in as you, so it needs a password made just for it.

1. Go to **account.apple.com** → Sign-In and Security → **App-Specific
   Passwords** → **+**. Name it e.g. "notarytool". Copy the
   `xxxx-xxxx-xxxx-xxxx` password.
2. Store it in the Keychain under a profile name. Have the **developer run
   this in their own Terminal**: it prompts for the password, so the
   password never passes through the chat or shell history:

   ```sh
   xcrun notarytool store-credentials "myplugin-notary" \
     --apple-id "you@example.com" --team-id "TEAMID1234"
   ```

3. Put the profile name in `release.env` as `NOTARY_PROFILE`. Check it:
   `xcrun notarytool history --keychain-profile "myplugin-notary"`.

Never put the app-specific password in a file, a script or the repo. If it
leaks, revoke it at account.apple.com and make another.

### For CI: an App Store Connect API key instead

App Store Connect → Users and Access → Integrations → **Team Keys** → +
(Developer access). Download the `.p8` **once** (it can't be downloaded
again), and note the Key ID and Issuer ID. Then:

```sh
xcrun notarytool store-credentials "myplugin-notary" \
  --key /secure/path/AuthKey_XXXXXX.p8 --key-id XXXXXX --issuer <issuer-uuid>
```

In CI, keep the `.p8` in the CI's secret store, never in the repo
(`.gitignore` already has `*.p8`).

## 4. What the scripts do with it

- `sign-plugins.sh` copies each bundle to `<scratch>/signed/<format>/` and
  signs it inside-out (nested frameworks and dylibs first, then the bundle)
  with `--options runtime --timestamp`. Never `codesign --deep` to sign.
- Plugin bundles get **no entitlements**: they run inside the host process
  and get the host's. The standalone app gets
  `packaging/standalone.entitlements` (`com.apple.security.device.audio-input`
  plus `NSMicrophoneUsageDescription` in its Info.plist, or input is silent).
- `make-plugin-pkg.sh` signs the installer with **Developer ID Installer**,
  notarizes it, staples it and checks the result:

```sh
pkgutil --check-signature MyPlugin-1.0.0.pkg     # "Developer ID Installer: ..."
spctl -a -vvv -t install MyPlugin-1.0.0.pkg      # "accepted, source=Notarized Developer ID"
xcrun stapler validate MyPlugin-1.0.0.pkg
```

- Notarizing the `.pkg` registers a ticket for every bundle inside it, so the
  bundles don't need their own submission. Only if you ALSO offer the bundles
  as a zip, run `sign-plugins.sh --notarize` (it submits a zip of the signed
  bundles and staples each one).

**Why staple:** without the stapled ticket, Gatekeeper must reach Apple the
first time the installer opens. Studios and stage machines are often offline.

## 5. JUCE, CMake and Xcode settings

- Let the build sign **ad-hoc or not at all** and leave Developer ID signing
  to `sign-plugins.sh`. JUCE's CMake `juce_add_plugin` plus `-G Xcode` signs
  "to run locally" by default, which is fine: `sign-plugins.sh` re-signs.
- Build **universal** (`-DCMAKE_OSX_ARCHITECTURES="arm64;x86_64"`): Intel
  Macs, and hosts running under Rosetta, still need the x86_64 slice. If you
  ship Apple silicon only, set `PKG_ARCHS=arm64` so Intel Macs are refused at
  install time instead of seeing a plugin that never loads.
- Set the deployment target (`-DCMAKE_OSX_DEPLOYMENT_TARGET`) to
  `MACOS_MIN` from release.env.
- An AU's **manufacturer code** (4 characters) must contain at least one
  capital letter: Apple reserves all-lowercase codes. The plugin code must be
  unique per product. Both are permanent once shipped: presets and sessions
  refer to them.

## 6. Test like a user

A plugin that loads on the developer's Mac proves little: their Mac trusts
their own certificate and never quarantines local builds. Before the first
release:

1. Upload the `.pkg` (the GitHub Release works), download it in Safari on
   **another Mac or a fresh macOS VM** (UTM or Parallels; keep the VM in the
   scratch `vm/` folder).
2. Run the installer: the logo, welcome page and EULA show; no warning
   about the developer.
3. Open a host (GarageBand or Logic for AU, REAPER's free trial covers VST3,
   CLAP and AU) and load each format. Logic runs its own AU validation
   the first time; a failure there hides the plugin.
4. On the test Mac, run `auval -v <type> <subtype> <manu>` for the AU
   (`validate-plugins.sh` prints the three codes) and, if installed,
   `pluginval --strictness-level 5 --validate <installed bundle>`. On the
   developer's Mac, after installing the real `.pkg`,
   `packaging/validate-plugins.sh --installed` does both for every format.
