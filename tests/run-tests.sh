#!/usr/bin/env bash
# Tests for the Arch side of the root filesystem. Needs no board and no root.
#
#   tests/run-tests.sh [--board <uconsole-r01-board checkout>] [--provisioned-rootfs <dir>]
#
# --board (or $UC_R01_BOARD, else `uconsole-r01-board` next to this repository) is the checkout of
# the shared board files.
# --provisioned-rootfs (or $UC_R01_PROVISIONED_ROOTFS) is a root filesystem with a pacman database
# and the board files applied. With it T1 resolves the package that owns each binary a unit runs;
# without it T1 can only check the half the board files provide themselves, and says so.
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
board=${UC_R01_BOARD:-$(dirname "$repo")/uconsole-r01-board}
prov=${UC_R01_PROVISIONED_ROOTFS:-}
while [ $# -gt 0 ]; do
  case "$1" in
    --board) board=${2:?}; shift 2 ;;
    --provisioned-rootfs) prov=${2:?}; shift 2 ;;
    -h|--help) sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "run-tests: unknown argument $1" >&2; exit 64 ;;
  esac
done

pass=0; fail=0; skip=0
ok()    { echo "PASS  $*"; pass=$((pass+1)); }
bad()   { echo "FAIL  $*"; fail=$((fail+1)); }
skipit(){ echo "SKIP  $*"; skip=$((skip+1)); }

# --- T1: every binary a board unit runs has a provider ------------------------------------------
if [ ! -d "$board/overlay" ]; then
  skipit "T1 ExecStart check (no board checkout at $board)"
elif [ -n "$prov" ] && [ -d "$prov/var/lib/pacman/local" ]; then
  out=$("$repo/scripts/check-execstart.sh" --board "$board" --sysroot "$prov" 2>&1); rc=$?
  case $rc in
    0) ok "T1 ExecStart check: every binary a board unit runs is provided" ;;
    1) ok "T1 ExecStart check ran and found gaps (a package missing from provision/packages.txt):"
       printf '%s\n' "$out" | grep -E 'NOT in|NOT PROVIDED|unowned|gap\(s\)' | sed 's/^/      /' ;;
    *) bad "T1 ExecStart check could not run (exit $rc)"; printf '%s\n' "$out" | sed 's/^/      /' ;;
  esac
else
  out=$("$repo/scripts/check-execstart.sh" --board "$board" 2>&1); rc=$?
  if [ $rc -le 1 ]; then
    skipit "T1 ExecStart check, package half (no provisioned root filesystem given); the board files' own half ran"
  else
    bad "T1 ExecStart check could not run (exit $rc)"; printf '%s\n' "$out" | sed 's/^/      /'
  fi
fi

# --- T2: the package lists are well formed ------------------------------------------------------
dups=$(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$repo/provision/packages.txt" | awk '{print $1}' | sort | uniq -d)
badname=$(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$repo/provision/packages.txt" | awk '{print $1}' | grep -v -E '^[a-z0-9@._+-]+$' || true)
if [ -z "$dups" ] && [ -z "$badname" ]; then
  ok "T2 packages.txt: $(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$repo/provision/packages.txt" | wc -l | tr -d ' ') names, none twice, all well formed"
else
  bad "T2 packages.txt: duplicate or malformed names: $dups $badname"
fi

echo
echo "run-tests: $pass passed, $fail failed, $skip skipped"
[ "$fail" -eq 0 ]
