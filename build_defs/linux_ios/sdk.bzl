"""Repository rule: finds the Linux iOS toolchain set up by src/scripts/dev/setup-linux-ios.sh.

Nothing here is user-specific. The root is $IRONTREND_IOS_HOME (default ~/.cache/ios-sdk);
see docs/LINUX_IOS.md for the layout. On a Mac, or a machine without the setup, the
repository still resolves (to an unavailable stub), so loading the build files never fails.
"""

def _impl(rctx):
    home = rctx.getenv("IRONTREND_IOS_HOME") or (rctx.getenv("HOME") + "/.cache/ios-sdk")
    swift = home + "/swift"
    ok = rctx.path(swift + "/usr/bin/swiftc").exists and rctx.path(home + "/sdk").exists
    plugin = rctx.path(Label("//build_defs/linux_ios:remote-plugin-server"))
    sw = rctx.path(swift + "/usr/bin")
    llvm = {}
    for n in ["llvm-libtool-darwin", "llvm-strip", "dsymutil", "llvm-otool", "llvm-lipo", "ld64.lld"]:
        for cand in [n + "-22", n]:
            p = rctx.which(cand)
            if p:
                llvm[n] = str(p)
                break
    stamp = rctx.read(home + "/setup.stamp").strip() if rctx.path(home + "/setup.stamp").exists else ""
    xcode = {}
    if rctx.path(home + "/xcode-info.json").exists:
        xcode = json.decode(rctx.read(home + "/xcode-info.json"))
    swift_root = str(rctx.path(swift).realpath) + "/usr" if ok else ""
    rctx.file("config.bzl", "\n".join([
        "AVAILABLE = %s" % ok,
        "HOME = %r" % home,
        "LLVM = %r" % llvm,
        "XCODE = %r" % xcode,
        "STAMP = %r" % stamp,
        "CLANG = %r" % (swift_root + "/bin/clang"),
        "LINK_SDK = %r" % (home + "/link-sdk"),
        "RESOURCE_DIR = %r" % (home + "/swift-resource"),
        "CLANG_RT = %r" % (home + "/clang-rt/libclang_rt.ios.a"),
        "",
    ]))
    if not ok:
        rctx.file("BUILD.bazel", "# Linux iOS toolchain not set up under %s\n" % home)
        return
    sdk = str(rctx.path(home + "/sdk").realpath)
    link_sdk = str(rctx.path(home + "/link-sdk").realpath)
    resource = home + "/swift-resource"
    rctx.template("BUILD.bazel", rctx.attr._build, {
        "%HOME%": home,
        "%SWIFT_ROOT%": str(rctx.path(swift).realpath) + "/usr",
        "%SDK%": sdk,
        "%LINK_SDK%": link_sdk,
        "%RESOURCE%": resource,
        "%MACRO_STUBS%": home + "/macro-stubs",
        "%PLUGIN%": str(plugin),
        "%CLANG%": str(sw) + "/clang",
        "%CLANG_RESOURCE%": str(rctx.path(swift).realpath) + "/usr/lib/clang",
        "%LIBTOOL%": llvm.get("llvm-libtool-darwin", "/usr/bin/false"),
        "%STRIP%": llvm.get("llvm-strip", "/usr/bin/false"),
    })

linux_ios_sdk = repository_rule(
    implementation = _impl,
    environ = ["HOME", "IRONTREND_IOS_HOME", "PATH"],
    local = True,
    attrs = {"_build": attr.label(default = "//build_defs/linux_ios:sdk.BUILD.tpl")},
)
