#!/usr/bin/env python3
import argparse
import plistlib
import re
import sys

FROM_PROFILE = ("com.apple.developer.team-identifier", "beta-reports-active")


def profile_plist(path):
    raw = open(path, "rb").read()
    m = re.search(rb"<\?xml.*?</plist>", raw, re.S)
    if not m:
        sys.exit("%s: no plist inside the provisioning profile" % path)
    return plistlib.loads(m.group(0))


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--profile", required=True)
    p.add_argument("--entitlements")
    p.add_argument("--out", required=True)
    p.add_argument("--get-task-allow", default="false")
    a = p.parse_args()
    prof = profile_plist(a.profile)
    granted = prof["Entitlements"]
    if a.entitlements:
        ents = plistlib.load(open(a.entitlements, "rb"))
        missing = [k for k in ents if k not in granted and k != "get-task-allow"]
        if missing:
            sys.exit("entitlements not in the provisioning profile: " + ", ".join(missing))
        for key in FROM_PROFILE:
            if key in granted and key not in ents:
                ents[key] = granted[key]
    else:
        ents = dict(granted)
    ents["get-task-allow"] = a.get_task_allow == "true"
    with open(a.out, "wb") as f:
        plistlib.dump(ents, f, fmt=plistlib.FMT_XML, sort_keys=True)


main()
