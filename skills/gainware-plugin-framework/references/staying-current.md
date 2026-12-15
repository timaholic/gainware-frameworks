# Staying current

This framework is a starting point, written and tested in December 2026
(macOS 26, Xcode 26, JUCE 8, Polar's public license-key API). Plugin SDKs,
validators and Apple's tooling keep changing. Before relying on any part of
it, check that part against the tool's current, official documentation, and
adapt.

## When to check

- **Always, at Step 1**: the JUCE (or iPlug2) version the project uses and
  its breaking-changes notes, the current macOS and Xcode, and whether
  Polar's license-key endpoints still look as `plugin-licensing.md` describes.
  A quick look per tool is enough when nothing changed.
- **When something fails in a way the troubleshooting guide doesn't cover**:
  an `auval` or validator error you don't recognise, a `notarytool` or
  `wraptool` flag that is refused, an API answer with unexpected fields.
  Search for the exact error first.
- **When the project uses a newer major version** than the one named here
  (a new JUCE major, a new CLAP or VST3 SDK, a new AAX SDK).

## Where to look (official sources first)

| Part | Check |
|---|---|
| JUCE | juce.com documentation; `BREAKING_CHANGES.md` and the release notes in the JUCE GitHub repository |
| iPlug2 | the iPlug2 GitHub repository and its wiki |
| VST3 | Steinberg's VST 3 developer portal and SDK release notes (bundle layout, `moduleinfo.json`) |
| VST2 | only if the developer already holds a VST2 license from Steinberg; Steinberg no longer licenses new VST2 developers |
| CLAP | the free-audio `clap` and `clap-validator` repositories |
| AU | Apple's Audio Unit documentation, `auval` help, Logic Pro's plugin manager notes |
| AAX | Avid's developer portal (AAX SDK) and PACE's Eden/wraptool documentation; both need the developer's own account, so ask them to check if you can't |
| pluginval | Tracktion's pluginval repository (flags, strictness levels) |
| Apple signing and notarization | developer.apple.com: "Notarizing macOS software before distribution", `notarytool`, `pkgbuild` / `productbuild` man pages, the Xcode release notes |
| Polar | docs.polar.sh: the customer-portal license-key API (validate, activate, deactivate), checkout links, benefits, the sandbox environment |
| GitHub | `gh release --help` for the installed `gh` |

Prefer the tool's own docs, release notes and changelogs over blog posts and
forum answers. Note the date on anything you read.

## How to adapt

1. If the current docs agree with this framework, carry on.
2. If they differ, follow the current docs. Change the copied template in the
   developer's project (not just your explanation), keep the reason in a
   comment, and tell the developer what changed and where you read it.
3. Don't silently upgrade an SDK in a plugin that already shipped. Name the
   upgrade, what it changes for existing users and their sessions, and let
   the developer decide. Some values can never change after the first
   release no matter what the docs say now: the AU manufacturer and plugin
   codes, the VST3 class ids, the bundle ids, the plugin's name as hosts
   store it.
4. Keep the safety rules even when a tool changes: secrets out of the repo,
   the plugin and the chat; sign inside-out; licensing that fails open until
   the store exists; nothing on the audio thread; network trouble never takes
   a license away.
5. If you can't confirm something (no network, docs behind a login), say so
   in "Done means" as unverified, instead of guessing.
