# License keys inside a plugin (Polar.sh)

`templates/juce/PolarLicense.h` is a header-only license client for JUCE 7/8
(it needs only `juce_core`). It follows the same rules as the Mac app
framework's Swift client, adapted to how plugins live: many instances, several
formats and several hosts on one computer, and an audio thread that must
never wait.

Set up the Polar store first: [polar-setup.md](polar-setup.md).

## The rules (each one comes from a bug seen in the field)

1. **One license file per product, shared by every format and every host:**
   `~/Library/Application Support/<Vendor>/<Product>/license.json`, mode 0600,
   written atomically. Not `juce::PropertiesFile` in the host's domain (each
   DAW would need its own activation and burn a seat), not the Keychain
   (prompts inside a DAW, ACLs tied to each host's signature).
2. **One seat per computer.** AU in Logic and VST3 in Live on the same Mac
   share the file, so they share the activation.
3. **The audio thread only reads an atomic flag** (`isUnlocked()`). No locks,
   no file reads, no network, no allocation in `processBlock`.
4. **Network calls run on a background thread.** `launchCheckAsync()` does
   this for the launch check. `activate()` and `deactivate()` block: call them
   from a `juce::Thread` / `ThreadPool` job, then hop back with
   `juce::MessageManager::callAsync`.
5. **Validate once per process,** not per instance: a session with 40
   instances must not send 40 requests. `PolarLicense::shared(config)`
   returns one object per plugin binary.
6. **Only Polar's definite "no" removes a license:** revoked, expired, key not
   found, or this computer's seat released. Offline, timeouts, 5xx, 429, 403
   and 404s that don't come from Polar's API (captive portals, proxies) never
   do. 30 days of offline grace since the last good check; 72 hours of grace
   past a key's own expiry.
7. **Never lock mid-session.** A license lost while the plugin runs takes
   effect at the next load; `pendingNotice()` holds a message for the editor.
8. **Validate before activating** (a typo never burns a seat), retry a
   lower-case key upper-cased once, and reuse the stored seat when the same
   key is entered again on the same computer.
9. **Fail open until configured.** An empty organization id = unlocked. A
   build without a store never locks anyone out.
10. **No secrets in the plugin.** Only the public organization id goes in. The
    customer-portal endpoints it calls need no token.

## Wire it into a JUCE plugin

```cpp
#include "PolarLicense.h"

static gainware::PolarConfig licenseConfig()
{
    gainware::PolarConfig c;
    c.organizationId = "";                 // POLAR_ORG_ID from release.env. Empty = no licensing.
    c.vendorFolder   = "Example Audio";    // = VENDOR in release.env
    c.productFolder  = "My Plugin";        // = PRODUCT_NAME
    c.productName    = JucePlugin_Name;
    c.productVersion = JucePlugin_VersionString;
    c.acceptedBenefitIds = {};             // POLAR_ACCEPTED_BENEFIT_IDS, lower case, if the org sells several products
    c.sandbox = false;                     // true while testing on sandbox.polar.sh
    return c;
}

// In the processor class:  gainware::PolarLicense& license;

// Processor constructor: keep the reference, read the license file (no network).
MyProcessor::MyProcessor()
    : AudioProcessor (...), license (gainware::PolarLicense::shared (licenseConfig()))
{
    license.restore();            // cheap (one file read) and safe while hosts scan
}

// prepareToPlay (or when the editor opens): the background re-check.
void MyProcessor::prepareToPlay (double, int)
{
    license.launchCheckAsync();   // one request per process; also picks up a license activated elsewhere
}

// processBlock: read the flag only. No config, no strings, no locks.
void MyProcessor::processBlock (juce::AudioBuffer<float>& buffer, juce::MidiBuffer&)
{
    const bool licensed = license.isUnlocked();
    ...
}
```

Why not start the check in the constructor: hosts and validators create and
destroy processors by the dozen while scanning, and each would start network
traffic. `shared()` is never destroyed, so a check still running when the
host quits can't touch freed memory.

Inject the public values at build time instead of hard-coding them. lib.sh
exports everything in release.env, so `BUILD_CMD` can pass it on:

```sh
BUILD_CMD='cmake -S . -B "$BUILD_DIR" -G Xcode -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" -DPOLAR_ORG_ID="$POLAR_ORG_ID" -DPOLAR_CHECKOUT_URL="$POLAR_CHECKOUT_URL" && cmake --build "$BUILD_DIR" --config Release'
```

```cmake
# CMakeLists.txt
set(POLAR_ORG_ID "" CACHE STRING "Polar organization id (public)")
target_compile_definitions(MyPlugin PRIVATE POLAR_ORG_ID="${POLAR_ORG_ID}")
```

`c.organizationId = POLAR_ORG_ID;` in `licenseConfig()`. An empty org id
means licensing off (everyone unlocked), so `validate-plugins.sh` warns when
the org id from release.env is not in the built binary.

## What "unlicensed" does

Pick one with the developer. Whatever it is, it happens in `processBlock`
reading the flag, with no allocation:

| Behaviour | How | Notes |
|---|---|---|
| Demo with periodic silence | mute ~1 s every ~45 s | common, honest, sessions still open |
| Demo with noise burst | mix in faint noise every ~30 s | for effects where silence isn't noticed |
| Feature-limited | disable saving presets, some controls | keep the sound path free of checks |
| Locked | editor shows only the license panel, audio passes through untouched | never output silence by surprise in someone's mix |

Never crash, refuse to load, or corrupt a session: users open old sessions on
unlicensed machines, and the host must still load the plugin's saved state.

## The editor's license panel

- **Unlicensed:** a short line ("Demo mode: buy a license to remove the
  pauses"), a **Buy** button (opens `POLAR_CHECKOUT_URL` with
  `juce::URL::launchInDefaultBrowser`), a key field and **Activate**, and
  "Find my key" (opens `POLAR_PORTAL_URL`).
- **Activating:** disable the button, run `activate(key)` on a background
  thread, show the returned message on the message thread. An empty string
  means success.
- **Licensed:** "Licensed to <email>" (`stored()->email`), **Deactivate This
  Computer** (runs `deactivate()` off the message thread), and the portal link.
- `pendingNotice()` not empty → show it once ("This license is no longer
  active. Plugin will lock next time it loads.").

Text fields inside plugin windows: some hosts swallow key presses. In JUCE,
give the editor keyboard focus when the field is clicked
(`setWantsKeyboardFocus(true)`), and accept a paste from the clipboard as a
fallback button ("Paste Key").

## Test it

The sandbox matrix in [polar-setup.md](polar-setup.md), with these
plugin-specific rows:

- Activate in one format, open the others and a second DAW: unlocked, still
  one seat in the portal.
- 20 instances in one session: one validate request (watch Polar's activity
  or a proxy).
- Logic's AU validation, and GarageBand (sandboxed host): activation works,
  or `activate()` says it can't save the license there (no seat is used).
- Offline load: no delay opening the session, no audio dropout.

The header's pure functions (`PolarLicense::verdict`, `classify`,
`isNotFound`) are unit-testable without the network: test the verdict table
(revoked / expired / not found / recheck / 404 without `error` / captive
portal / 5xx / 429 / expiry grace) in the plugin's test target.

## Not JUCE?

Port the header: it's about 400 lines and uses only an HTTPS POST with JSON,
a file with 0600 permissions, an atomic bool and a thread. The endpoints,
request bodies and verdict rules are the same as the Swift client in the Mac
app framework (`POST {api}/v1/customer-portal/license-keys/validate|activate|deactivate`,
`api.polar.sh` or `sandbox-api.polar.sh`). Always send a real `User-Agent`:
Polar sits behind Cloudflare, which rejects some default ones (error 1010).
