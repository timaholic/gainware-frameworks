# Staying current

This framework is a starting point, written and tested in December 2026
(macOS 26, Xcode 26, Sparkle 2.9, Polar's public license-key API). The tools
it wires together keep changing. Before relying on any part of it, check that
part against the tool's current, official documentation, and adapt.

## When to check

- **Always, at Step 1**: the current versions of Sparkle, Xcode and macOS, and
  whether Polar's license-key endpoints still look as `polar-licensing.md`
  describes. A quick look per tool is enough when nothing changed.
- **When something fails in a way the troubleshooting guide doesn't cover**:
  an error message you don't recognise, a flag `notarytool` refuses, an API
  answer with fields you didn't expect. Search for the exact error first.
- **When the developer's project uses a newer major version** than the one
  named here (Sparkle 3, a new Xcode, a new Polar API version).

## Where to look (official sources first)

| Part | Check |
|---|---|
| Sparkle | sparkle-project.org documentation; the Sparkle GitHub releases and their notes (look for changes to `generate_appcast`, `sign_update`, EdDSA keys, the appcast format, `SPUStandardUpdaterController`) |
| Apple signing and notarization | developer.apple.com: "Notarizing macOS software before distribution", `notarytool` and `stapler` man pages, the Xcode release notes, Developer news (certificate and agreement changes) |
| Hardened runtime / entitlements | Apple's entitlement reference for the capability in question |
| Polar | docs.polar.sh: the customer-portal license-key API (validate, activate, deactivate), checkout links, benefits, the sandbox environment |
| GitHub | `gh release --help` for the installed `gh`; GitHub Pages docs if the feed is served from Pages |
| Swift / SwiftUI | the Swift and Xcode release notes for language-mode and concurrency changes that break the Swift templates |

Prefer the tool's own docs, release notes and changelogs over blog posts and
forum answers. Note the date on anything you read: a 2021 answer about
`altool` is wrong today.

## How to adapt

1. If the current docs agree with this framework, carry on.
2. If they differ, follow the current docs. Change the copied template in the
   developer's project (not just your explanation), keep the reason in a
   comment, and tell the developer what changed and where you read it.
3. Don't silently upgrade a dependency in an app that already shipped. Name
   the upgrade, what it changes for existing users, and let the developer
   decide. Some values can never change after the first release no matter
   what the docs say now: the bundle id, `SUFeedURL`, `SUPublicEDKey`.
4. Keep the safety rules even when a tool changes: secrets out of the repo,
   the app and the chat; the publish order; licensing that fails open until
   the store exists; network trouble never takes a license away.
5. If you can't confirm something (no network, docs behind a login), say so
   in "Done means" as unverified, instead of guessing.
