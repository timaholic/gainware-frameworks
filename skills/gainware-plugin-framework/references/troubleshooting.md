# Troubleshooting plugins

Run `packaging/doctor.sh` and `packaging/validate-plugins.sh` first: they
catch most of these.

## The host doesn't show the plugin

| Symptom | Cause | Fix |
|---|---|---|
| Logic / GarageBand: missing, or the old version | AU registration cache | quit the host, `killall -9 AudioComponentRegistrar`, reopen (the installer's postinstall does this) |
| Logic: listed as "failed" in Plug-in Manager | AU validation failed | `auval -v <type> <subtype> <manu>` on the installed AU; fix what it reports, then "Reset & Rescan Selection" |
| No host sees the AU at all | no or wrong `AudioComponents` entry in the bundle's Info.plist, or an all-lowercase manufacturer code | `validate-plugins.sh` prints the entry; codes need a capital letter |
| A format installed into a custom folder doesn't show | the buyer picked another folder in Customize > Location; AU hosts and Pro Tools only scan their standard folders, other hosts only the folders they're told about | add the folder to the DAW's plug-in folders, or reinstall with the standard location (the installer removes the old copy); `cat "/Library/Application Support/<Vendor>/<Product>/install-locations.txt"` shows where each format went |
| One format missing after install | the user unticked it under Customize, or the bundle path in release.env pointed at the wrong build | `pkgutil --pkgs | grep <bundle id>` shows what was installed |
| Two versions show up | an old copy in `~/Library/Audio/Plug-Ins/...` (often from `COPY_PLUGIN_AFTER_BUILD`) shadows the new one in `/Library/...` | delete the per-user copy |
| Works on Apple silicon, missing on Intel (or under Rosetta) | no x86_64 slice | build universal; `lipo -archs` on the binary |
| Pro Tools: AAX missing | not PACE-signed (retail Pro Tools refuses unsigned AAX), or installed to the wrong folder | `wraptool verify`; folder is `/Library/Application Support/Avid/Audio/Plug-Ins` |

## Gatekeeper and signing

| Symptom | Cause | Fix |
|---|---|---|
| "can't be opened because Apple cannot check it for malicious software" when a host scans | bundle not signed with Developer ID, no hardened runtime, or the installer wasn't notarized | `validate-plugins.sh`; rebuild with `sign-plugins.sh` + `make-plugin-pkg.sh` |
| Installer says "unidentified developer" | `.pkg` signed with the Application certificate, not signed, or not stapled | needs **Developer ID Installer**; `pkgutil --check-signature`, `xcrun stapler validate` |
| `codesign` fails: "resource fork, Finder information, or similar detritus" | extended attributes in the bundle | `sign-plugins.sh` runs `xattr -cr` on the copy; check the source isn't on exFAT |
| `codesign --verify` fails after AAX signing | something re-signed the AAX after wraptool | never `codesign` an AAX after wraptool |
| Notarization "Invalid" | the log names the file: usually a nested dylib/framework not signed, no timestamp, or no hardened runtime | `xcrun notarytool log <id> --keychain-profile <profile>`; `sign-plugins.sh` signs nested code first |
| notarytool: "HTTP status code: 401" | the app-specific password was revoked, or the notary profile is from another Apple account | make a new app-specific password; `xcrun notarytool store-credentials` again |
| productsign: "no identity found" | the Developer ID Installer certificate isn't in this Mac's Keychain | create it (Account Holder only) or import the team's `.p12` |

## The installer

| Symptom | Cause | Fix |
|---|---|---|
| Install "succeeds" but the plug-in folder is empty | relocatable bundle: Installer updated a stray copy elsewhere | `make-plugin-pkg.sh` sets `BundleIsRelocatable=false` and checks it; for an old installer, find the stray copy with `mdfind "kMDItemCFBundleIdentifier == '<id>'"` |
| Logo missing in Dark Mode | no `background-darkAqua` | `make-plugin-pkg.sh` writes both |
| Logo too big, cut off, or not in the corner | art not 600×400 or not transparent | regenerate with `make-installer-art.swift` |
| No Location pop-up in Customize | the format isn't in `CUSTOM_LOCATIONS`, or a hand-edited distribution.xml dropped `customLocation` | `installer -pkg <pkg> -target / -showChoiceChangesXML` lists each choice's customLocation |
| The Customize button doesn't show | `customize="never"` in a hand-edited distribution.xml | `make-plugin-pkg.sh` uses `customize="allow"` |
| "can't be installed on this computer" | `hostArchitectures` or `MACOS_MIN` excludes the Mac | check `PKG_ARCHS` and `MACOS_MIN` in release.env |

## Licensing in the plugin

| Symptom | Cause | Fix |
|---|---|---|
| Each DAW asks for the key again | the license stored per host (PropertiesFile in the host's domain) or inside a sandbox container | use the shared file in `~/Library/Application Support/<Vendor>/<Product>/`; see plugin-licensing.md about sandboxed hosts |
| Every activation fails with HTTP 403 and "error code: 1010" | Cloudflare rejected the User-Agent | send `User-Agent: <Product>/<version> (macOS)` |
| Audio dropouts when the session opens | network or file I/O on the audio thread | the audio thread reads `isUnlocked()` only |
| 40 instances → 40 requests | validating per instance | `PolarLicense::shared()` + `launchCheckAsync()` once per process |
| Users lost their license on a plane | treating "offline" as "invalid" | only Polar's definite answers remove a license (the header already does this) |
| "That license key is for a different product" | `acceptedBenefitIds` doesn't list this product's license benefit | add its id (lower case) |
