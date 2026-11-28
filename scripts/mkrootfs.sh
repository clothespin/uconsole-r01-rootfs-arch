#!/usr/bin/env bash
# Build the uConsole R-01 Arch root filesystem tarball.
#
#   scripts/mkrootfs.sh [--base FILE] [--fetch-base] [--kernel-pkg FILE] [--board DIR]
#                       [--from-packages FILE] [--out DIR] [--scratch DIR] [--keep]
#
# What it does: checks the three inputs against provision/inputs.conf, assembles a build context,
# runs provision/provision.sh inside the Arch RISC-V base under qemu-user (docker buildx, no
# container is created and no root is needed on the host), rewrites the three files the builder
# mounts over, and judges the result with scripts/check-rootfs.py. A tarball that fails the check
# is not left under its final name.
#
# Inputs and where they are looked for:
#   --base FILE        the Arch RISC-V base tarball ($UC_R01_BASE, else <scratch>/dl/). With
#                      --fetch-base it is downloaded from BASE_URL when it is not there.
#   --kernel-pkg FILE  the kernel package ($UC_R01_KERNEL_PKG, else the newest one in
#                      uconsole-r01-kernel-arch/packaging next to this repository)
#   --board DIR        a checkout of uconsole-r01-board ($UC_R01_BOARD, else next to this one)
#   --from-packages FILE
#                      a rebuild: install from the package files an earlier build recorded (its
#                      .package-files.tar) instead of from the Arch RISC-V repository, which keeps
#                      no history.  With that build's commits, base, kernel and board files, the
#                      tarball is the same bytes.
#
# Output, in --out (default: out/): rootfs-arch-<UTC date>.tar.zst, its .sha256, the list of
# installed package versions (.packages), the package files themselves with their signatures
# (.package-files.tar - what a rebuild needs, and what a published release keeps), the hashes of
# what it was built from (.inputs) and the build log (.log).
#
# Needs: docker with buildx, and qemu-user registered for riscv64 binaries (binfmt_misc, with the
# F flag so that it works inside the build). On Arch: qemu-user-static and
# qemu-user-static-binfmt.
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
projects=${UC_R01_PROJECTS:-$(dirname "$repo")}
scratch=${UC_R01_SCRATCH:-$projects/.scratch}
out=$repo/out
base=${UC_R01_BASE:-}
kernel_pkg=${UC_R01_KERNEL_PKG:-}
board=${UC_R01_BOARD:-$projects/uconsole-r01-board}
fetch=0; keep=0; from_packages=""
say() { printf '\n== %s\n' "$*"; }
die() { echo "mkrootfs: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
	case "$1" in
		--base) base=${2:?}; shift 2 ;;
		--fetch-base) fetch=1; shift ;;
		--kernel-pkg) kernel_pkg=${2:?}; shift 2 ;;
		--board) board=${2:?}; shift 2 ;;
		--from-packages) from_packages=${2:?}; shift 2 ;;
		--out) out=${2:?}; shift 2 ;;
		--scratch) scratch=${2:?}; shift 2 ;;
		--keep) keep=1; shift ;;
		-h|--help) sed -n '2,27p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) die "unknown argument $1" ;;
	esac
done

# shellcheck source=../provision/inputs.conf
. "$repo/provision/inputs.conf"
# shellcheck source=build-env
. "$repo/scripts/build-env"
# The build's date: unless set, the time of the last commit that changed what the build reads.
# The provisioner sets pacman's install dates to it and the export clamps every time to it, so the
# same commits and the same packages give the same tarball.
if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
	SOURCE_DATE_EPOCH=$(git -C "$repo" log -1 --format=%ct -- provision scripts 2>/dev/null || true)
	[ -n "$SOURCE_DATE_EPOCH" ] || die "SOURCE_DATE_EPOCH is unset and $repo has no history to take it from (a shallow clone?): set it"
	sde_from="the last commit that changed provision/ or scripts/"
else
	sde_from="the environment"
fi
case $SOURCE_DATE_EPOCH in *[!0-9]*) die "SOURCE_DATE_EPOCH must be whole seconds" ;; esac
# A pipeline that has just built the kernel package itself names its hash here; the .inputs file
# beside the tarball records whichever hash was used.
KERNEL_PKG_SHA256=${UC_R01_KERNEL_PKG_SHA256:-$KERNEL_PKG_SHA256}
[ -n "$base" ] || base=$scratch/dl/$(basename "$BASE_URL")
if [ -z "$kernel_pkg" ]; then
	kernel_pkg=$(find "$projects/uconsole-r01-kernel-arch/packaging" -maxdepth 1 -name 'linux-uconsole-r01-*-riscv64.pkg.tar.zst' 2>/dev/null | sort | tail -1)
