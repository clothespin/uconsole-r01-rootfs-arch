# uconsole-r01-rootfs-arch

The Arch Linux side of the uConsole R-01 root filesystem: which packages go into it, and the
provisioner that turns the Arch RISC-V base, those packages, the kernel package and the shared
board files into the root filesystem tarball that the image builder consumes.

**Download:** two kinds of image, both on https://github.com/clothespin/uconsole-r01-rootfs-arch/releases
(`uconsole-r01-arch.img.xz`, with `SHA256SUMS`):

- **pre-releases** (`nightly-<date>`) - built every night from this repository and its siblings,
  verified and booted in QEMU, not run on a uConsole: today's packages and kernel;
- **releases** - a nightly that later passed the project's acceptance tests on a uConsole; the
  newest is https://github.com/clothespin/uconsole-r01-rootfs-arch/releases/latest.

How to write it to a card and what to expect on first boot: the install guide in
`uconsole-r01-docs` (`content/user/install.md`).

It is deliberately small: everything about the *board* rather than *Arch* (udev rules, systemd
units, helper scripts, firmware) lives in `uconsole-r01-board`, which every distribution's root
filesystem repository consumes. A Debian or Alpine port is a sibling of this repository, not a
fork of it.

## What is in here

| path | what it is |
|---|---|
| `provision/packages.txt` | the packages installed on top of the base, one per line, with the reason for each group |
| `provision/inputs.conf` | what a build starts from, by hash: the Arch RISC-V base, the kernel package, the board files' manifest |
| `provision/accounts.conf` | the two accounts and their default passwords (public and marked expired) |
| `provision/provision.sh` | runs inside the base (under qemu-user): packages, kernel, board files, accounts, services and the refusals |
| `provision/Dockerfile` | the three lines that run it |
| `scripts/mkrootfs.sh` | checks the inputs, runs the build, repairs what the builder mounts over, judges the result |
| `scripts/check-rootfs.py` | judges a tarball without unpacking it: one PASS/FAIL line per check, exit 0 only if all pass |
| `scripts/fix-rootfs-tar.py` | the repair step: `resolv.conf`, `hosts`, `hostname` and nothing left under `/run` or `/tmp` |
| `scripts/check-execstart.sh` | checks that every binary a board unit runs is provided by the board files or by a listed package |
| `scripts/pin-kernel.sh` | pins a kernel package in `provision/inputs.conf` (its sha256, and a comment saying what and when); the nightly's rebase runs it |
| `provision/packages.lock` | the 199-package set measured on the root filesystem the lab cards were built from; a record, not an input |
| `docs/GAPS.md` | what this root filesystem does, knowingly, that it should not do forever |
| `.github/workflows/nightly.yml` | every night: the rebase onto a new kernel.org release when one is out, then the chain, and the pre-release |
| `.github/workflows/chain.yml` | the chain both of those run: kernel, root filesystem, card image, verification, a boot in QEMU |

## Updating the keyboard firmware on Arch

Boot `linux-uconsole-r01` 7.3.8.r01.2 or a newer build with `CONFIG_USB_ACM=y`. It
exposes the keyboard's USB serial interface to ClockworkPi's reset helper. The
image installs `dfu-util`; on an existing Arch installation that doesn't have it,
use `sudo pacman -Syu dfu-util` instead of the vendor's `apt` step.

