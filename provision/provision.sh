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

for f in packages.txt accounts.conf kernel.pkg.tar.zst hostname uconsole-pacman-keyring.service \
         board/files.sha256 board/scripts/apply-overlay.sh; do
	[ -s "$P/$f" ] || die "input $P/$f is missing or empty"
done
# shellcheck source=/dev/null
. "$P/accounts.conf"
: "${ROOT_PASSWORD:?accounts.conf: ROOT_PASSWORD}" "${USER_NAME:?accounts.conf: USER_NAME}"
: "${USER_PASSWORD:?accounts.conf: USER_PASSWORD}" "${USER_GROUPS:?accounts.conf: USER_GROUPS}"
# The build's date (scripts/mkrootfs.sh passes it as a build argument).  Exported, so that what
# pacman's hooks generate takes its time from it - the Java keystore of the CA certificates did
# not, and differed between two builds - and used below for pacman's install dates.
: "${SOURCE_DATE_EPOCH:?no SOURCE_DATE_EPOCH (scripts/mkrootfs.sh passes it)}"
case $SOURCE_DATE_EPOCH in *[!0-9]*) die "SOURCE_DATE_EPOCH must be whole seconds" ;; esac
export SOURCE_DATE_EPOCH

# pacman's download sandbox uses Landlock, which a container under qemu-user does not offer.
# Switched off for this build only, on the command line: /etc/pacman.conf is not touched.  The
# kernel the image ships has Landlock since 7.3.7-r01.2 - not before: this comment said so while it
# was false, and `pacman -Sy` failed on the device (nightly-20261202).  check-rootfs.py now checks.
# Scriptlets and hooks that want a running systemd fail here and make pacman exit non-zero; that
# is reported, and what matters is verified explicitly after each step.
# The Arch RISC-V mirror stalls now and then ("Operation too slow. Less than 1 bytes/sec
# transferred the last 10 seconds"): on 2026-11-28 two builds in a row failed that way, one while
# installing and one while recording package files, with the mirror answering normally in between.
# So a pacman call whose output shows a failed download is retried, up to three times, after 10, 20
# and 40 s; what it already fetched stays in the cache.  Any other non-zero exit is not retried.
PACMAN_CONF=()
pk() {
	local rc attempt delay log
	log=$(mktemp)
	for attempt in 0 1 2 3; do
		rc=0
		pacman "${PACMAN_CONF[@]}" --noconfirm --disable-sandbox "$@" 2>&1 | tee "$log" || rc=${PIPESTATUS[0]}
		[ "$rc" -ne 0 ] || break
		grep -q -E 'failed retrieving file|failed to retrieve some files|download library error' "$log" || break
		if [ "$attempt" -eq 3 ]; then
			echo "provision: pacman $1: downloads still failing after 3 retries"
			break
		fi
		delay=$((10 << attempt))
		echo "provision: pacman $1: a download failed; retry $((attempt + 1)) of 3 in ${delay}s"
		sleep "$delay"
	done
	rm -f "$log"
	[ "$rc" -eq 0 ] || echo "provision: pacman $1 exited $rc (verified below)"
}

say "keyring"
pacman-key --init
pacman-key --populate archlinux

