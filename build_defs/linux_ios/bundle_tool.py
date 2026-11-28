#!/usr/bin/env python3
"""Lays out an unsigned .app (or .appex) from a JSON manifest, and zips it into an .ipa.

Manifest: {"copy": [{"src": path, "dest": "relative/path"}], "write": [{"dest": ..., "text": ...}]}.
A src that is a directory is copied as a tree. Executable bits and timestamps are fixed
(0755 files, 1980-01-01), as Bazel's own bundler does, so the output is reproducible.
usage: bundle_tool.py MANIFEST.json APP_DIR [--ipa FILE]
"""
import json
import os
import shutil
import sys
import zipfile

EPOCH = (1980, 1, 1, 0, 0, 0)


def main():
    manifest = json.load(open(sys.argv[1]))
    app = sys.argv[2]
    ipa = sys.argv[sys.argv.index("--ipa") + 1] if "--ipa" in sys.argv else None
    if os.path.exists(app):
        shutil.rmtree(app)
    os.makedirs(app)
    for c in manifest["copy"]:
        dest = os.path.join(app, c["dest"])
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        if c["src"].endswith("/."):  # the contents of a directory, into dest
            shutil.copytree(c["src"][:-2], os.path.join(app, c["dest"]), symlinks=False, dirs_exist_ok=True)
        elif os.path.isdir(c["src"]):
            shutil.copytree(c["src"], dest, symlinks=False)
        else:
            shutil.copyfile(c["src"], dest)
    for w in manifest.get("write", []):
        dest = os.path.join(app, w["dest"])
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        with open(dest, "w") as f:
            f.write(w["text"])
    for dirpath, dirs, files in os.walk(app):
        for n in dirs + files:
            p = os.path.join(dirpath, n)
            os.chmod(p, 0o755)
            os.utime(p, (315532800, 315532800))
    if ipa:
        with zipfile.ZipFile(ipa, "w", zipfile.ZIP_DEFLATED) as z:
            for dirpath, dirs, files in os.walk(app):
                dirs.sort()
                rel = os.path.relpath(dirpath, os.path.dirname(app))
                for n in sorted(files):
                    info = zipfile.ZipInfo("Payload/%s/%s" % (rel, n), EPOCH)
                    info.external_attr = 0o100755 << 16
                    info.compress_type = zipfile.ZIP_DEFLATED
                    with open(os.path.join(dirpath, n), "rb") as f:
                        z.writestr(info, f.read())


main()
