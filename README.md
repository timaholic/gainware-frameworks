# Gainware Frameworks

Free Claude Code skills that take Mac software from "it builds on my Mac" to a
product people can download, trust, buy and keep updated. They were distilled
from the release scripts behind real commercial Mac software.

| Skill | For | What it sets up |
|---|---|---|
| [**gainware-mac-app-framework**](skills/gainware-mac-app-framework/SKILL.md) | Swift Mac apps (Xcode or SwiftPM) | Apple Developer ID + notarization, Sparkle 2 auto-updates from GitHub, branded DMG and `.pkg` installers with your logo and a EULA, one-command releases, Polar.sh license keys |
| [**gainware-plugin-framework**](skills/gainware-plugin-framework/SKILL.md) | AU, VST3, CLAP and AAX plugins (JUCE or anything else) | Developer ID + notarization for every format, PACE signing for AAX, validation, a branded per-format `.pkg` installer with a EULA and uninstaller, releases with an "update available" notice, Polar.sh license keys in the plugin |

Both also set up a **scratch folder** you pick once (an external drive works)
for builds, DerivedData, installers and test VMs, so they stop filling your
main disk.

## Install

**Claude Code**, for all your projects (needs Node.js 22.20 or newer; leave out
`-g` to install into the current project only):

```sh
npx skills add timaholic/gainware-frameworks -g
```

or copy the folders yourself:

```sh
git clone https://github.com/timaholic/gainware-frameworks
mkdir -p ~/.claude/skills
cp -R gainware-frameworks/skills/* ~/.claude/skills/
```

**Claude desktop app:** download a skill's `.zip` from the
[Releases](https://github.com/timaholic/gainware-frameworks/releases) page
(or build them with `scripts/package-skills.sh`) and upload it under
Plugins → Add → Upload plugin (older versions: Customize → Skills → + → Upload
a skill). Uploading needs code execution turned on in Settings → Capabilities. With computer use turned on, Claude can also click
through the browser steps (Apple Developer, Polar) while you watch.

## Use

Open your project in Claude Code and ask in plain words:

- "Add Sparkle updates and a release script to this app."
- "Sign, notarize and build an installer with my logo for this plugin."
- "Sell this app with Polar license keys, two Macs per key."
- "Why does Gatekeeper say my app is from an unidentified developer?"

Claude reads the project, asks one round of questions, copies the templates
in (`release.env`, `packaging/*.sh`, Swift or JUCE sources), and walks you
through the steps that need you: Apple Developer enrollment, certificates,
the app-specific password, the Polar store. You type passwords into your own
Terminal prompts; secrets never go into the chat, the repo or the shipped
app.

## What you need

- A Mac with Xcode or the command-line tools, and Homebrew's `gh` (GitHub CLI).
- An Apple Developer Program membership (US$99/year) to sign and notarize.
  The skills explain enrollment.
- Optional: a Polar.sh account to sell license keys; for AAX, Avid and PACE
  developer accounts and an iLok.

## What's inside each skill

```
skills/<name>/
  SKILL.md        the step-by-step Claude follows
  references/     the details: Apple setup, Sparkle or plugin formats, installers + EULA,
                  Polar, releases, troubleshooting, a launch checklist
  templates/      release.env, packaging scripts, Swift / JUCE sources, installer pages
```

The scripts run on the bash that ships with macOS, plus python3 and Swift from
Apple's developer tools, and print what they do. Builds and installers have an
ad-hoc mode for testing without certificates, and the publish scripts have
`--dry-run`. `polar-upload.sh` has neither: it changes your live store.

## License

Public domain ([Unlicense](LICENSE)). Use it, change it, ship it, sell what
you build with it. No attribution needed.

The EULA templates are drafts for Claude to fill in, not legal advice. Have a
lawyer review your final EULA.

Sparkle, JUCE, the VST3 SDK, CLAP, AAX and Polar are their owners' projects,
with their own licences and terms. These skills only help you use them.
