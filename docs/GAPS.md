# Gaps: what this root filesystem does, knowingly, that it should not do forever

Each entry is something that was seen while the provisioner was written and first run
(2026-11-27/28), what it means, and what would close it. None of them stops a card from booting.

## G1 - the pacman keyring is initialised at build time, so every card shares it

`provision.sh` runs `pacman-key --init` and `--populate archlinux` inside the build, because the
packages cannot be installed without it, and the result stays in `/etc/pacman.d/gnupg` (16 files in
the first tarball). That directory holds a locally generated master key, private half included,
and every card flashed from one tarball has the same one.

What that key does is sign, locally, which packager keys this machine trusts. Knowing it does not
let anybody change a card's keyring from outside, so this is hygiene rather than a hole; the lab
cards were built the same way. Closing it means removing the directory at the end of the build
and creating it again on the first boot, which costs a first boot a key generation and a
`--populate` on one 1 GHz core. Not measured; not done.

## G2 - the kernel package depends on `initramfs`, and nothing here provides one

`linux-uconsole-r01` declares `depend = initramfs` (inherited from Arch's kernel packaging). The
image boots without an initramfs, so `provision.sh` installs the package with
`--assume-installed initramfs=1` instead of pulling in mkinitcpio and building an image nothing
loads. On the card `pacman -Dk` will report the dependency as unsatisfied. The fix is one line in
the kernel's PKGBUILD at its next build.

## G3 - `regulatory.db` comes from the image builder, not from a package

`wireless-regdb` is not in `packages.txt`: the image builder still installs its own vendored copy
into `/usr/lib/firmware`, and laying one over the other would leave pacman's database describing
a file that is not the one on disk. The package goes in here when the builder's copy goes out.

## G4 - until the first login, the default password works for anyone who can reach the port

The two accounts have public default passwords that are marked expired (`accounts.conf`). Root
cannot log in over SSH with a password, but the user can, and that user has sudo without a
password. So between the moment a fresh card joins a network and the moment its owner logs in for
the first time, anybody on that network can become the owner. A fresh card joins no network by
itself - it ships no Wi-Fi profile - which makes the window "between `iwctl` and the first
`passwd`" in practice. The order that avoids it: log in on the panel first, then join the network.

## G5 - a key on p2 does not spare the first interactive login

The image builder's first-boot unit installs `authorized_keys` for root from p2. A password that is
expired is expected to be demanded by PAM's account check even when the login itself was by key,
and a non-interactive `ssh host command` cannot answer that. Still not measured: on the first card
(2026-11-28) the key was installed as expected, but the first login was the interactive one over
the USB console, which set the new password, and SSH with the key came after it, so the order
this gap is about was not tried. If it holds, "flash, drop a key on p2, script the rest" needs one
interactive login first.

## G6 - the default image carries a compiler

`packages.txt` is the set the lab cards were built with, and that set includes `base-devel` and
`git`: `/usr/lib` is 1328 MiB of the first tarball's 1932 MiB. Whether a handheld's default image
should carry a toolchain is a product decision that has not been taken.

## G7 - closed 2026-11-28: it has booted on the board

An image built from this repository's tarball ran on the lab board from a fresh card and passed
the lab's acceptance script, 38 rows, none failed (README, "On the board").
