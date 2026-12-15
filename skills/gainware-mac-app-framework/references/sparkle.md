# Sparkle 2: auto-updates

Sparkle is the standard open-source updater for Mac apps outside the App
Store (sparkle-project.org). The installed app reads an **appcast** (an RSS
feed) at `SUFeedURL`, finds a newer `sparkle:version`, downloads the DMG,
checks its **EdDSA signature** against `SUPublicEDKey`, and installs it.

## Decide first (and tell the developer these are permanent)

| Value | Recommendation | Why it matters |
|---|---|---|
| Feed URL (`SUFeedURL`) | A domain the developer owns if they have one (`https://example.com/myapp/appcast.xml`). Otherwise GitHub Pages: `https://<owner>.github.io/<app>-releases/appcast.xml` | Every shipped copy reads this URL forever. A GitHub Pages URL is tied to that owner + repo name: renaming either breaks updates for everyone. A custom domain can move hosts later. |
| Signing key | One key per developer, shared by their apps, **or** one per app (`--account`) | The public half is baked into every copy. Losing the private half means no copy in the field can ever be updated again. |
| Check interval | 86400 (daily). Hourly (3600) for apps that run for days. | The launch probe (below) covers apps that are opened and quit. |
| Automatic install | `SUAutomaticallyUpdate` = false: the user clicks Install | Safer for apps that must not restart unexpectedly. |

## 1. Add the package

**Xcode:** File → Add Package Dependencies → `https://github.com/sparkle-project/Sparkle`
→ Up to Next Major from the latest 2.x → add the **Sparkle** library to the
app target. Xcode embeds it ("Embed & Sign") automatically.

**SwiftPM-only app:** in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.0"),
],
targets: [
    .executableTarget(
        name: "MyApp",
        dependencies: [.product(name: "Sparkle", package: "Sparkle")],
        // Sparkle is a binary framework the app finds at
        // Contents/Frameworks. Without this rpath the app dies in dyld at
        // launch, before its first log line.
        linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
    ),
]
```

Keep Sparkle on the **app target only**. Engine/library targets stay
dependency-free so tests run without it. `build-app.sh` embeds
`Sparkle.framework` and signs it.

## 2. Create the signing key (once per developer, on the release Mac)

Sparkle's tools come with the package: `<scratch>/spm/artifacts/sparkle/Sparkle/bin/`
(SwiftPM) or `<scratch>/SourcePackages/artifacts/sparkle/Sparkle/bin/` (Xcode).

`<App>` is the app name without spaces ("My App" → `MyApp`):

```sh
. ~/.config/gainware-frameworks/config.env     # sets GMF_SCRATCH_ROOT
BIN="$(dirname "$(find "$GMF_SCRATCH_ROOT/<App>" -name generate_keys -type f | head -1)")"
"$BIN/generate_keys"            # creates the key in the login Keychain (or reuses the existing one) and prints the PUBLIC key
"$BIN/generate_keys" -p         # print the public key again
```

- macOS shows a Keychain prompt. Click **Always Allow**. Scripts that read
  the key later otherwise hang with no output, waiting for that prompt.
- Copy the printed public key into `release.env` (`SPARKLE_PUBLIC_ED_KEY`)
  and, for Xcode projects, into the Info.plist (`SUPublicEDKey`).
- **Back up the private key immediately**, and tell the developer it is the
  one irreplaceable thing here:
  `"$BIN/generate_keys" -x ~/Desktop/sparkle-private-key.txt` → move it to a
  password manager or encrypted drive → delete the file. On another Mac,
  import with `generate_keys -f <file>`.
- If the developer already has a Sparkle key from another app,
  `generate_keys` reuses it. That's fine: one key can sign many apps. For a
  separate key per app use `--account <name>` and set `SPARKLE_KEY_ACCOUNT`.
- **Never rotate the key of a shipped app.** Copies in the field trust only
  the key they were built with. (A rotation is a two-release process in
  Sparkle's docs. Avoid it.)

## 3. Info.plist keys

SwiftPM: `templates/Info.plist` already has them, filled from `release.env`.
Xcode: add the keys from `templates/Info.plist.keys.xml` to the target's
Info.plist.

| Key | Value |
|---|---|
| `SUFeedURL` | the feed URL (https only) |
| `SUPublicEDKey` | the 44-character public key |
| `SUEnableAutomaticChecks` | true (otherwise Sparkle asks the user on the 2nd launch) |
| `SUScheduledCheckInterval` | seconds, e.g. 86400 |
| `SUAutomaticallyUpdate` | false |

`CFBundleVersion` (`BUILD_NUMBER`) must go up with every release. That's the
number Sparkle compares. `CFBundleShortVersionString` is only what users see.

## 4. The code

Copy `templates/swift/UpdaterController.swift` into the app target.

SwiftUI:

```swift
@main
struct MyApp: App {
    @StateObject private var updater = UpdaterController()
    var body: some Scene {
        WindowGroup { ContentView() }
            .commands { CommandGroup(after: .appInfo) { CheckForUpdatesButton(updater: updater) } }
    }
}
```

AppKit: create one `UpdaterController()` in the app delegate (keep a strong
reference) and point a "Check for Updates…" menu item at
`#selector(UpdaterController.checkForUpdates(_:))` with the controller as
target.

