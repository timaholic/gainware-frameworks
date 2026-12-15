# Scratch folder: keep build junk off the main disk

Mac development makes a lot of disposable data: SwiftPM `.build`, Xcode
DerivedData (often tens of GB), package checkouts, archives, DMGs,
notarization zips, test installs and virtual machines. This skill puts all of
it in **one folder the developer picks**, usually on an external drive, with a
subfolder per app. The choice is made once per Mac and shared by every
project that uses the skill.

## Where the setting lives

`~/.config/gainware-frameworks/config.env`:

```sh
GMF_SCRATCH_ROOT=/Volumes/FastSSD/Scratch
```

Every packaging script sources it (through `packaging/lib.sh`) and uses
`$GMF_SCRATCH_ROOT/<AppName>/`:

| Folder | Holds |
|---|---|
| `build/` | the assembled `.app`, `.xcarchive`, Xcode export |
| `dist/` | DMG, zip, the last generated `appcast.xml` |
| `spm/` | SwiftPM build dir (`swift build --scratch-path`) |
| `DerivedData/` | Xcode (`xcodebuild -derivedDataPath`) |
| `SourcePackages/` | Xcode package checkouts (`-clonedSourcePackagesDirPath`) |
| `tmp/` | `TMPDIR` for builds and tests |
| `vm/` | virtual machines and clean-install test copies |
| `feed/` | a working clone of the releases repo |

## First run (no config yet)

1. Tell the developer what this is for, in one or two sentences, and that an
   external **APFS** drive works best.
2. Run the skill's `templates/scripts/setup-scratch.sh`. It opens a Finder
   "choose folder" dialog. If you can't show UI (remote session), ask for a
   path instead and run `setup-scratch.sh --root "/Volumes/Drive/Scratch"`.
3. Run `setup-scratch.sh --app "<AppName>"` to create the app's folders.

The script refuses:
- a drive that isn't mounted (it never falls back to the internal disk);
- exFAT / FAT / NTFS drives: app bundles and frameworks need symlinks and
  extended attributes, so code signing and `Sparkle.framework` break there.

## Every later run

- Config present and the drive mounted → use it silently.
- Config present but the drive is **not mounted** → stop and ask the
  developer to plug it in, or to pick another folder. Don't build to the
  internal disk "just this once".
- A project without the config (CI, a teammate's Mac) → the scripts use
  `<project>/.scratch/`, which `.gitignore` excludes.

## Make Claude use it everywhere

Offer to add this to the developer's `~/.claude/CLAUDE.md` so every session,
in every project, sends junk to the scratch folder (not only these scripts):

```markdown
# Scratch folder
Disposable files (builds, DerivedData, package checkouts, test runs, temp
files, VMs, downloads) go in $GMF_SCRATCH_ROOT/<project>/ — see
~/.config/gainware-frameworks/config.env. Check the drive is mounted
first; if it isn't, ask. Never fall back to the internal disk. Nothing worth
keeping lives only there. No secrets there (the drive may be unencrypted).
```

Xcode's own GUI builds still use `~/Library/Developer/Xcode/DerivedData`.
To move those too: Xcode → Settings → Locations → Derived Data → Custom →
`$GMF_SCRATCH_ROOT/DerivedData`. Ask before changing it: it applies to every
Xcode project on the Mac.

## Rules

- **Nothing irreplaceable lives in scratch.** The feed's history is in the
  releases repo on GitHub, the source in its own repo, keys in the Keychain.
- **No secrets in scratch.** External drives are often unencrypted.
- **Short paths.** Unix sockets have a ~104-character path limit. A deep
  scratch path can break tools that put sockets in `TMPDIR`.
  `setup-scratch.sh` warns past 60 characters.
