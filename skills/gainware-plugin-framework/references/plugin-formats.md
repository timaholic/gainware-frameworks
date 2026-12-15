# Plugin formats on macOS: what each one needs

| Format | Bundle | Installs to (system-wide) | Hosts | Signing |
|---|---|---|---|---|
| Audio Unit v2 | `.component` | `/Library/Audio/Plug-Ins/Components` | Logic, GarageBand, Ableton Live, most Mac DAWs | Developer ID + hardened runtime |
| VST3 | `.vst3` | `/Library/Audio/Plug-Ins/VST3` | Cubase, Live, Bitwig, Studio One, REAPER, FL Studio | Developer ID + hardened runtime |
| VST2 | `.vst` | `/Library/Audio/Plug-Ins/VST` | older hosts and older projects (licensed developers only, see below) | Developer ID + hardened runtime |
| CLAP | `.clap` | `/Library/Audio/Plug-Ins/CLAP` | Bitwig, REAPER, FL Studio, Studio One (newer versions) | Developer ID + hardened runtime |
| AAX | `.aaxplugin` | `/Library/Application Support/Avid/Audio/Plug-Ins` | Pro Tools only | **PACE wraptool** (which also applies your Developer ID) |
| Standalone | `.app` | `/Applications` | none: runs by itself | Developer ID + hardened runtime + audio-input entitlement |

Each of these folders also exists under `~/Library/...` (per user, AAX
excepted). The installer defaults to the system-wide ones: every user of the
Mac gets the plugin and no host misses it. Buyers can pick another folder per
format in the installer's Customize pane (`CUSTOM_LOCATIONS`,
[installer-and-eula.md](installer-and-eula.md)). Don't install the same
plugin in two folders a host scans: it then finds two copies and may load the
old one. The installer removes the previous copy wherever it put it.

**VST2:** Steinberg stopped licensing the VST2 SDK in 2018. Only developers
who signed the VST2 license agreement before then may build and sell VST2
plugins. If you hold that license, set `VST_BUNDLE` (JUCE: add `VST` to
`FORMATS` and point `juce_set_vst2_sdk_path(...)` at your SDK) and the
scripts sign, validate and package it like the others. If you don't, ship
VST3: every current VST host loads it.

## Build them (JUCE)

JUCE builds every format from one project. With CMake:

```cmake
juce_add_plugin(MyPlugin
    COMPANY_NAME "Example Audio"
    BUNDLE_ID "com.example.myplugin"
    PLUGIN_MANUFACTURER_CODE Exmp      # 4 chars, at least one capital. PERMANENT.
    PLUGIN_CODE Mypl                   # 4 chars, unique per product. PERMANENT.
    FORMATS AU VST3 Standalone         # add AAX once you have the AAX SDK + PACE
    PRODUCT_NAME "My Plugin")
```

CLAP: add the `clap-juce-extensions` project (github.com/free-audio/clap-juce-extensions)
and its `clap_juce_extensions_plugin(...)` call. JUCE 9's own format
list doesn't include CLAP either; check the release notes of the version you
use.

Build universal into the scratch folder (`BUILD_CMD` in release.env):

```sh
cmake -S . -B "$BUILD_DIR" -G Xcode -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" -DCMAKE_OSX_DEPLOYMENT_TARGET=11.0
cmake --build "$BUILD_DIR" --config Release
# bundles: $BUILD_DIR/MyPlugin_artefacts/Release/{AU,VST3,VST,CLAP,AAX,Standalone}/
```

Set `COPY_PLUGIN_AFTER_BUILD` only for Debug builds: it copies into the
per-user plug-in folders, which then shadow what the installer puts in
`/Library`.

Not JUCE (iPlug2, DPF, a hand-made AU, Rust with nih-plug): the scripts don't
care how the bundles were built. Point `AU_BUNDLE`, `VST3_BUNDLE`, ... in
release.env at them.

## Identity values that are permanent

Once a version has shipped, changing any of these breaks users' sessions and
presets (the host no longer recognises the plugin as "the same one"):

- AU: `type` / `subtype` (plugin code) / `manufacturer` code, in the
  bundle's `AudioComponents` entry.
- VST3: the processor and controller class ids (JUCE derives them from the
  manufacturer and plugin codes).