fi

say "inputs"
command -v docker >/dev/null || die "docker is not installed"
docker buildx version >/dev/null 2>&1 || die "docker has no buildx"
b=/proc/sys/fs/binfmt_misc/qemu-riscv64
{ [ -r "$b" ] && grep -qx enabled "$b"; } || die "qemu-user is not registered for riscv64 binaries ($b); install qemu-user-static and its binfmt registration"
grep -q '^flags:.*F' "$b" || die "the riscv64 binfmt entry lacks the F flag, so the interpreter would not be found inside the build"

if [ ! -f "$base" ] && [ "$fetch" = 1 ]; then
	mkdir -p "$(dirname "$base")"
	echo "   fetching $BASE_URL"
	curl -fL --retry 3 -o "$base.part" "$BASE_URL" && mv "$base.part" "$base"
fi
[ -f "$base" ] || die "no base tarball at $base (give --base, or --fetch-base to download $BASE_URL)"
base_sha=$(sha256sum "$base" | cut -d' ' -f1)
if [ -n "${BASE_SHA256:-}" ] && [ "$base_sha" != "$BASE_SHA256" ]; then
	die "base tarball sha256 $base_sha is not the pinned $BASE_SHA256 (empty BASE_SHA256 in provision/inputs.conf accepts any)"
fi
echo "   base           $base_sha  $(basename "$base")"

[ -n "$kernel_pkg" ] && [ -f "$kernel_pkg" ] || die "no kernel package (give --kernel-pkg)"
kernel_sha=$(sha256sum "$kernel_pkg" | cut -d' ' -f1)
[ "$kernel_sha" = "$KERNEL_PKG_SHA256" ] || die "kernel package sha256 $kernel_sha is not the pinned $KERNEL_PKG_SHA256"
echo "   kernel package $kernel_sha  $(basename "$kernel_pkg")"

[ -f "$board/files.sha256" ] || die "no board checkout at $board (give --board)"
board_sha=$(sha256sum "$board/files.sha256" | cut -d' ' -f1)
[ "$board_sha" = "$BOARD_MANIFEST_SHA256" ] || die "board manifest sha256 $board_sha is not the pinned $BOARD_MANIFEST_SHA256"
board_commit=$(git -C "$board" rev-parse HEAD 2>/dev/null || echo unknown)
[ -z "$(git -C "$board" status --porcelain 2>/dev/null)" ] || die "the board checkout has uncommitted changes; its manifest would not describe what is built"
echo "   board files    $board_sha  files.sha256 at ${board_commit:0:12}"

mkdir -p "$scratch" "$out"
ctx=$(mktemp -d "$scratch/mkrootfs.XXXXXX")
cleanup() { [ "$keep" = 1 ] && echo "mkrootfs: build context kept: $ctx" || rm -rf "$ctx"; }
trap cleanup EXIT

say "build context"
# from stdin: given a path, zstd skips a symbolic link, and with -q it does so without a word
zstd -dcq < "$base" > "$ctx/base.tar"
[ -s "$ctx/base.tar" ] || die "the base tarball decompressed to nothing"
mkdir -p "$ctx/provision/board"
cp "$repo/provision/provision.sh" "$repo/provision/packages.txt" "$repo/provision/accounts.conf" \
	"$repo/provision/uconsole-pacman-keyring.service" "$ctx/provision/"
cp "$kernel_pkg" "$ctx/provision/kernel.pkg.tar.zst"
printf '%s\n' "$HOSTNAME_DEFAULT" > "$ctx/provision/hostname"
# the board files as git has them: what the manifest describes, and nothing that is merely lying
# in the checkout
git -C "$board" archive HEAD overlay firmware files.sha256 scripts/apply-overlay.sh | tar -x -C "$ctx/provision/board"
if [ -n "$from_packages" ]; then
	[ -f "$from_packages" ] || die "no package file archive at $from_packages"
	mkdir -p "$ctx/provision/snapshot"
	tar -x -C "$ctx/provision/snapshot" -f "$from_packages"
	from_sha=$(sha256sum "$from_packages" | cut -d' ' -f1)
	echo "   a rebuild, from $(find "$ctx/provision/snapshot" -name '*.pkg.tar.*' ! -name '*.sig' | wc -l) recorded package files ($from_sha)"
