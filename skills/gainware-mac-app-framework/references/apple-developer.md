# Apple Developer account, signing and notarization

Goal: a user downloads the app, double-clicks it, and it opens with **no
"unidentified developer" or "Apple could not verify" warning**. That takes
three things together:

1. a **Developer ID Application** certificate (who made it),
2. the **hardened runtime** turned on when signing,
3. **notarization** by Apple, with the ticket **stapled** to the app and the DMG.

Missing any one gets the warning (or, on recent macOS, a block the user can
only get past in System Settings → Privacy & Security → "Open Anyway").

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
   xcrun notarytool store-credentials "myapp-notary" \
     --apple-id "you@example.com" --team-id "TEAMID1234"
   ```

3. Put the profile name in `release.env` as `NOTARY_PROFILE`. Check it:
   `xcrun notarytool history --keychain-profile "myapp-notary"`.

Never put the app-specific password in a file, a script or the repo. If it
leaks, revoke it at account.apple.com and make another.

### For CI: an App Store Connect API key instead

App Store Connect → Users and Access → Integrations → **Team Keys** → +
(Developer access). Download the `.p8` **once** (it can't be downloaded
again), and note the Key ID and Issuer ID. Then:

```sh
xcrun notarytool store-credentials "myapp-notary" \
  --key /secure/path/AuthKey_XXXXXX.p8 --key-id XXXXXX --issuer <issuer-uuid>
```

In CI, keep the `.p8` in the CI's secret store, never in the repo
(`.gitignore` already has `*.p8`).

## 4. What the scripts do with it

`build-app.sh` signs inside-out with `--options runtime --timestamp`.
`notarize.sh` zips the app, runs `notarytool submit --wait`, prints Apple's
log if rejected, staples, and re-zips. `make-dmg.sh` signs, notarizes and
staples the DMG too. Then:

```sh
spctl --assess --type execute --verbose "<App>.app"   # "accepted, source=Notarized Developer ID"
xcrun stapler validate "<App>.dmg"
```

**Why staple:** without the stapled ticket, Gatekeeper must reach Apple on
first launch. On a Mac with no internet (a stage, a studio, a plane), the
app is blocked.

## 5. Entitlements under the hardened runtime

The hardened runtime blocks some things unless the app asks for them in its
`.entitlements` (a non-sandboxed app needs only these, not the sandbox ones):

| Needs | Entitlement (set to true) | Also needs in Info.plist |
|---|---|---|
| Microphone / audio input | `com.apple.security.device.audio-input` | `NSMicrophoneUsageDescription` |
| Camera | `com.apple.security.device.camera` | `NSCameraUsageDescription` |
| Apple Events (controlling other apps) | `com.apple.security.automation.apple-events` | `NSAppleEventsUsageDescription` |
| Loading third-party plugins (AU/VST hosts) | `com.apple.security.cs.disable-library-validation` | — |
| JIT (rare) | `com.apple.security.cs.allow-jit` | — |

Without the entitlement, the feature fails silently in the notarized build
while working in debug builds. Local network access needs no entitlement, but
`NSLocalNetworkUsageDescription` (and `NSBonjourServices` for Bonjour) in
Info.plist.

Rules: keep the `.entitlements` file **free of XML comments** (codesign's
parser rejects some that `plutil` accepts). Add an entitlement only when a
notarized build demonstrably needs it.

## 6. Test like a user

A build that opens on the developer's Mac proves little: their Mac trusts
their own certificate and never quarantines local builds. Before the first
release:

1. Upload the DMG somewhere (or the GitHub Release), download it in Safari on
   **another Mac or a fresh macOS VM** (UTM or Parallels; keep the VM in the
   scratch `vm/` folder). The download gets the quarantine flag, just like a
   user's.
2. Open the DMG, drag to Applications, double-click. Expect only the normal
   "downloaded from the internet, open?" prompt that names the developer.
   Any "unidentified developer" / "could not verify" text = not notarized or
   not stapled.

## 7. Xcode projects

- Target → Signing & Capabilities: Team set, **Hardened Runtime** capability
  added (it's on by default for new macOS targets).
- `build-app.sh` with `BUILD_SYSTEM=xcode` runs `xcodebuild archive` then
  `-exportArchive` with `ExportOptions.plist` (`method` = `developer-id`,
  `teamID` = yours). This is the same as Organizer → Distribute App → Direct
  Distribution, done from the command line.
- Xcode embeds and signs Sparkle correctly on export. Don't add a "codesign
  --deep" build phase.
