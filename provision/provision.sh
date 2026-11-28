#!/usr/bin/env bash
# Turn the Arch RISC-V base into the uConsole R-01 root filesystem.
#
# Runs INSIDE the riscv64 root filesystem, under qemu-user, as the one RUN step of
# provision/Dockerfile. There is no PID 1 here: services are enabled, never started, and anything
# a package scriptlet wanted from a running systemd is checked afterwards instead of trusted.
#
# Inputs, all under /provision (put there by scripts/mkrootfs.sh):
#   packages.txt            what to install on top of the base
#   accounts.conf           the two accounts and their default (expired) passwords
#   kernel.pkg.tar.zst      the kernel package, installed with pacman so that it is owned
#   board/                  a checkout of uconsole-r01-board: overlay/, firmware/, files.sha256
#   hostname                the default host name
#
# Leaves no trace of itself: /provision is removed at the end.
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin
export LANG=C LC_ALL=C
export SYSTEMD_COLORS=0
# systemctl: work on the unit files, do not look for a manager to talk to.
export SYSTEMD_OFFLINE=1

P=/provision
say() { printf '\n== %s\n' "$*"; }
die() { echo "provision: FATAL: $*" >&2; exit 1; }

for f in packages.txt accounts.conf kernel.pkg.tar.zst hostname board/files.sha256 board/scripts/apply-overlay.sh; do
	[ -s "$P/$f" ] || die "input $P/$f is missing or empty"
done
# shellcheck source=/dev/null
. "$P/accounts.conf"
: "${ROOT_PASSWORD:?accounts.conf: ROOT_PASSWORD}" "${USER_NAME:?accounts.conf: USER_NAME}"
: "${USER_PASSWORD:?accounts.conf: USER_PASSWORD}" "${USER_GROUPS:?accounts.conf: USER_GROUPS}"

# pacman's download sandbox uses Landlock, which a container under qemu-user does not offer.
# Switched off for this build only, on the command line: /etc/pacman.conf is not touched, and
# the kernel the image ships has Landlock.
# Scriptlets and hooks that want a running systemd fail here and make pacman exit non-zero; that
# is reported, and what matters is verified explicitly after each step.
pk() {
	local rc=0
	pacman --noconfirm --disable-sandbox "$@" || rc=$?
	[ "$rc" -eq 0 ] || echo "provision: pacman $1 exited $rc (verified below)"
}

say "keyring"
pacman-key --init
pacman-key --populate archlinux

say "full upgrade of the base (the tarball is older than the repository)"
pk -Syu --needed

