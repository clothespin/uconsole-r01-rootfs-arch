# Gaps: what this root filesystem does, knowingly, that it should not do forever

Each entry is seen while writing and first-running the provisioner (2026-11-27/28), what it means and what closes it. None stops a card booting.

## G1 - closed 2026-11-28 (each card makes its own pacman keyring)

`provision.sh` requires a keyring to install packages but removes `/etc/pacman.d/gnupg` at the end; `uconsole-pacman-keyring.service` runs `pacman-key --init` and `--populate` on the card's first boot (skipping if `trustdb.gpg` exists). Previously, all cards flashed from one image shared a locally-generated master key (private half included) and no two builds of the keyring had the same bytes. First boot will now cost a key generation and `--populate` on a 1GHz core (how long on the board unmeasured).

## G2 - kernel package depends on `initramfs`, nothing here provides one

`linux-uconsole-r01` has `depend = initramfs` (inherited from Arch kernel packaging). Image boots without initramfs, so `provision.sh` installs it with `--assume-installed initramfs=1` (rather than pull in mkinitcpio and build an image nothing loads). On the card `pacman -Dk` will report the dependency as unsatisfied. The fix is one line in the kernel PKGBUILD at its next build.

## G3 - `regulatory.db` from the image builder, not a package

`wireless-regdb` not in `packages.txt`: image builder still installs its own vendored copy into `/usr/lib/firmware` and overlaying one would leave the pacman database describing a file other than the one on disk. Package in here when the builder's copy goes out.

## G4 - until the first login, default password works for anyone who can reach the port

The two accounts have public default passwords (expired) (`accounts.conf`). Root can't login over SSH with a password but the user can and the user has sudo without a password. Between a fresh card joining a network and its owner logging in for the first time anybody on the network can become the owner. Fresh card joins no network by itself (no Wi-Fi profile), so in practice the window is between `iwctl` and first `passwd`. Order that avoids it: login on panel first, then join the network.

## G5 - a key on p2 doesn't spare first interactive login

Image builder's first-boot unit installs `authorized_keys` for root from p2. An expired password is expected to be demanded by PAM account check even if the login itself was by key (and a non-interactive `ssh host command` can't answer). Unmeasured: first card (2026-11-28) had key installed as expected but first login was the interactive one over USB console (which set the new password) and SSH with the key was after that (the order this gap is about not tried). If true "flash, key on p2, script the rest" requires one interactive login first.

## G6 - default image carries a compiler

`packages.txt` is what the lab cards were built with and includes `base-devel` and `git` (`/usr/lib` is 1328 MiB of the first tarball's 1932 MiB). Whether a handheld's default image should carry a toolchain is a product decision not yet made.

## G7 - closed 2026-11-28 (booted on the board)

Image built from this repository's tarball ran on the lab board from a fresh card, passed the lab's acceptance script, 38 rows none failed (README, "On the board").
