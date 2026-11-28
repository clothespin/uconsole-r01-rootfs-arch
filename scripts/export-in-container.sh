#!/usr/bin/env bash
# Inside the pinned container (scripts/build-env), started by scripts/mkrootfs.sh: move to the
# pinned day of the Arch archive, install Python and zstd, normalise the exported tar, split off the
# recorded package files, and compress.  Not meant to be run by hand.
#
#   export-in-container.sh <repo> <build context> <host name> <source date> <uid:gid>
set -euo pipefail
repo=$1 ctx=$2 host=$3 sde=$4 owner=$5
: "${ARCH_ARCHIVE_DATE:?}"

# archive.archlinux.org answers intermittently (2026-11-28: two builds failed on "Connection timed
# out" fetching core.db).  An archive day never changes, so its databases are kept with pacman's
# package cache once fetched - the cache is mounted from the repository, and cached in CI - and
# what still has to be downloaded is retried.
retry() {
	local i
	for i in 1 2 3 4 5; do
		"$@" && return 0
		echo "export-in-container: attempt $i failed: $*" >&2
		sleep $((i * 10))
	done
	return 1
}
echo "Server = https://archive.archlinux.org/repos/$ARCH_ARCHIVE_DATE/\$repo/os/\$arch" > /etc/pacman.d/mirrorlist
dbs=/var/cache/pacman/pkg/sync-dbs-$(printf '%s' "$ARCH_ARCHIVE_DATE" | tr / -)
if [ -s "$dbs/core.db" ] && [ -s "$dbs/extra.db" ]; then
	cp "$dbs/core.db" "$dbs/extra.db" /var/lib/pacman/sync/
else
	retry pacman -Syy --noconfirm >/dev/null
	mkdir -p "$dbs" && cp /var/lib/pacman/sync/core.db /var/lib/pacman/sync/extra.db "$dbs/"
fi
retry pacman -Suu --noconfirm >/dev/null
retry pacman -S --noconfirm --needed python zstd >/dev/null

python3 "$repo/scripts/fix-rootfs-tar.py" "$ctx/rootfs.raw.tar" --hostname "$host" --source-date-epoch "$sde" \
	--package-snapshot "$ctx/package-files.tar" > "$ctx/rootfs.tar"
zstd -T1 -10 -q -f "$ctx/rootfs.tar" -o "$ctx/rootfs.tar.zst"
echo "   $(python3 --version), $(zstd --version | cut -d, -f1)"
chown "$owner" "$ctx/rootfs.tar" "$ctx/rootfs.tar.zst" "$ctx/package-files.tar"
chown -R "$owner" /var/cache/pacman/pkg
