# Branded installers and the EULA

Two ways to hand users the app. Both get the developer's logo.

| | DMG (`make-dmg.sh`) | Installer package (`make-pkg.sh`) |
|---|---|---|
| User does | drags the app to Applications | double-clicks, clicks through Introduction → License → Install |
| Branding | window background with an arrow and the logo | logo in the bottom-left of the Installer window, own welcome and finish pages |
| EULA | not shown (put it in the app's About / on the website) | shown, with **Agree / Disagree**, before anything installs |
| Sparkle updates | **always the DMG** | — |
| Best for | simple apps | plugins, several bundles, helpers, "I want a real installer" |

Many developers ship both: the `.pkg` as the website/Polar download, the DMG
for Sparkle. Same signed app inside both.

## The logo art (one command)

Ask the developer for a logo: a square PNG with transparency (the app icon
at 1024×1024 is ideal). Then:

```sh
swift packaging/make-installer-art.swift path/to/logo.png "My App"
```

It writes:
- `packaging/installer/background.png`: 600×400, **transparent**, the logo in
  a 128 pt box in the bottom-left corner. Installer draws it under the step
  list. `make-pkg.sh` declares it as both `<background>` and
  `<background-darkAqua>`. Without the dark variant the logo disappears in
  Dark Mode.
- `packaging/dmg-background.png`: 640×400 with an arrow from the app to
  Applications, "Drag My App to Applications to install", and a small logo.
  `make-dmg.sh` lays out the Finder window over it (icons at 160,200 and
  480,200, 112 pt). Finder must be allowed to be scripted. The first run may
  show an Automation prompt.

Open both PNGs and look at them before building. If the developer has a
designer, they can replace either file with their own art at the same size.

## The installer pages

Copy `templates/installer/welcome.html` and `conclusion.html` to
`packaging/installer/` and replace every double-underscore placeholder
(`make-pkg.sh` refuses to build while one is left):
- **welcome**: one sentence about the app, the macOS requirement, and where it
  installs.
- **conclusion**: the first thing to do after installing (open the app and
  paste the license key), where to find the key again (the Polar customer
  portal), and a support contact.

Preview without signing: `SIGNING_MODE=adhoc packaging/make-pkg.sh`, then
open the `.pkg` and click through it. Check that the logo shows in light and
dark mode.

## The EULA: Claude drafts it

Write `packaging/installer/license.html` from
`templates/installer/license-template.html`. **Ask the developer** (one
round):

1. Legal name of the seller (person or company), country/state, and a contact
   email.
2. What a license allows: personal or commercial use, how many Macs per key
   (match the Polar activation limit), and whether one license covers one
   person or a whole company.
3. Trial or demo terms, if any.
4. Updates: are all future updates included, or only for some period or major
   version?
5. Refund policy (Polar's default terms apply at checkout; say what the
   developer offers on top).
6. Data: does the app send anything over the network besides license checks
   and update checks? Any analytics or crash reports?
7. Third-party components (Sparkle is MIT-licensed; list others).

Then write each section of the template in plain language:
1 License grant · 2 License keys, activations, trials · 3 Restrictions (no
reverse engineering, redistribution, key sharing, circumventing the license
check) · 4 Updates · 5 Ownership + third-party software (name Sparkle and its
MIT license) · 6 Data and privacy (license checks send the key and a computer
name to Polar; update checks contact the feed URL) · 7 Refunds and
termination · 8 No warranty (as-is) · 9 Limitation of liability · 10
Governing law · 11 Contact.

Rules:
- Tell the developer plainly: **this is a template drafted by an AI, not
  legal advice**. Have a lawyer review it, especially for selling in the EU or
  to businesses.
- Keep it consistent with the Polar product (seats, refund window) and with
  what the app actually does (data section).
- Put the same text where buyers see it before paying: a `/eula` page on
  the website, linked from the Polar product description. Optionally show it
  in the app (Help → License Agreement).
- The DMG path shows no EULA. If the developer requires acceptance, use the
  `.pkg`, or show the EULA once at first launch with Agree / Quit.

## make-pkg.sh: what it handles

- **Payload** from `PKG_PAYLOAD` in release.env: one `source => folder` per
  line (the app → `/Applications`; plugins → `/Library/Audio/Plug-Ins/...`).
- **Non-relocatable bundles**: otherwise Installer may "upgrade" an old copy
  somewhere else on the disk and leave Applications empty.
- **Ownership**: a `.pkg` installs as root, so the postinstall gives
  `/Applications/<App>.app` back to the logged-in user (otherwise moving it to
  the Trash asks for an admin password).
- `hostArchitectures` (arm64-only builds refuse Intel Macs up front) and
  the macOS minimum (`volume-check`).
- Signs with **Developer ID Installer** (not Application), notarizes,
  staples, and checks the result.

Then `packaging/polar-upload.sh <the .pkg>` makes it the buyers' download.
