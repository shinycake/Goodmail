# Warm builds on the Mac (xcslot)

Every thread works in its own git worktree, and a worktree's first `scripts/check` used to build everything from
scratch: Xcode reuses build data only at the same path with the same file timestamps. [xcslot](https://github.com/ertembiyik/xcslot)
keeps a few build folders (slots) at fixed paths, mirrors the worktree into a free one, rewriting only files whose
content differs, and runs the build there. A new worktree's first check then builds only what differs from the tree
that slot built last.

## How the check uses it

After its lint and its cleanup sweep, `scripts/check` runs `scripts/check-mac`, which runs itself again through
`xcslot run` when `xcslot` is on the `PATH`. Inside the slot it sets up the check simulator, runs the package tests,
the watchOS and Mac Catalyst builds, then `scripts/ui-suite`, as the check always did.

`scripts/build-paths` knows when it runs in a slot. `XCSLOT_WORKTREE` names the worktree that asked, so the build
folder (`BUILD_DIR`) and the simulators keep that worktree's names. `DERIVED_ROOT` is where the DerivedData folders
go: the slot's folder, beside its checkout, instead of `BUILD_DIR`. Each step keeps its own folder there
(`DerivedData-Packages`, `-Watch`, `-Mac`, and `DerivedData` for the app's UI test build), because a package build
in the app's folder made the next app build recompile 428 files. Logs and result bundles stay in `BUILD_DIR`.

xcslot rewrites the slot's paths in the terminal output to the worktree's, so a compiler error there names the file
you edit. The log a failed build leaves in `BUILD_DIR` keeps the slot's paths. Files a test writes into the
checkout, such as a recorded snapshot, are copied back to the worktree.

- Without xcslot installed, or with `GOODMAIL_XCSLOT=0`, the check builds in `BUILD_DIR` as before.
- When xcslot fails before the steps start, for example when it can't mirror the worktree, the check prints a
  warning and builds in `BUILD_DIR`. Two failures stop the check instead: a usage error (a wrong call to xcslot, or a
  worktree it can't mirror as it is, such as one with no commit), and every slot staying busy for an hour, since
  building anyway would put a third build on the Mac.
- Once the steps have started in a slot, their result stands. If xcslot fails afterwards, say while copying files
  back, the check fails with xcslot's error. Running the steps again could let a flaky test pass on the retry.
- `scripts/ui-suite` run on its own, `scripts/run`, `scripts/run-mac` and `scripts/testflight` don't use slots.

## Setup on the Mac

```bash
brew install ertembiyik/tap/xcslot
```

`~/.config/xcslot/config.json` puts the slots in the build root on the external drive (its name ends in `.noindex`,
so Spotlight skips the apps built there) and allows two slotted checks at once, since the Mac has 8 cores and 16 GB:

```json
{ "slots": 3, "maxConcurrent": 2, "waitSeconds": 3600, "root": "/Volumes/Idan1TB/Goodmail-build.noindex/xcslot" }
```

A third check waits for one of them, and says which check holds each slot. `xcslot status` shows the same at any
time, and `xcslot doctor` checks the setup.

## Disk

Each slot is a git worktree of the repository (`git worktree list` shows it) plus its build data, about 10 GB once
every step has run in it. xcslot removes slots whose repository is gone. `scripts/cleanup` treats a slot's
DerivedData folders like any other build output under the build root: it deletes one untouched for three days, and
the next check in that slot builds cold. It finds them because they sit five levels down
(`xcslot/<repository>-<hash>/<n>/DerivedData-*`), which is as deep as its search goes; if xcslot ever nests them
deeper, raise the sweep's `-maxdepth`. The sweep skips a folder a running build names, but not one a check in the
same slot will reach in a later step, so a sweep that lands mid-check can fail that check's later step. Run it
again.

When xcslot removes a slot it runs `git worktree prune`, which also forgets any other worktree whose folder is
missing at that moment. `xcslot slots remove --all --yes` deletes every slot.

## Measured

On 2026-11-25, xcslot 0.1.5, with another thread's builds running. Debug app build for
`generic/platform=iOS Simulator`, unsigned:

| Build | Time | Swift files compiled |
|---|---|---|
| A fresh worktree, its own DerivedData | 114 to 121 s | 3,880 |
| The same build again (nothing changed) | 8 s | 0 |
| A new slot's first build (cold) | 111 s | 3,880 |
| A second fresh worktree, through the warm slot | 15 s | 0 |
| MailCore's test build, then the app, both in one slot DerivedData | 28 s, then 30 s | 678, then 428 |
| MailCore's test build and the app, each in its own DerivedData in the slot, from a fresh worktree | 18 s for both | 0 |
| The same, with one MailUI file edited | 18 s | 6 |

A whole check from a fresh worktree, the same day: the package tests and the watchOS and Mac Catalyst builds took
6 minutes on their own and 4.5 through a warm slot (Catalyst alone went from 62 s to 8 s). The app's launch tests
took 47 of the check's 55 minutes either way, because that time goes into running them.
