#!/usr/bin/env python3
"""Judge a root filesystem tarball without unpacking it.

    check-rootfs.py ROOTFS.tar[.zst] --board <uconsole-r01-board checkout> [--packages FILE] [--list-packages OUT]

Reads the tar once and reports one line per check: PASS or FAIL, and what was found. Exit 0 only
when every check passes. What it checks is what a card built from this tarball depends on, and
what it must not carry:

  - the board files are the manifest's bytes and modes, every one of them;
  - every listed package is in the pacman database, and so is the kernel, with its vmlinuz;
  - the keyboard updater has both the kernel's CDC ACM driver and the dfu-util executable;
  - the two accounts exist, have a password, and the password is marked expired;
  - the services a card needs at boot are enabled;
  - nothing of one machine or of the lab: no host key, a zero-length machine-id, no autologin,
    no telnet unit, no sshd setting that lets root in with a password, no stored Wi-Fi network;
  - the three files the builder mounts over are what an installed system has;
  - with --source-date-epoch, the same bytes from the same inputs: no time later than that date,
    every pacman install date equal to it, and no keyring, sync database, pacman log, ldconfig
    cache or account-file backup, which two builds of the same inputs write differently.
"""
import argparse
import hashlib
import io
import re
import subprocess
import sys
import tarfile

ENABLED = ("systemd-networkd.service", "systemd-resolved.service", "systemd-timesyncd.service",
           "iwd.service", "bluetooth.service", "sshd.service", "uconsole-pacman-keyring.service")


