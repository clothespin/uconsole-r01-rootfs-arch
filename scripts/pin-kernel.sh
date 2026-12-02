#!/usr/bin/env bash
# Pin the root filesystem to a kernel package: rewrite KERNEL_PKG_SHA256 in provision/inputs.conf.
#
#   scripts/pin-kernel.sh <linux-uconsole-r01-*.pkg.tar.zst> [--note TEXT]
#
# The comment above the pin is replaced by one saying what was pinned, when, and --note (where the
# package came from).  The Arch image repository pins the same file with its own
# scripts/pin-kernel.sh; the nightly's rebase runs both on the package it has just built.
#
# It edits and does not commit, and checks nothing about the package beyond its name.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
die() { echo "pin-kernel: $*" >&2; exit 1; }

[ $# -ge 1 ] || die "usage: scripts/pin-kernel.sh <linux-uconsole-r01-*.pkg.tar.zst> [--note TEXT]"
pkg=$1; shift
note=""
while [ $# -gt 0 ]; do
	case $1 in
		--note) note=${2:?--note needs a text}; shift 2 ;;
		*) die "unknown argument $1" ;;
	esac
done
[ -f "$pkg" ] || die "$pkg: no such file"
pkginfo=$(tar --zstd -xOf "$pkg" .PKGINFO) || die "$pkg: no .PKGINFO"
name=$(sed -n 's/^pkgname = //p' <<<"$pkginfo")
full=$(sed -n 's/^pkgver = //p' <<<"$pkginfo")
[ "$name" = linux-uconsole-r01 ] || die "$pkg is $name, not linux-uconsole-r01"
sha=$(sha256sum "$pkg" | cut -d' ' -f1)

f=$repo/provision/inputs.conf
[ "$(grep -c '^KERNEL_PKG_SHA256=' "$f")" = 1 ] || die "provision/inputs.conf does not set KERNEL_PKG_SHA256 exactly once"
grep -q '^# The kernel package (uconsole-r01-kernel-arch)' "$f" || die "provision/inputs.conf: the kernel pin's comment has moved"
comment="# linux-uconsole-r01 $full, pinned on $(date -u +%Y-%m-%d) by scripts/pin-kernel.sh${note:+: $note}.
# The Arch image repository pins the same file (its parts/inputs.sh)."
# The comment lines after the block's first line, up to KERNEL_PKG_SHA256=, are the pin's own.
PIN_SHA="$sha" PIN_COMMENT="$comment" awk '
	BEGIN { sha = ENVIRON["PIN_SHA"]; comment = ENVIRON["PIN_COMMENT"] }

	/^# The kernel package \(uconsole-r01-kernel-arch\)/ { print; print comment; skip = 1; next }
	skip && /^#/ { next }
	/^KERNEL_PKG_SHA256=/ { skip = 0; print "KERNEL_PKG_SHA256=" sha; next }
	{ skip = 0; print }
' "$f" > "$f.new"
mv "$f.new" "$f"
# shellcheck source=/dev/null
got=$(. "$f"; echo "$KERNEL_PKG_SHA256")
[ "$got" = "$sha" ] || die "provision/inputs.conf reads back KERNEL_PKG_SHA256=$got, not $sha"
echo "pin-kernel: provision/inputs.conf pins linux-uconsole-r01 $full, sha256 $sha"
