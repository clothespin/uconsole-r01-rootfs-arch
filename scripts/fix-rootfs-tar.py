#!/usr/bin/env python3
"""Make the builder's export a root filesystem that belongs to no build machine.

    fix-rootfs-tar.py IN.tar --hostname NAME > OUT.tar

The tar that `docker buildx build --output type=tar` writes is the final filesystem, with three
kinds of residue from the build:

  - /etc/resolv.conf, /etc/hosts and /etc/hostname are whatever the builder mounted over them
    while the provisioning step ran, or empty stand-ins for those mounts;
  - whatever the step left under /proc, /sys, /dev, /run and /tmp;
  - /.dockerenv and, if the step died half way, /provision.

This filter copies every other entry through untouched (ownership, modes, links, extended
attributes in their pax headers) and writes the three files the way an installed system has them:
resolv.conf as the link systemd-resolved expects, the host name, and a hosts file for it.
"""
import argparse
import io
import sys
import tarfile
import time

EMPTY_DIRS = ("proc", "sys", "dev", "run", "tmp")
DROP = (".dockerenv", "provision")
REWRITE = ("etc/resolv.conf", "etc/hosts", "etc/hostname")


def norm(name):
    while name.startswith("./"):
        name = name[2:]
    return name.rstrip("/")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("tar")
    ap.add_argument("--hostname", required=True)
    a = ap.parse_args()
    now = int(time.time())
    dropped = kept = 0
    seen_dirs = set()
    with tarfile.open(a.tar, "r|") as src, tarfile.open(fileobj=sys.stdout.buffer, mode="w|", format=tarfile.PAX_FORMAT) as dst:
        for m in src:
            name = norm(m.name)
            top = name.split("/", 1)[0]
            if name in REWRITE or top in DROP or (top in EMPTY_DIRS and name != top):
                dropped += 1
                continue
            if m.isdir():
                seen_dirs.add(name)
            dst.addfile(m, src.extractfile(m) if m.isreg() else None)
            kept += 1

        def add(name, data=None, link=None, mode=0o644, kind=None):
            ti = tarfile.TarInfo(name)
            ti.mtime, ti.uid, ti.gid, ti.uname, ti.gname = now, 0, 0, "root", "root"
            if kind == "dir":
                ti.type, ti.mode = tarfile.DIRTYPE, mode
                dst.addfile(ti)
            elif link is not None:
                ti.type, ti.linkname, ti.mode = tarfile.SYMTYPE, link, 0o777
                dst.addfile(ti)
            else:
                ti.size, ti.mode = len(data), mode
                dst.addfile(ti, io.BytesIO(data))

        for d, mode in (("proc", 0o555), ("sys", 0o555), ("dev", 0o755), ("run", 0o755), ("tmp", 0o1777)):
            if d not in seen_dirs:
                add(d, kind="dir", mode=mode)
        host = a.hostname
        add("etc/resolv.conf", link="../run/systemd/resolve/stub-resolv.conf")
        add("etc/hostname", (host + "\n").encode())
        add("etc/hosts", (f"127.0.0.1 localhost\n::1       localhost\n127.0.1.1 {host}.localdomain {host}\n").encode())
    print(f"fix-rootfs-tar: {kept} entries kept, {dropped} dropped or rewritten, 3 written", file=sys.stderr)


if __name__ == "__main__":
    main()