# A rebuild (scripts/mkrootfs.sh --from-packages): the packages come from the files an earlier build
# recorded, not from the Arch RISC-V repository, which keeps no history.  They become a local
# repository, and every pacman call below uses a configuration that knows only it - same packages,
# same groups, same checks, so the same result.  /etc/pacman.conf is not touched.  The signatures
# stay detached beside the packages, as the Arch RISC-V repository serves them: embedded in the
# database, pacman validates by signature alone and records "pgp" where the first build recorded
# "sha256 + pgp" (measured 2026-11-28, 134 entries of pacman's database differed).  And the base's
# own sync databases go first: they date from the base, and pacman would judge by them which
# installed packages a repository has (it judged openssl-3, newer than the base, foreign).
if [ -d "$P/snapshot" ]; then
	say "a rebuild: packages from the recorded files only"
	rm -f /var/lib/pacman/sync/*
	mapfile -t snapfiles < <(find "$P/snapshot" -maxdepth 1 -name '*.pkg.tar.*' ! -name '*.sig' | sort)
	[ "${#snapfiles[@]}" -gt 0 ] || die "$P/snapshot holds no package files"
	repo-add -q "$P/snapshot/r01-snapshot.db.tar.gz" "${snapfiles[@]}" >/dev/null
	awk '/^\[/ && $0 != "[options]" {exit} {print}' /etc/pacman.conf > "$P/pacman.conf"
	printf '\n[r01-snapshot]\nSigLevel = Required DatabaseOptional\nServer = file://%s/snapshot\n' "$P" >> "$P/pacman.conf"
	PACMAN_CONF=(--config "$P/pacman.conf")
	echo "provision: ${#snapfiles[@]} recorded package files, as the only repository"
fi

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
# The default passwords are hashed with a salt made from the account's name, not a random one, so
# that two builds write the same /etc/shadow.  They are public and expired, so a fixed salt gives
# nothing away; the password set at the first login is hashed with a random salt as usual.
command -v openssl >/dev/null || die "openssl is needed to hash the default passwords"
default_hash() { # <account> <password>
	openssl passwd -6 -salt "$(printf 'uconsole-r01 %s' "$1" | sha256sum | cut -c1-16)" "$2"
}
usermod -p "$(default_hash root "$ROOT_PASSWORD")" root
id "$USER_NAME" >/dev/null 2>&1 || useradd -m -G "$USER_GROUPS" -s /usr/bin/bash "$USER_NAME"
usermod -p "$(default_hash "$USER_NAME" "$USER_PASSWORD")" "$USER_NAME"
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
install -Dm644 "$P/uconsole-pacman-keyring.service" /etc/systemd/system/uconsole-pacman-keyring.service
enable=(systemd-networkd.service systemd-resolved.service systemd-timesyncd.service
        iwd.service bluetooth.service sshd.service uconsole-pacman-keyring.service)
systemctl enable "${enable[@]}"
for u in "${enable[@]}"; do
	[ "$(systemctl is-enabled "$u" 2>/dev/null)" = enabled ] || die "$u is not enabled"
done
# tty1, the screen's login, is enabled by nothing here: the board's uconsole-console-generator
# wants getty@tty1 or kmsconvt@tty1 at every boot, as console= in uconsole.txt on p2 says (publish
# plan D43).  The base enables getty@tty1 (Arch's systemd.install), and an enable in /etc wins
# over the file - with console=kmscon it would also give tty1 two owners.  Disabled, not masked:
# kmscon's OnFailure=getty@tty1 is the way back to a login.
systemctl disable --quiet getty@tty1.service
for u in getty@tty1.service kmsconvt@tty1.service; do
	[ ! -e "/etc/systemd/system/getty.target.wants/$u" ] && [ ! -L "/etc/systemd/system/getty.target.wants/$u" ] ||
		die "$u is still enabled in /etc: uconsole.txt could not decide tty1"
done
[ -x /usr/lib/systemd/system-generators/uconsole-console-generator ] || die "the board's console generator is missing"
command -v mtype >/dev/null || die "mtools is missing: the console generator cannot read uconsole.txt"

say "the package files this root filesystem is made of"
# Every installed package that a repository has - the base tarball's included, which pacman fetches
# again - goes with its signature into a directory the export splits off: the files a rebuild needs,
# since the repository keeps no history.  A package no
# repository has is listed, not recorded; the kernel is one, and comes from its own pinned file.
mapfile -t native < <(pacman "${PACMAN_CONF[@]}" -Qqn)
pk -Sw "${native[@]}"
snap=/r01-package-snapshot
rm -rf "$snap" && mkdir -p "$snap"
declare -A pkgfile=() pkgsig=()
while IFS=$'\t' read -r n v f s; do
	pkgfile["$n $v"]=$f
	pkgsig["$n $v"]=$s
done < <(for db in /var/lib/pacman/sync/*.db; do bsdtar -xOf "$db"; done | awk '
	function flush() { if (name != "") print name "\t" ver "\t" fn "\t" sig; name = ver = fn = sig = "" }
	/^%FILENAME%$/ { flush(); key = $0; next }
	/^%[A-Z0-9]+%$/ { key = $0; next }
	$0 == "" { key = ""; next }
	key == "%FILENAME%" { fn = $0 } key == "%NAME%" { name = $0 } key == "%VERSION%" { ver = $0 } key == "%PGPSIG%" { sig = $0 }
	END { flush() }')
recorded=0 unsigned="" absent=""
while read -r n v; do
	f=${pkgfile["$n $v"]:-}
	if [ -z "$f" ] || [ ! -f "/var/cache/pacman/pkg/$f" ]; then absent="$absent $n"; continue; fi
	cp "/var/cache/pacman/pkg/$f" "$snap/"
	# The Arch RISC-V repository signs each package with a detached .sig beside it, which pacman
	# fetched into its cache and verified (2026-11-28: no signature in its databases, "sha256 + pgp"
	# recorded for every package it installed).  A rebuild's local repository carries them in its
	# database instead, so that is where they are found the second time.
	if [ -s "/var/cache/pacman/pkg/$f.sig" ]; then
		cp "/var/cache/pacman/pkg/$f.sig" "$snap/"
	elif [ -n "${pkgsig["$n $v"]:-}" ]; then
		printf '%s' "${pkgsig["$n $v"]}" | base64 -d > "$snap/$f.sig"
	else
		unsigned="$unsigned $n"
	fi
	recorded=$((recorded + 1))
done < <(pacman "${PACMAN_CONF[@]}" -Qn)
[ -z "$absent" ] || die "installed packages whose files are not in the cache:$absent"
[ -z "$unsigned" ] || die "packages without a signature in their repository database:$unsigned"
echo "provision: $recorded package files recorded with their signatures; not from a repository: $(pacman "${PACMAN_CONF[@]}" -Qqm | tr '\n' ' ')"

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
find /var/log -type f -name '*.log' -delete 2>/dev/null || true
rm -rf /var/log/journal/*

say "the same bytes from the same inputs"
# What two builds from identical inputs still wrote differently (measured 2026-11-28), and what
# holds the day's repository state rather than what was installed:
#  - pacman's install dates: the build's date instead of the moment each package went in;
pacman_dbs=(/var/lib/pacman/local/*/desc)
sed -i "/^%INSTALLDATE%\$/{n;s/^[0-9]*\$/$SOURCE_DATE_EPOCH/}" "${pacman_dbs[@]}"
other=$(awk -v d="$SOURCE_DATE_EPOCH" 'p {if ($0 != d) n++; p=0} /^%INSTALLDATE%$/ {p=1} END {print n+0}' "${pacman_dbs[@]}")
[ "$other" = 0 ] || die "$other packages still carry an install date other than the build's"
#  - the sync databases, the repository as it was that day: a card runs `pacman -Syu` first;
rm -f /var/lib/pacman/sync/*
#  - the keyring, made with a fresh master key: each card makes its own on its first boot
#    (uconsole-pacman-keyring.service; docs/GAPS.md G1);
rm -rf /etc/pacman.d/gnupg
#  - ldconfig's auxiliary cache (timestamps; ldconfig remakes it), and the account files'
#    backups, written by the account tools above.
rm -f /var/cache/ldconfig/aux-cache /etc/passwd- /etc/group- /etc/shadow- /etc/gshadow-
echo "provision: ${#pacman_dbs[@]} install dates set to $SOURCE_DATE_EPOCH; keyring, sync databases, logs, caches and backups removed"

say "refusals"
# None of these may exist in a root filesystem that leaves this script.
bad=""
for f in /etc/ssh/ssh_host_* /etc/systemd/system/getty@tty1.service.d/autologin.conf \
         /etc/systemd/system/telnetd.service /etc/ssh/sshd_config.d/*debug* /etc/pacman.d/gnupg \
         /var/log/pacman.log /var/cache/ldconfig/aux-cache; do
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