fi
cp "$repo/provision/Dockerfile" "$ctx/Dockerfile"
du -sh "$ctx" | sed 's/^/   /'

stamp=$(date -u +%Y%m%d)
name=rootfs-arch-$stamp
log=$out/$name.log
say "provisioning under qemu-user (log: $log)"
echo "   source date $SOURCE_DATE_EPOCH ($(date -u -d "@$SOURCE_DATE_EPOCH" +%Y-%m-%dT%H:%M:%SZ), from $sde_from)"
if ! docker buildx build --platform linux/riscv64 --no-cache --progress=plain \
		--build-arg "SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH" \
		--output "type=tar,dest=$ctx/rootfs.raw.tar" "$ctx" > "$log" 2>&1; then
	tail -30 "$log" >&2
	die "the provisioning step failed (see $log)"
fi
grep -E '^#[0-9]+ [0-9.]+ (== |provision: )' "$log" | sed -E 's/^#[0-9]+ [0-9.]+ /   /' | tail -40

say "export, in the pinned container ($ARCH_IMAGE, Arch archive $ARCH_ARCHIVE_DATE)"
# fix-rootfs-tar.py's tar writer and zstd decide the bytes of the tarball, so they run in the
# environment scripts/build-env pins, the same on every machine.
mkdir -p "$repo/.cache/pacman-pkg"
docker run --rm -e ARCH_ARCHIVE_DATE="$ARCH_ARCHIVE_DATE" \
	-v "$ctx:$ctx" -v "$repo:$repo:ro" -v "$repo/.cache/pacman-pkg:/var/cache/pacman/pkg" \
	"$ARCH_IMAGE" bash "$repo/scripts/export-in-container.sh" \
	"$repo" "$ctx" "$HOSTNAME_DEFAULT" "$SOURCE_DATE_EPOCH" "$(id -u):$(id -g)" 2>&1 | sed 's/^fix-rootfs-tar:/   fix-rootfs-tar:/'
[ -s "$ctx/rootfs.tar.zst" ] || die "the export step produced no tarball"
rm -f "$ctx/rootfs.raw.tar"

say "check"
if ! python3 "$repo/scripts/check-rootfs.py" "$ctx/rootfs.tar" --board "$board" --source-date-epoch "$SOURCE_DATE_EPOCH" \
		--packages "$repo/provision/packages.txt" --list-packages "$out/$name.packages"; then
	keep=1
	die "the root filesystem failed its check; it was not written to $out"
fi

tar_sha=$(sha256sum "$ctx/rootfs.tar" | cut -d' ' -f1)
mv "$ctx/rootfs.tar.zst" "$out/$name.tar.zst"
mv "$ctx/package-files.tar" "$out/$name.package-files.tar"
pf_sha=$(sha256sum "$out/$name.package-files.tar" | cut -d' ' -f1)
pf_count=$(tar -tf "$out/$name.package-files.tar" | grep -vc '\.sig$' || true)
( cd "$out" && sha256sum "$name.tar.zst" > "$name.tar.zst.sha256" )
{
	echo "# what $name.tar.zst was built from"
	echo "base           $base_sha  $BASE_URL"
	echo "kernel package $kernel_sha  $(basename "$kernel_pkg")"
	echo "board files    $board_sha  uconsole-r01-board ${board_commit}"
	echo "rootfs-arch    $(git -C "$repo" rev-parse HEAD 2>/dev/null || echo unknown)$([ -z "$(git -C "$repo" status --porcelain 2>/dev/null)" ] || echo ' (with uncommitted changes)')"
	echo "source date    $SOURCE_DATE_EPOCH ($(date -u -d "@$SOURCE_DATE_EPOCH" +%Y-%m-%dT%H:%M:%SZ), from $sde_from)"
	echo "tar sha256     $tar_sha  (the uncompressed tar: the hash two builds of the same inputs share)"
	echo "package files  $pf_sha  $name.package-files.tar ($pf_count packages with their signatures)"
	[ -z "$from_packages" ] || echo "rebuilt from   $from_sha  $(basename "$from_packages")"
	echo "built          $(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$out/$name.inputs"
say "done"
echo "   $out/$name.tar.zst  $(du -h "$out/$name.tar.zst" | cut -f1)  sha256 $(cut -c1-16 "$out/$name.tar.zst.sha256")…"
echo "   $(wc -l < "$out/$name.packages") packages listed in $name.packages"