def norm(name):
    while name.startswith("./"):
        name = name[2:]
    return name.rstrip("/")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("tar")
    ap.add_argument("--board", required=True)
    ap.add_argument("--packages")
    ap.add_argument("--accounts", default="root,cpi")
    ap.add_argument("--list-packages")
    ap.add_argument("--source-date-epoch", type=int)
    a = ap.parse_args()

    # the board manifest: path in the root filesystem -> (sha256, size, mode)
    want = {}
    for line in open(f"{a.board}/files.sha256"):
        if line.startswith("#") or not line.strip():
            continue
        digest, size, mode, path = line.split(None, 3)
        path = path.strip()
        target = path[len("overlay/"):] if path.startswith("overlay/") else "usr/lib/firmware/brcm/" + path.split("/", 1)[1]
        want[target] = (digest, int(size), int(mode, 8))

    if a.tar.endswith(".zst"):
        proc = subprocess.Popen(["zstd", "-dcq"], stdin=open(a.tar, "rb"), stdout=subprocess.PIPE)
        stream = proc.stdout
    else:
        proc, stream = None, open(a.tar, "rb")

    small = {}            # contents of the few files that are read
    names = {}            # name -> (type, mode, linkname, size)
    newest = (0, "")      # the latest mtime in the tar, and whose
    board_bad, board_seen = [], 0
    keep = re.compile(r"^(etc/(shadow|passwd|group|machine-id|hostname|hosts|ssh/sshd_config|ssh/sshd_config\.d/.*|locale\.conf|vconsole\.conf|pacman\.conf)|var/lib/pacman/local/[^/]+/desc|usr/lib/modules/[^/]+/config)$")
    with tarfile.open(fileobj=stream, mode="r|") as tf:
        for m in tf:
            name = norm(m.name)
            kind = "dir" if m.isdir() else "link" if m.issym() else "hard" if m.islnk() else "file" if m.isreg() else "other"
            names[name] = (kind, m.mode & 0o7777, m.linkname, m.size)
            if m.mtime > newest[0]:
                newest = (m.mtime, name)
            data = None
            if m.isreg() and (name in want or keep.match(name)):
                data = tf.extractfile(m).read()
                if keep.match(name):
                    small[name] = data
            if name in want:
                board_seen += 1
                digest, size, mode = want[name]
                if m.issym():
                    got = hashlib.sha256(m.linkname.encode()).hexdigest()
                    ok = got == digest
                else:
                    ok = data is not None and hashlib.sha256(data).hexdigest() == digest and (m.mode & 0o7777) == mode
                if not ok:
                    board_bad.append(name)
    if proc:
        proc.wait()

    results = []

    def check(label, ok, detail):
        results.append(ok)
        print(f"{'PASS' if ok else 'FAIL'}  {label}: {detail}")

    missing = sorted(set(want) - set(names))
    check("board files", not board_bad and not missing,
          f"{board_seen - len(board_bad)}/{len(want)} manifest entries present with the manifest's bytes and mode"
          + (f"; wrong: {board_bad[:5]}" if board_bad else "") + (f"; missing: {missing[:5]}" if missing else ""))

    pkgs, provided = {}, set()
    for name, data in small.items():
        if name.startswith("var/lib/pacman/local/"):
            lines = data.decode("utf-8", "replace").split("\n")
            pkgs[lines[lines.index("%NAME%") + 1]] = lines[lines.index("%VERSION%") + 1]
            if "%PROVIDES%" in lines:
                i = lines.index("%PROVIDES%") + 1
                while i < len(lines) and lines[i]:
                    provided.add(re.split(r"[=<>]", lines[i])[0])
                    i += 1
    if a.list_packages:
        with open(a.list_packages, "w") as f:
            f.write("".join(f"{n} {v}\n" for n, v in sorted(pkgs.items())))
    if a.packages:
        listed = [l.split()[0] for l in open(a.packages) if l.strip() and not l.lstrip().startswith("#")]
        absent = [p for p in listed if p not in pkgs and p not in provided]
        alias = [p for p in listed if p not in pkgs and p in provided]
        check("packages", not absent, f"{len(listed) - len(absent)}/{len(listed)} listed packages installed, {len(pkgs)} in all"
              + (f"; absent: {absent}" if absent else "") + (f"; listed by a name another package provides: {alias}" if alias else ""))
    kernel = pkgs.get("linux-uconsole-r01")
    vmlinuz = [n for n in names if re.fullmatch(r"usr/lib/modules/[^/]+/vmlinuz", n)]
    moddep = [n for n in names if re.fullmatch(r"usr/lib/modules/[^/]+/modules\.dep", n)]
    check("kernel", bool(kernel) and len(vmlinuz) == 1 and len(moddep) == 1,
          f"linux-uconsole-r01 {kernel or 'NOT in the pacman database'}; vmlinuz: {vmlinuz or 'none'}; modules.dep: {'yes' if moddep else 'no'}")

    # pacman downloads as DownloadUser in a Landlock sandbox; a kernel without Landlock makes every
    # `pacman -Sy` on the device fail (nightly-20261202 on the board: "Landlock is not supported by
    # the kernel!").  The kernel package's own config says whether it has it.
    kconf = [d for n, d in small.items() if re.fullmatch(r"usr/lib/modules/[^/]+/config", n)]
    landlock = len(kconf) == 1 and re.search(rb"(?m)^CONFIG_SECURITY_LANDLOCK=y$", kconf[0]) is not None
    sandbox_user = re.search(rb"(?m)^\s*DownloadUser\s*=", small.get("etc/pacman.conf", b"")) is not None
    check("pacman's sandbox", landlock or not sandbox_user,
          f"the kernel's config {'has' if landlock else 'does NOT have'} CONFIG_SECURITY_LANDLOCK=y; "
          f"pacman.conf {'sets' if sandbox_user else 'does not set'} DownloadUser")

    # The vendor flasher needs CDC ACM to request DFU and dfu-util to transfer the image.
    usb_acm = len(kconf) == 1 and b"CONFIG_USB_ACM=y" in kconf[0].splitlines()
    dfu_util = names.get("usr/bin/dfu-util")
    dfu_executable = bool(dfu_util and dfu_util[0] == "file" and dfu_util[1] & 0o111)
    check("keyboard firmware updater", usb_acm and dfu_executable,
          f"CONFIG_USB_ACM=y: {'yes' if usb_acm else 'no'}; "
          f"/usr/bin/dfu-util executable: {'yes' if dfu_executable else 'no'}")

    shadow = {l.split(":")[0]: l.split(":") for l in small.get("etc/shadow", b"").decode().splitlines() if l}
    passwd = {l.split(":")[0]: l.split(":") for l in small.get("etc/passwd", b"").decode().splitlines() if l}
    acc_ok, acc_detail = True, []
    for u in a.accounts.split(","):
        f = shadow.get(u)
        has_hash = bool(f) and f[1].startswith("$")
        expired = bool(f) and f[2] == "0"
        acc_ok &= u in passwd and has_hash and expired
        acc_detail.append(f"{u}: {'present' if u in passwd else 'ABSENT'}, {'has a password' if has_hash else 'NO password hash'}, {'expired' if expired else 'NOT marked expired'}")
    others = sorted(u for u, f in shadow.items() if f[1].startswith("$") and u not in a.accounts.split(","))
    check("accounts", acc_ok and not others, "; ".join(acc_detail) + (f"; other accounts with a password: {others}" if others else "; no other account has a password"))
    wheel = [l.split(":") for l in small.get("etc/group", b"").decode().splitlines() if l.startswith("wheel:")]
    user = [u for u in a.accounts.split(",") if u != "root"]
    in_wheel = bool(wheel) and all(u in wheel[0][3].split(",") for u in user)
    check("sudo", in_wheel and "etc/sudoers.d/zz-wheel-nopasswd" in names and names["etc/sudoers.d/zz-wheel-nopasswd"][1] == 0o440,
          f"{','.join(user)} in wheel: {in_wheel}; the board's sudoers file present with mode 0440: {names.get('etc/sudoers.d/zz-wheel-nopasswd', ('', 0))[1] == 0o440}")

    wanted = {n.rsplit("/", 1)[1] for n in names if re.fullmatch(r"etc/systemd/system/[^/]+\.(wants|requires)/[^/]+", n)}
    not_enabled = [u for u in ENABLED if u not in wanted]
    check("services", not not_enabled, f"{len(ENABLED) - len(not_enabled)}/{len(ENABLED)} enabled" + (f"; not enabled: {not_enabled}" if not_enabled else ""))

    # tty1 is the board's console generator's to decide, from uconsole.txt (publish plan D43): an
    # enable in /etc would win over the file, and with console=kmscon give tty1 two owners.
    tty1 = [n for n in names if re.fullmatch(r"etc/systemd/system/getty\.target\.wants/(getty|kmsconvt)@tty1\.service", n)]
    gen = names.get("usr/lib/systemd/system-generators/uconsole-console-generator")
    check("tty1 from uconsole.txt", not tty1 and gen is not None and gen[1] & 0o111 != 0,
          (f"enabled in /etc: {tty1}" if tty1 else "nothing in /etc enables a login on tty1")
          + ("; the console generator is installed" if gen is not None else "; the console generator is MISSING"))

    hostkeys = [n for n in names if re.fullmatch(r"etc/ssh/ssh_host_.*", n)]
    mid = names.get("etc/machine-id")
    autologin = [n for n in names if "autologin" in n and n.startswith("etc/systemd")]
    telnet = [n for n in names if re.search(r"(^|/)telnet[^/]*\.(service|socket)$", n)]
    rootlogin = [n for n, d in small.items() if n.startswith("etc/ssh/sshd_config") and re.search(rb"(?im)^\s*PermitRootLogin\s+yes", d)]
    wifi = [n for n in names if re.fullmatch(r"var/lib/iwd/[^/]+\.(psk|open|8021x)", n)]
    leftovers = [n for n in names if n == ".dockerenv" or n.split("/")[0] in ("provision", "r01-package-snapshot")]
    keys = [n for n in names if re.fullmatch(r"(root|home/[^/]+)/\.ssh(/.*)?", n)]
    cache = [n for n in names if n.startswith("var/cache/pacman/pkg/") and names[n][0] == "file"]
    bad = hostkeys + autologin + telnet + rootlogin + wifi + leftovers + cache[:3] + keys
    check("nothing of one machine", not bad and mid is not None and mid[3] == 0,
          f"host keys {len(hostkeys)}, machine-id {'empty' if mid and mid[3] == 0 else 'NOT EMPTY or missing'}, autologin {len(autologin)}, telnet units {len(telnet)}, "
          f"root-password-login settings {len(rootlogin)}, stored Wi-Fi networks {len(wifi)}, .ssh directories {len(keys)}, build leftovers {len(leftovers)}, cached packages {len(cache)}")

    resolv = names.get("etc/resolv.conf")
    host = small.get("etc/hostname", b"").decode().strip()
    hosts = small.get("etc/hosts", b"").decode()
    check("network identity files", bool(resolv) and resolv[0] == "link" and resolv[2].endswith("run/systemd/resolve/stub-resolv.conf") and bool(host) and host in hosts,
          f"resolv.conf -> {resolv[2] if resolv and resolv[0] == 'link' else 'NOT a link'}; hostname '{host}'; hosts names it: {bool(host) and host in hosts}")
    stray = [n for n in names if n.split("/")[0] in ("proc", "sys", "dev", "run", "tmp") and "/" in n]
    check("empty runtime directories", not stray, f"{len(stray)} entries under /proc /sys /dev /run /tmp" + (f", e.g. {stray[:3]}" if stray else ""))

    if a.source_date_epoch is not None:
        sde = a.source_date_epoch
        dates = []
        for name, data in small.items():
            if name.startswith("var/lib/pacman/local/"):
                lines = data.decode("utf-8", "replace").split("\n")
                if "%INSTALLDATE%" in lines:
                    dates.append(lines[lines.index("%INSTALLDATE%") + 1])
        other_dates = [d for d in dates if d != str(sde)]
        varying = [n for n in names if n.startswith("etc/pacman.d/gnupg/") or n.startswith("var/lib/pacman/sync/")
                   or n in ("var/log/pacman.log", "var/cache/ldconfig/aux-cache", "etc/passwd-", "etc/group-",
                            "etc/shadow-", "etc/gshadow-")]
        check("the same bytes from the same inputs", newest[0] <= sde and not other_dates and not varying,
              f"newest time {newest[0]} ({newest[1] or '-'}) against the source date {sde}; "
              f"{len(dates) - len(other_dates)}/{len(dates)} pacman install dates are the source date; "
              f"keyring, sync databases, pacman log, ldconfig cache, account backups: {len(varying)} entries"
              + (f", e.g. {varying[:3]}" if varying else ""))
    print(f"      {len(names)} entries, {sum(v[3] for v in names.values()) / 1048576:.0f} MiB of file data, {len(pkgs)} packages")
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
