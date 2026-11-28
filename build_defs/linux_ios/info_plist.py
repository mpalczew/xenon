#!/usr/bin/env python3
"""Builds a bundle's Info.plist the way rules_apple's plisttool does, without a Mac.

Merges the input plists (an error if two disagree on a key), substitutes $(VAR) and
${VAR}, adds the platform keys Xcode writes (DT*, BuildMachineOSBuild, ...) from the
xcode-info.json that setup-linux-ios.sh copies from the Mac, and writes a binary plist.
"""
import argparse
import json
import plistlib
import re
import sys


def substitute(value, subs):
    if isinstance(value, str):
        def repl(m):
            name = m.group(1) or m.group(2)
            if name.endswith(":rfc1034identifier"):
                base = name.split(":")[0]
                return re.sub(r"[^A-Za-z0-9.]", "-", subs[base])
            return subs[name] if name in subs else m.group(0)
        return re.sub(r"\$\(([A-Za-z0-9_:]+)\)|\$\{([A-Za-z0-9_:]+)\}", repl, value)
    if isinstance(value, list):
        return [substitute(v, subs) for v in value]
    if isinstance(value, dict):
        return {k: substitute(v, subs) for k, v in value.items()}
    return value


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--out", required=True)
    p.add_argument("--xcode-info", required=True)
    p.add_argument("--product-type", choices=["application", "extension", "bundle"], required=True)
    p.add_argument("--min-os", default="")
    p.add_argument("--families", default="iphone")
    p.add_argument("--subst", action="append", default=[])
    p.add_argument("--merge", action="append", default=[])
    p.add_argument("--partial", action="append", default=[])
    p.add_argument("--platform-keys", action="store_true")
    a = p.parse_args()

    subs = dict(s.split("=", 1) for s in a.subst)
    merged = {}
    for path in a.merge:
        with open(path, "rb") as f:
            d = plistlib.load(f)
        for k, v in substitute(d, subs).items():
            if k in merged and merged[k] != v:
                sys.exit("%s: key %s conflicts between input plists" % (path, k))
            merged[k] = v
    for path in a.partial:  # actool's partial plist: icon and accent color keys
        with open(path, "rb") as f:
            for k, v in plistlib.load(f).items():
                merged.setdefault(k, v)

    if a.platform_keys:
        x = json.load(open(a.xcode_info))
        merged.update({
            "BuildMachineOSBuild": x["host_os_build"],
            "CFBundleSupportedPlatforms": ["iPhoneOS"],
            "DTCompiler": x["compiler"],
            "DTPlatformBuild": x["platform_build"],
            "DTPlatformName": "iphoneos",
            "DTPlatformVersion": x["sdk_version"],
            "DTSDKBuild": x["sdk_build"],
            "DTSDKName": "iphoneos" + x["sdk_version"],
            "DTXcode": x["xcode_dt"],
            "DTXcodeBuild": x["xcode_build"],
            "MinimumOSVersion": a.min_os,
            "UIDeviceFamily": [{"iphone": 1, "ipad": 2}[f] for f in a.families.split(",")],
        })
        merged["CFBundlePackageType"] = {"application": "APPL", "extension": "XPC!"}[a.product_type]
    with open(a.out, "wb") as f:
        plistlib.dump(merged, f, fmt=plistlib.FMT_BINARY, sort_keys=True)


main()