- CLAP: the plugin id (`com.example.myplugin`).
- AAX: the manufacturer, product and plugin ids.
- The bundle file names, since the installer removes the old bundle by name.

Confirm them with the developer before the first release and say they're
permanent.

## Audio Units: the cache and validation

macOS caches AU registrations. After an install, Logic or GarageBand may show
the old version, or not show the plugin at all, until the registrar restarts.
The installer's postinstall runs `killall -9 AudioComponentRegistrar` (it
restarts on demand). If a user still doesn't see it: quit the host, run the
same command in Terminal, reopen.

Logic validates each AU the first time it sees it (Plug-in Manager). A failed
validation hides the plugin until the user re-runs it. Run Apple's validator
yourself first, on the installed copy:

```sh
auval -a                         # list registered AUs: find your type/subtype/manufacturer
auval -v aufx Mypl Exmp          # must end with "AU VALIDATION SUCCEEDED"
packaging/validate-plugins.sh --installed   # does both from the bundle's Info.plist
```

**Sandboxed hosts (GarageBand, Logic's out-of-process loading):** an AU marked
sandbox-safe (`AU_SANDBOX_SAFE TRUE` in JUCE) can be loaded inside the host's
sandbox, where it may not read `~/Library/Application Support` (the license
file) or open network connections. Leave it off unless you've tested
activation in GarageBand.

## Validators

| Tool | Checks | Get it |
|---|---|---|
| `auval` | AU registration, parameters, render, state | built into macOS |
| pluginval | AU + VST3: load, parameters, state, threading, fuzzing; catches most host crashes | github.com/Tracktion/pluginval (free) |
| VST3 validator | Steinberg's conformance tests | built with the VST3 SDK (`validator`) |
| clap-validator | CLAP conformance | github.com/free-audio/clap-validator |

`validate-plugins.sh` runs whichever are installed, plus signature, hardened
runtime, timestamp and architecture checks. Use pluginval at strictness 5
before every release (10 before the first).

## AAX (Pro Tools)

AAX takes longer than the other formats, and most of the time is spent
waiting on Avid and PACE. Start early:

1. **Join Avid's developer program** (developer.avid.com → AAX). Avid
   approves the developer and grants the AAX SDK.
2. **Get PACE's Eden signing tools.** Once Avid approves you, PACE (paceap.com)
   provides a PACE Central account, an iLok, and `wraptool`. PACE assigns a
   **wrap GUID** (`PACE_WCGUID`) to each product. Check PACE's current terms
   and costs with them.
3. **Develop with Pro Tools Developer** (free from Avid for AAX developers):
   it loads unsigned AAX plugins. Retail Pro Tools refuses anything unsigned.
4. **Sign with wraptool.** `sign-plugins.sh` runs, for the `.aaxplugin`:

   ```sh
   wraptool sign --verbose --account "$PACE_ACCOUNT" --password <from Keychain> \
     --wcguid "$PACE_WCGUID" --signid "Developer ID Application: ..." \
     --extrasigningoptions "--options runtime --timestamp" \
     --in "My Plugin.aaxplugin" --out "My Plugin.aaxplugin"
   wraptool verify --verbose --in "My Plugin.aaxplugin"
   ```

   wraptool applies your Developer ID signature itself (`--signid`). Never
   re-sign an AAX with `codesign` after wraptool. The installer is notarized,
   so the AAX needs hardened runtime and a secure timestamp like every other
   binary: `--extrasigningoptions` hands them to codesign
   (`PACE_SIGNING_OPTIONS` overrides the value). Flags change between Eden
   SDK versions: **follow PACE's current wraptool guide**, and put extra flags
   in `PACE_EXTRA_ARGS`. `validate-plugins.sh` checks the result for runtime
   and timestamp.
5. The PACE password goes in the Keychain, never in release.env. The
   developer types it into this prompt in their own Terminal:
   `security add-generic-password -s pace-wraptool -a <PACE account> -w`

Ship AAX inside the same `.pkg` as the other formats (its own checkbox). It
installs to `/Library/Application Support/Avid/Audio/Plug-Ins`.

## Updating a plugin

Plugins don't update themselves: a host has them loaded, and they live in
root-owned folders. Users run the new installer, which replaces the old
bundles (the preinstall removes the previous bundle of the same name so no
stale files survive). `UpdateCheck.h` lets the plugin say a new version
exists; see [release.md](release.md).
