"""Make a link-only copy of the iOS SDK whose .tbd stubs lld can read.

The iOS 27 SDK lists arm64e and arm64e.x1 (unknown to lld) and mostly no arm64.
Apple's ld64 links arm64 against arm64e stubs; lld does not, so relabel arm64e.x1 as arm64.
Usage: python3 -I make-link-sdk.py SRC_SDK DST_SDK  (non-.tbd files are hardlinked)
"""
import os, re, shutil, sys
src, dst = sys.argv[1:3]

def fix(t):  # one YAML document of a (possibly multi-document) tbd
    if "arm64-ios" in t:
        t = re.sub(r",\s*arm64e\.x1-ios", "", t)
        return re.sub(r"\n\s*- target:\s+arm64e\.x1-ios\n\s+value:[^\n]*", "", t)
    return t.replace("arm64e.x1-ios", "arm64-ios")

for root, _dirs, files in os.walk(src):
    rel = os.path.relpath(root, src)
    os.makedirs(os.path.join(dst, rel), exist_ok=True)
    for f in files:
        s, d = os.path.join(root, f), os.path.join(dst, rel, f)
        if os.path.lexists(d):
            os.remove(d)
        if os.path.islink(s):
            os.symlink(os.readlink(s), d)
        elif f.endswith(".tbd"):
            docs = re.split(r"(?=^--- !tapi-tbd)", open(s, encoding="utf-8").read(), flags=re.M)
            open(d, "w", encoding="utf-8").write("".join(map(fix, docs)))
        else:
            os.link(s, d)

# ld64 binds a symbol to the library the app links (SwiftUI), even when SwiftUI re-exports it
# from SwiftUICore; lld binds to the defining library. A direct SwiftUICore dependency is not
# allowed for apps, so fold SwiftUICore's exports into SwiftUI's stub and drop the re-export.
FLATTEN = {"System/Library/Frameworks/SwiftUI.framework/SwiftUI.tbd":
           "System/Library/Frameworks/SwiftUICore.framework/SwiftUICore.tbd"}
for target, inner in FLATTEN.items():
    t = open(os.path.join(dst, target), encoding="utf-8").read()
    i = open(os.path.join(dst, inner), encoding="utf-8").read()
    ex = i[i.index("\nexports:\n") + len("\nexports:\n"):]
    ex = re.split(r"\n(?=\S)", ex)[0].rstrip("\n") + "\n"
    t = re.sub(r"\s*'/System/Library/Frameworks/SwiftUICore\.framework/SwiftUICore',?", "", t, count=1)
    t = t.replace("\nexports:\n", "\nexports:\n" + ex, 1)
    os.remove(os.path.join(dst, target))
    open(os.path.join(dst, target), "w", encoding="utf-8").write(t)
    # Swift objects autolink -framework SwiftUICore; ld64 ignores it for a client that is not
    # allowed to link it. Without the stub lld skips it as well.
    shutil.rmtree(os.path.dirname(os.path.join(dst, inner)))
