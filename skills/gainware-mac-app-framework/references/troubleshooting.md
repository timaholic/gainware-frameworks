# Troubleshooting

Run `packaging/doctor.sh` and `packaging/verify-bundle.sh` first. Most
failures below are silent in the field, so check the actual cause before
changing code.

## Updates

| Symptom | Cause | Fix |
|---|---|---|
| App dies at launch, no log, only in the packaged app | Sparkle.framework not embedded, or no rpath | `verify-bundle.sh`; SwiftPM: the `-rpath @executable_path/../Frameworks` linker flag |
| SwiftPM app crashes at launch (or on first use of a feature) on customers' Macs only: "could not load resource bundle" | `Bundle.module` from `swift build` only looks at the .app root and the developer's build folder | `Bundle.appResources(...)` (`templates/swift/ResourceBundle.swift`), or build with Xcode; release-pipeline.md "resource bundles" |
| "An error occurred while downloading/extracting the update" | feed published before the DMG was downloadable; DMG rebuilt after signing the feed; asset URL 404 | re-run `publish.sh` (it waits for HTTP 200 and signs the final bytes); `curl -IL <enclosure url>` |
| "The update is improperly signed" | the feed was signed with a key that isn't the app's `SUPublicEDKey`, or an unsigned item | `appcast.sh` checks both. Never change `SUPublicEDKey` in a shipped app. |
| No update offered | `BUILD_NUMBER` not higher than the installed `CFBundleVersion`; the user skipped that version; feed cached (Pages: up to 10 min) | bump `BUILD_NUMBER`; "Check for Updates…" ignores skips |
| Menu-bar app: update never appears at launch | the background find opens behind other apps | `UpdaterController`'s probe → present pattern; don't "simplify" it |
| Logs say "found update" but no dialog | `checkForUpdates()` called while the probe session was open | present from `didFinishUpdateCycleFor`, as the template does |
| `generate_appcast` / `generate_keys` hangs with no output | the Keychain permission prompt is waiting (maybe off-screen, or over SSH) | run once at the Mac, click **Always Allow** |
| Update fails: "can't be installed from this location" | app running from the DMG or translocated from Downloads | user moves it to /Applications |
| Every old version's download 404s after a release | old DMGs were in the `generate_appcast` folder, so their URLs got rewritten | regenerate with only the new DMG + the previous feed (`appcast.sh` does this) |
| "Duplicate updates are not supported" | two archives (DMG + zip) of one version in the folder | `appcast.sh` stages only the DMG |

Rehearsal: install an older build, `defaults write <bundle-id> SUFeedURL <test feed>`,
launch, switch to another app, and watch for the dialog to come to the
front. Delete the override afterwards.

## Signing and notarization

| Symptom | Cause | Fix |
|---|---|---|
| Notarization "Invalid", the log names a path inside Sparkle.framework | nested Sparkle helpers not signed with hardened runtime + timestamp | sign inside-out (`build-app.sh`); never `codesign --deep` to sign |
| "The executable does not have the hardened runtime enabled" | missing `--options runtime` / Hardened Runtime capability | `build-app.sh` adds it; Xcode: Signing & Capabilities |
| "resource fork, Finder information, or similar detritus not allowed" | xattrs from an external or synced drive | `xattr -cr` the bundle before signing (`build-app.sh` does) |
| codesign fails on an entitlements file that `plutil` accepts | XML comments in `.entitlements` | remove all comments |
| Works in Xcode, microphone/camera silent in the notarized build | missing hardened-runtime entitlement | `com.apple.security.device.audio-input` / `.camera` (apple-developer.md) |
| `hdiutil create` "Operation not permitted" | the DMG volume name equals the app name | `make-dmg.sh` uses "<App> Installer" |
| "unidentified developer" on users' Macs | not notarized, or not stapled and the Mac is offline | `notarize.sh` + `make-dmg.sh`; `spctl -a -vv` must say "Notarized Developer ID" |
| `notarytool` 401 | wrong or revoked app-specific password, wrong team id | re-run `xcrun notarytool store-credentials` |
| `productsign`: no identity found | the Installer certificate is missing (or was made via an openssl CSR, with the key outside the Keychain) | create **Developer ID Installer** in Xcode → Manage Certificates |
| CSSMERR_TP_NOT_TRUSTED | Apple's intermediate certificate missing | install "Developer ID Certification Authority (G2)" from apple.com/certificateauthority |
| Universal SwiftPM build fails: "unable to find XCBuild" | Command Line Tools selected | `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` |

## Licensing

| Symptom | Cause | Fix |
|---|---|---|
| Every call returns 403 with `error code: 1010` | Cloudflare rejected the User-Agent | send `MyApp/1.0 (macOS)` (the template does) |
| "That license key wasn't found" for a real key | key typed in lower case, wrong org id (sandbox vs production), extra characters | upper-case retry (template); check `PolarOrganizationID` / `PolarEnvironment` |
| Seat-limit error for a customer with one Mac | old activations (reinstalls, dead Macs) | customer portal → deactivate; or Polar dashboard |
| Password prompt on every launch | license (or anything) stored in the Keychain by a differently-signed build | use UserDefaults / a file (the template does) |
| Licensed users locked out while offline | code treats network errors as "invalid" | only Polar's definite answers remove a license (template rules) |
| Gate shows in a debug build / doesn't show in release | `gateEnforced` rules | DEBUG is off unless `GMF_LICENSE_FORCE=1`; release needs org id + checkout URL |
| Scripts get 422 "Setting organization_id is disallowed" | `organization_id` in a create body with an org token | leave it out (fine as a GET query filter) |
| Scripts get 403 insufficient_scope | the Organization Access Token lacks a scope | make a new token with the scopes listed in the script header |