Follow [ClockworkPi's USB flash instructions](https://github.com/clockworkpi/uConsole/wiki/Simple-uConsole-keyboard-flashing-tool)
with the `uconsole_keyboard_flash.tar.gz` linked there. Use the application-only
binary **inside** that archive. The standalone full-flash images on GitHub
(including `uconsole.kbd.*.bin`) are not USB update images.

Before running `sudo ./flash.sh`, check `ls -l /dev/serial/by-id/` for the
ClockworkPi uConsole keyboard. If another USB serial device has the port the
vendor script defaults to, run this from the extracted legacy bundle instead,
replacing `<keyboard-link>` with the keyboard's entry:

```sh
sudo ./maple_upload 'serial/by-id/<keyboard-link>' 2 1EAF:0003 uconsole_keyboard.ino.bin
```

The legacy script can print `Done` even when no transfer happened. Check that
`dfu-util` reported a completed download and that the keyboard reappears in
`lsusb -d 1eaf:0024`. A missing-`dpkg` message from the legacy script after the
transfer does not require installing Debian tools. Use **Fn + Space** on the
keyboard to cycle the backlight after the update.

## Building one

```
scripts/mkrootfs.sh [--base FILE | --fetch-base] [--kernel-pkg FILE] [--board DIR] [--out DIR]
```

Docker with buildx and qemu-user registered for riscv64 binaries with the F flag (on Arch:
`qemu-user-static` and `qemu-user-static-binfmt`) are needed. Root on the host is not: the build runs as one
step inside the base and the result leaves the builder as a tar, so no container is ever created
from it.

Each input is checked against `provision/inputs.conf` before anything runs. The kernel package is
from `uconsole-r01-kernel-arch`, the board files from a checkout of `uconsole-r01-board` (`--board`,
`$UC_R01_BOARD` or a directory of that name next to this one) taken as git has them. Once both
repositories have a remote this becomes a submodule pinned to a tag (the way the kernel packaging
consumes the patch series).

Output in `out/`: `rootfs-arch-<UTC date>.tar.zst`, its `.sha256`, the installed package versions
(`.packages`), the hashes it was built from (`.inputs`), the build log. A tarball that fails
`check-rootfs.py` is not written.

## Reproducible: the same inputs give the same tarball

Since 2026-11-28 a build takes `SOURCE_DATE_EPOCH` from the last commit that changed `provision/`
or `scripts/` and the provisioner removes what two builds write differently: pacman's install dates
are set to that date, the default password hashes are salted from the account name (the passwords
are public and marked expired), the keyring is made on each card's first boot instead, in
the background (`uconsole-pacman-keyring.service`; about 4 minutes on the board, behind the login), and the sync databases, `pacman.log`, ldconfig's `aux-cache`
and the account files' backups are left out. The export clamps every time to the date and runs -
with the compression - in the container that `scripts/build-env` pins. `check-rootfs.py`'s row
"the same bytes from the same inputs" holds each build to it and `.inputs` records the date and the
hash of the uncompressed tar.

Two builds in a row from the same inputs gave identical tarballs; so did the pipeline on GitHub's
runner and a build on the build host from the same commits at the same time (uncompressed tar
`5e51a539…`). "The same inputs" includes the packages: a build installs whatever the Arch RISC-V
repository carries that day, and that repository keeps no dated snapshots. So every build records
the package files it is made of: `.package-files.tar` beside the tarball holds each installed
package that a repository has (205 in the build of 2026-11-28, 370 MB), with its detached
signature, as the repository serves them. A rebuild installs from those files alone:

```
scripts/mkrootfs.sh --from-packages rootfs-arch-<date>.package-files.tar [--base <that build's base>]
```

The provisioner makes them a local repository, signatures beside the packages as the Arch RISC-V
repository has them, and runs its usual steps against it. Measured 2026-11-28: a build from the
repository and a rebuild from its recorded files, same commits, base, kernel and board files -
uncompressed tar `27dd3967…`, tarball `93eee181…`, and the rebuild's own recorded files: identical.
A nightly that is published keeps its `.package-files.tar` and its base tarball so it can be
rebuilt after the repository has moved on.

## What the provisioner does (and refuses)

- `pacman -Syu` and then exactly `packages.txt` and then the kernel package with `pacman -U` so
  that the kernel is owned by pacman like everything else.
- The board files, by their own installer, which verifies its manifest before and after writing.
- `root` and one user with the default passwords of `accounts.conf`, both marked expired: the
  first login has to set a new one. The user is in `wheel`; the board files give `wheel` sudo.
- Enables `systemd-networkd`, `systemd-resolved`, `systemd-timesyncd`, `iwd`, `bluetooth`, `sshd`.
  Nothing of the board's 4G stack is enabled.
- Disables the base's `getty@tty1` (not masked): the screen's login is decided at every boot by the
  board's console generator from `console=` in `uconsole.txt` on the card's FAT partition - the
  kernel console by default, or kmscon, which `packages.txt` installs, off (publish plan D43).
- Stops without a tarball if the result holds a host key, a `.ssh` directory, a non-empty
  machine-id, an autologin, a telnet unit or an sshd setting that lets root log in with a password.

## The build of 2026-11-28

| | |
|---|---|
| base | `archriscv-latest.tar.zst`, sha256 `a2045c8b…d498` (135 packages) |
| kernel package | `linux-uconsole-r01-7.3.5.r01.4-2`, sha256 `574b1717…d04f` |
| board files | `uconsole-r01-board` `c4c0f52`, manifest `6cb7633d…e67a` (96 entries) |
| result | `rootfs-arch-20261128.tar.zst`: 444 MB, sha256 `234c1eab…5191`; 53 922 entries, 1932 MiB of file data, 206 packages |
| time | about 3 minutes inside the base (keyring 18 s, upgrade 70 s, packages 65 s), 5 in total |

pacman exited 0 at every step and no scriptlet or hook reported an error. `check-rootfs.py`,
verbatim:

```
PASS  board files: 96/96 manifest entries present with the manifest's bytes and mode
PASS  packages: 30/30 listed packages installed, 206 in all
PASS  kernel: linux-uconsole-r01 7.3.5.r01.4-2; vmlinuz: ['usr/lib/modules/7.3.5-r01.4/vmlinuz']; modules.dep: yes
PASS  accounts: root: present, has a password, expired; cpi: present, has a password, expired; no other account has a password
PASS  sudo: cpi in wheel: True; the board's sudoers file present with mode 0440: True
PASS  services: 6/6 enabled
PASS  nothing of one machine: host keys 0, machine-id empty, autologin 0, telnet units 0, root-password-login settings 0, stored Wi-Fi networks 0, .ssh directories 0, build leftovers 0, cached packages 0
PASS  network identity files: resolv.conf -> ../run/systemd/resolve/stub-resolv.conf; hostname 'uconsole-r01'; hosts names it: True
PASS  empty runtime directories: 0 entries under /proc /sys /dev /run /tmp
```

File capabilities, ACLs, hard links and setuid bits survive the export (in the tar: the capabilities of `newuidmap`/`newgidmap`, 1834 hard links, 17 setuid or setgid files).

It took four runs. The first stopped because `zstd` silently skips an input that is a symbolic
link. The second built everything and failed its own check on `iproute`, which is a name
`iproute2` provides and not a package. The third produced a tarball; an image built from it failed
the image builder's verifier on `/root/.ssh`, an empty directory that the Arch RISC-V base
ships. The fourth is the one described here.

## On the board

An image built from the tarball described above (`234c1eab…5191`, board files `c4c0f52`) was
written to a fresh card and booted on the lab board on 2026-11-28: the first login demanded a new
password, root's key came from p2, the system was `running` with no failed unit, and the lab's
acceptance script passed 38 rows, none failed, including the 4G cycle.

## Tests

```
tests/run-tests.sh [--board <checkout>] [--provisioned-rootfs <root with a pacman database>]
```

Against the tree of the second run: 2 passed, 0 failed. The ExecStart check found one gap, a board
unit whose script nothing shipped; that unit has since been dropped from the board files, and the
older gap (gpsd) is gone because gpsd is now installed as a package. Without a provisioned tree
the package half is skipped and says so: 1 passed, 1 skipped.

## What is not here yet

- **Arch packaging of the board files and a package repository.** Installed systems are to update
  with `pacman -Syu`; until that exists the image builder lays the board files itself.
- **A board in the nightly.** `nightly.yml` (below) proves what QEMU can: the image verifies and
  boots to a login with no failed unit. A pre-release becomes a release only by the hardware
  acceptance tests, run by hand on a uConsole; the script that does that and promotes the release
  is not written yet.

## The nightly pre-release

`.github/workflows/nightly.yml` runs every night at 06:17 UTC and by hand (`workflow_dispatch`:
`publish`, `rebase`, `push` - off for a dry run that publishes nothing - and `rebase-to`). It builds
the kernel package from `uconsole-r01-kernel-arch` and the series it names, this repository's root
filesystem from that day's Arch RISC-V packages, and the card image with `uconsole-r01-image-arch`;
the image has to pass `verify-image.sh` and boot to a login in QEMU with no failed unit
(`chain.yml`). Then it publishes the **pre-release** `nightly-<UTC date>`:

| file | what it is |
|---|---|
| `uconsole-r01-arch.img.xz` | the card image, xz-compressed |
| `SHA256SUMS` | every file's sha256, and the uncompressed image's |
| `uconsole-r01-arch.build-manifest.txt`, `verify-image.txt`, `qemu-boot.txt`, `qemu-serial.log` | what the image was built from, and both checks' transcripts |
| `qemu-boot-kmscon.txt`, `qemu-serial-kmscon.log` | the second QEMU boot, with `console=kmscon` in `uconsole.txt` and a virtual display |
| `rootfs-arch.tar.zst`, `.packages`, `.inputs` | the root filesystem inside the image, its package versions, what it was built from |
| `rootfs-arch.package-files.tar`, `archriscv-base.tar.zst` | what a byte-for-byte rebuild needs once the Arch RISC-V repository has moved on |
| `linux-uconsole-r01-*.pkg.tar.zst` | the kernel package |

Only the newest three nightly pre-releases are kept: an older image is its commits and a build
away. A nightly that has passed the hardware acceptance tests on a uConsole is turned into a
*release*, by hand, and is never deleted here; CI does not make releases.

**The rebase.** When kernel.org's latest stable release is newer than the one
`uconsole-r01-kernel-arch` packages (`upstream-version` there), the night's chain is the rebase
onto it. Before anything is built, kernel-arch's `tools/bump-upstream.sh` fetches the tarball,
accepts it only with a good signature from a key its `tools/kernel-org-signers` names, and commits
the new version to the checkout; once the package is built, `scripts/pin-kernel.sh` here and in the
image repository pin it, and the patches repository records the release in
`compat/upstream-versions.txt`. Everything after is built from exactly those commits, and only when
the image has verified and booted in QEMU are they pushed, kernel-arch tagged
`v<kernel release>` (its CI publishes the package as a pre-release) and the image published. When
the rebase fails, nothing is pushed, the run is red and kernel-arch's "rebase onto" issue stays
open, and the chain runs again on every repository's main so that the night still has its nightly.

The kernel package is the one the run builds; every other pin - the kernel's version, the board
files' manifest, the base - has to match `provision/inputs.conf` and the Arch image repository's
`parts/inputs.sh`, so a change to one of those repositories moves its pins before a nightly can
pass (the rebase moves them itself). While the repositories are private the workflow reads the
others with deploy keys (secrets `DEPLOY_KEY_KERNEL_ARCH`, `DEPLOY_KEY_PATCHES`, `DEPLOY_KEY_BOARD`,
`DEPLOY_KEY_IMAGE`) - read-write for the three the rebase pushes to - and stops at its first step,
naming any that is missing.

## History

`provision/packages.*` and `scripts/check-execstart.sh` were lifted out of the repository that is
now `uconsole-r01-board`, with their history; the commit subjects before the split describe that
repository as it was then.

## License

MIT (`LICENSE`) for everything in this repository. The packages a provisioned root filesystem
contains keep their own licences; the `.packages` file beside each tarball names them.