Optional: `updater.isBusy = { recorder.isRecording }`, so no update dialog or
relaunch happens mid-task.

### Why the controller probes at launch (don't simplify it away)

Each of these looks right and fails **silently**:

1. **Relying on the scheduler alone.** It checks once per interval. Opening
   the app the day after a release, inside the interval, finds nothing.
2. **`checkForUpdatesInBackground()` at launch in a menu-bar app.** Sparkle
   shows the find *behind other applications*. Nobody sees it.
3. **Calling `checkForUpdates()` from `didFindValidUpdate`.** The probe's
   session is still open, so Sparkle ignores the call. Nothing appears.
4. **Assuming the probe always answers.** Right after launch Sparkle
   sometimes drops `checkForUpdateInformation()` with no callback at all.

So the controller: probes without UI → on a find, *arms* → in
`didFinishUpdateCycleFor` (probe session closed) + 0.5 s, presents via the
user-initiated path, which always comes to the front → a 20 s watchdog
retries a dropped probe up to 3 times → honors "Skip This Version" → silent
when up to date.

## 5. Sandboxed apps (only if the app has the App Sandbox entitlement)

Non-sandboxed apps (the usual case outside the App Store) need none of this.
A sandboxed app also needs, per Sparkle's sandboxing documentation:

- Info.plist: `SUEnableInstallerLauncherService` = true.
- Entitlement `com.apple.security.temporary-exception.mach-lookup.global-name`
  with the array `$(PRODUCT_BUNDLE_IDENTIFIER)-spks` and
  `$(PRODUCT_BUNDLE_IDENTIFIER)-spki`.
- If the app lacks `com.apple.security.network.client`:
  `SUEnableDownloaderService` = true.

Check sparkle-project.org/documentation/sandboxing for the version you ship.
This setup isn't covered by this skill's field testing.

## 6. Rehearse an update before users do

1. Build and install the **previous** release (or the current one with a
   lower `BUILD_NUMBER`) into `/Applications`.
2. Publish the new release (or serve `dist/` locally: `python3 -m http.server`
   in a copy whose appcast points at local URLs).
3. Point that one copy at the test feed:
   `defaults write <bundle-id> SUFeedURL "https://…/appcast.xml"`
   (and `defaults delete <bundle-id> SUFeedURL` afterwards, or that Mac
   stops following the real feed).
4. Launch it, switch to another app at once, and watch: the update dialog
   must **come to the front by itself** within ~10 s. Logs can say "found"
   while nothing appears; only the dialog proves it. Then install and
   confirm the relaunched app shows the new version.

## 7. Moving to /Applications

Sparkle can't replace an app that runs from the DMG, or from a read-only
"translocated" location (an app launched from Downloads while quarantined).
The update then fails with a vague error. Tell users to drag the app to
Applications (the DMG layout does this). Consider asking on first launch when
`Bundle.main.bundlePath` isn't under `/Applications`.