say "packages"
mapfile -t pkgs < <(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$P/packages.txt" | awk '{print $1}')
[ "${#pkgs[@]}" -gt 0 ] || die "packages.txt lists nothing"
pk -S --needed "${pkgs[@]}"
# A listed name is a package, or a group (pacman -Qg knows those).
missing=""
for p in "${pkgs[@]}"; do
	pacman -Q "$p" >/dev/null 2>&1 || pacman -Qg "$p" >/dev/null 2>&1 || missing="$missing $p"
done
[ -z "$missing" ] || die "not installed:$missing"
echo "provision: ${#pkgs[@]} listed names installed"

say "kernel package"
# The package depends on `initramfs`, inherited from Arch's kernel packaging. This image boots
# without one, so the dependency is declared satisfied instead of pulling in mkinitcpio and
# building an image nothing loads.
pk -U --assume-installed initramfs=1 "$P/kernel.pkg.tar.zst"
pacman -Q linux-uconsole-r01 || die "the kernel package is not registered with pacman"
krel=$(pacman -Qlq linux-uconsole-r01 | sed -n 's#^/usr/lib/modules/\([^/]*\)/vmlinuz$#\1#p')
[ -n "$krel" ] || die "the kernel package has no /usr/lib/modules/<release>/vmlinuz"
[ -s "/usr/lib/modules/$krel/modules.dep" ] || depmod -a "$krel"
[ -s "/usr/lib/modules/$krel/modules.dep" ] || die "no modules.dep for $krel"
echo "provision: kernel $krel, $(grep -c : "/usr/lib/modules/$krel/modules.dep") modules.dep entries"

say "board files"
"$P/board/scripts/apply-overlay.sh" / | tail -3

say "locale, host name"
sed -i 's/^#\(en_US\.UTF-8 UTF-8\)/\1/' /etc/locale.gen
grep -qx 'en_US.UTF-8 UTF-8' /etc/locale.gen || echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen
locale-gen
printf 'LANG=en_US.UTF-8\n' > /etc/locale.conf
# /etc/hostname, /etc/hosts and /etc/resolv.conf are written by scripts/mkrootfs.sh after the
# export: the builder mounts its own over them during this step.

say "accounts"
printf 'root:%s\n' "$ROOT_PASSWORD" | chpasswd
id "$USER_NAME" >/dev/null 2>&1 || useradd -m -G "$USER_GROUPS" -s /usr/bin/bash "$USER_NAME"
printf '%s:%s\n' "$USER_NAME" "$USER_PASSWORD" | chpasswd
# Expired: the first login has to set a new password.
chage -d 0 root
chage -d 0 "$USER_NAME"
for u in root "$USER_NAME"; do
	[ "$(awk -F: -v u="$u" '$1 == u {print $3}' /etc/shadow)" = 0 ] || die "password of $u is not marked expired"
done
# The board files give wheel passwordless sudo; make sure sudo accepts the file as installed.
visudo -cf /etc/sudoers.d/zz-wheel-nopasswd >/dev/null || die "sudoers drop-in from the board files is invalid"
id -nG "$USER_NAME" | tr ' ' '\n' | grep -qx wheel || die "$USER_NAME is not in wheel"

say "services"
enable=(systemd-networkd.service systemd-resolved.service systemd-timesyncd.service
        iwd.service bluetooth.service sshd.service)
systemctl enable "${enable[@]}"
for u in "${enable[@]}"; do
	[ "$(systemctl is-enabled "$u" 2>/dev/null)" = enabled ] || die "$u is not enabled"
done

say "nothing that belongs to one machine, nothing left over from the build"
# Host keys are made on the card's first boot (sshd.service wants sshdgenkeys.service).
rm -f /etc/ssh/ssh_host_*
# The base ships an empty /root/.ssh. Whoever installs a key creates the directory; an image that
# has one already cannot be told from an image that was given a key.
if [ -d /root/.ssh ]; then
	rmdir /root/.ssh || die "/root/.ssh is not empty: $(ls -A /root/.ssh | tr '\n' ' ')"
fi
# An empty machine-id: systemd writes a fresh one on the first boot.
rm -f /var/lib/dbus/machine-id /var/lib/systemd/random-seed
: > /etc/machine-id
rm -rf /var/cache/pacman/pkg/* /root/.cache /root/.bash_history /tmp/* /var/tmp/*
find /var/log -type f -name '*.log' ! -name pacman.log -delete 2>/dev/null || true
rm -rf /var/log/journal/*

say "refusals"
# None of these may exist in a root filesystem that leaves this script.
bad=""
for f in /etc/ssh/ssh_host_* /etc/systemd/system/getty@tty1.service.d/autologin.conf \
         /etc/systemd/system/telnetd.service /etc/ssh/sshd_config.d/*debug*; do
	[ ! -e "$f" ] || bad="$bad $f"
done
[ -z "$bad" ] || die "must not ship:$bad"
[ ! -s /etc/machine-id ] || die "/etc/machine-id is not empty"
# Read off the files: `sshd -T` cannot run here, it refuses to start without host keys.
if grep -rhiE '^[[:space:]]*PermitRootLogin[[:space:]]+yes' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/ 2>/dev/null | grep -q .; then
	die "sshd would let root log in with a password"
fi

rm -rf "$P"
echo
echo "provision: done: $(pacman -Qq | wc -l) packages, kernel $krel"
