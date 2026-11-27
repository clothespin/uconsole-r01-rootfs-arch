# uconsole-r01-rootfs-arch

The Arch Linux side of the uConsole R-01 root filesystem: which packages go into it, and (not
written yet) the provisioner that turns the Arch RISC-V base, those packages, the kernel package
and the shared board files into the root filesystem tarball the image builder consumes.

It is deliberately small. Everything that is about the *board* rather than about *Arch* - udev
rules, systemd units, helper scripts, firmware - lives in `uconsole-r01-board`, which every
distribution's root filesystem repository consumes. A Debian or Alpine port is a sibling of this
repository, not a fork of it.

## What is in here

| path | what it is |
|---|---|
| `provision/packages.txt` | the packages the image installs on top of the base, one per line, with the reason for each group |
| `provision/packages.lock` | the 199-package set measured on the root filesystem the lab cards were built from |
| `scripts/check-execstart.sh` | checks that every binary a board unit runs is provided by the board files or by a package in the list |
| `tests/run-tests.sh` | runs that check; with a provisioned tree it also resolves package owners |

## What is not here yet

- **The provisioner.** No script in this repository can build a root filesystem. The lab cards
  were built by a script in the unpublished lab tree, inside the riscv64 root filesystem under
  qemu-user; that method is what gets ported here.
- **The panel console packages.** The working card has eight packages this lock does not: the
  kmscon console and its font (measured 2026-11-27).
- **Arch packaging of the board files and a package repository.** Installed systems are to update
  with `pacman -Syu`; until that exists the image builder lays the kernel and the board files
  itself.

## How the board files are consumed

By a pinned checkout: `--board <path>` on the scripts here, `$UC_R01_BOARD`, or a checkout named
`uconsole-r01-board` next to this one. Once both repositories have a remote this becomes a git
submodule pinned to a tag, the way the kernel packaging consumes the patch series.

## Commands

```
scripts/check-execstart.sh [--board <checkout>] [--sysroot <provisioned root>] [--packages <file>]
tests/run-tests.sh [--board <checkout>] [--provisioned-rootfs <root with a pacman database>]
```

## Test results (2026-11-27)

`tests/run-tests.sh` against the lab's provisioned tree: 2 passed, 0 failed. The ExecStart check
runs and reports 2 gaps: `/usr/bin/gpsd`, which is in `packages.txt` and which that tree predates,
and `/usr/lib/uconsole-r01/ssh-watch.sh`, a helper one board unit names and the board files do
not carry (recorded in the board repository's `docs/GAPS.md`). Without a provisioned tree the
package half is skipped and says so: 1 passed, 1 skipped.

## History

`provision/` and `scripts/check-execstart.sh` were lifted out of the repository that is now
`uconsole-r01-board`, with their history; the commit subjects before the split describe that
repository as it was then.

## Licence

MIT (`LICENSE`) for everything in this repository. The packages a provisioned root filesystem
contains keep their own licences; `packages.lock` names them.
