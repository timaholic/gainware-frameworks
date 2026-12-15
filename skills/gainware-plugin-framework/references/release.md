# Releasing a plugin

## Where things live

| Thing | Where | Why |
|---|---|---|
| Source code | the developer's repo (can stay private) | |
| Installers | GitHub Releases on a **public** releases repo (`RELEASES_REPO`, e.g. `owner/myplugin-releases`) | free, fast, permanent download URLs |
| `updates.json` (optional) | the same releases repo, served by GitHub Pages | the plugin's "new version available" check |
| Buyers' download | Polar File Downloads benefit (`polar-upload.sh`) | appears in every buyer's receipt and portal, old buyers included |
| Settings | `release.env` (public values, committed) | |
| Secrets | Keychain (notary profile, PACE password), `.polar-token` (git-ignored) | never in the repo or the plugin |

Create the releases repo once: `gh repo create owner/myplugin-releases --public --add-readme` (a repo with no commit can't hold a release or a Pages site).
For `updates.json`, turn on Pages for it (Settings → Pages → deploy from
`main`, `/`), or:

```sh
gh api -X POST repos/OWNER/REPO/pages -f "source[branch]=main" -f "source[path]=/"
```

`UPDATES_URL` is then `https://<owner>.github.io/<repo>/updates.json`. It is
**permanent** once a plugin ships with it: a domain the developer owns is
better if they have one (point a CNAME at GitHub Pages).

## Every release

1. Bump `MARKETING_VERSION` in release.env (and the plugin's own version in
   CMake / Projucer, so the host shows the same number).
2. Optional: `release-notes/<version>.md`: the GitHub Release text and the
   notes in `updates.json`.
3. `packaging/publish-plugin.sh --dry-run`, then `packaging/publish-plugin.sh`.

`publish-plugin.sh` runs, in order, stopping at the first failure:

1. preflight: gh signed in, the releases repo exists, the tag is new;
2. `build-plugins.sh` → `sign-plugins.sh` → `validate-plugins.sh` →
   `make-plugin-pkg.sh` (Developer ID signed, notarized, stapled). auval and
   pluginval on the AU need the installed plugin: run
   `validate-plugins.sh --installed` on a test Mac before a big release;
3. refuses an ad-hoc, unstapled or wrongly signed `.pkg`;
4. GitHub Release `v<version>` with the `.pkg` (and a zip of the notarized
   bundles with `NOTARIZE_BUNDLES=1` in release.env);
5. waits until the download URL answers HTTP 200;
6. only then publishes `updates.json` (if `UPDATES_JSON=1`), so no plugin
   ever points users at a download that isn't there yet;
7. `polar-upload.sh` (if `POLAR_INSTALLER_BENEFIT_ID` is set), so buyers'
   portals offer the new installer.

`SKIP_BUILD=1` reuses the `.pkg` already in `dist/`. `FORCE=1` re-publishes an
existing tag (only to finish a release that failed halfway).

## The "update available" notice

`templates/juce/UpdateCheck.h` reads `updates.json` at most once per process
and once a day, on a background thread, and calls back on the message thread
only when the published version is newer. Show a small link in the editor
("Version 1.3 is available"), never a modal dialog. Every failure is silent.

```cpp
gainware::UpdateCheck::run ({ "https://owner.github.io/myplugin-releases/updates.json",
                              JucePlugin_VersionString, "Example Audio", "My Plugin" },
    [safe = juce::Component::SafePointer<MyEditor> (this)] (const gainware::UpdateInfo& u)
    { if (safe) safe->showUpdateLink (u.version, u.url); });
```

It only opens `https://` links from the file, and compares versions
numerically ("1.10.0" is newer than "1.9.2").

Why not Sparkle: Sparkle replaces a running app. A plugin is loaded inside
someone else's process, sits in root-owned folders, and may be in use in
several hosts at once. Users run the new installer instead.

## Version numbers

Use plain `MAJOR.MINOR.PATCH`. The AU `version` integer JUCE writes is derived
from it; hosts use it to decide whether to re-validate the AU. Never ship two
different builds with the same version.
