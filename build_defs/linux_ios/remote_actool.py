#!/usr/bin/env python3
"""Compiles asset catalogs and the Icon Composer .icon with actool on the Mac.

actool exists only in Xcode, so this is the one remote step of the Linux iOS build. The
inputs are copied to a directory named by their hash on the Mac and compiled there once
(a second run of the same inputs reuses the result); Bazel also caches this action by its
input hashes, so an unchanged catalog never reaches the Mac again.

usage: remote_actool.py --out DIR --partial-plist FILE --min-os 26.0 --app-icon NAME
       [--host air] -- INPUT_FILE...   (files inside *.xcassets / *.icon directories)
"""
import argparse
import hashlib
import os
import shutil
import subprocess
import tempfile

SSH = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]
CACHE = "Library/Caches/xenon-actool"


def catalog_roots(files):
    roots = {}
    for f in files:
        parts = f.split("/")
        for i, part in enumerate(parts):
            if part.endswith((".xcassets", ".icon")):
                roots["/".join(parts[: i + 1])] = True
                break
    return list(roots)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--out", required=True)
    p.add_argument("--partial-plist", required=True)
    p.add_argument("--min-os", required=True)
    p.add_argument("--app-icon", default="")
    p.add_argument("--target-device", action="append", default=[])
    p.add_argument("--host", default=os.environ.get("IOS_REMOTE_HOST", "air"))
    p.add_argument("files", nargs="+")
    a = p.parse_args()
    devices = a.target_device or ["iphone"]

    roots = catalog_roots(a.files)
    # .icon first, as rules_apple orders them.
    roots.sort(key=lambda r: (not r.endswith(".icon"), r))
    stage = tempfile.mkdtemp(prefix="actool-in-")
    h = hashlib.sha256()
    h.update(repr((a.min_os, a.app_icon, devices)).encode())
    for r in roots:
        dest = os.path.join(stage, os.path.basename(r))
        shutil.copytree(r, dest, symlinks=False)
        for dirpath, dirs, fs in sorted(os.walk(dest)):
            dirs.sort()
            for fn in sorted(fs):
                fp = os.path.join(dirpath, fn)
                h.update(os.path.relpath(fp, stage).encode())
                h.update(open(fp, "rb").read())
    key = h.hexdigest()[:24]
    remote = "%s/%s" % (CACHE, key)
    names = [os.path.basename(r) for r in roots]
    actool = [
        "xcrun", "actool", "--compile", "out", "--errors", "--warnings", "--notices",
        "--output-format", "human-readable-text", "--platform", "iphoneos",
        "--minimum-deployment-target", a.min_os, "--compress-pngs",
    ]
    if a.app_icon:
        actool += ["--app-icon", a.app_icon]
    for dev in devices:
        actool += ["--target-device", dev]
    actool += ["--output-partial-info-plist", "partial.plist"] + ["in/" + n for n in names]
    script = (
        "set -e; mkdir -p %s; cd %s; "
        "if [ ! -f done ]; then rm -rf in out; mkdir in out; fi" % (remote, remote)
    )
    subprocess.run(SSH + [a.host, script], check=True)
    subprocess.run(
        ["rsync", "-a", "--delete", "-e", " ".join(SSH), stage + "/", "%s:%s/in/" % (a.host, remote)],
        check=True,
    )
    run = "cd %s && { [ -f done ] || { %s > actool.log 2>&1 || { cat actool.log; exit 1; }; touch done; }; }" % (
        remote, " ".join(shlex_quote(x) for x in actool))
    subprocess.run(SSH + [a.host, run], check=True)
    os.makedirs(a.out, exist_ok=True)
    subprocess.run(["rsync", "-a", "-e", " ".join(SSH), "%s:%s/out/" % (a.host, remote), a.out + "/"], check=True)
    subprocess.run(["rsync", "-a", "-e", " ".join(SSH), "%s:%s/partial.plist" % (a.host, remote), a.partial_plist], check=True)
    shutil.rmtree(stage)


def shlex_quote(s):
    import shlex
    return shlex.quote(s)


main()
