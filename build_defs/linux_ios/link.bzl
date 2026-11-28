"""Links an iOS arm64 executable from a Linux host (clang driver + ld64.lld).

Mirrors the flags rules_apple's link passes on a Mac (see docs/LINUX_IOS.md for the
comparison): every static library -force_loaded, -ObjC, the Swift runtime from /usr/lib/swift,
-dead_strip, and extension entry flags for app extensions.
"""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@linux_ios_sdk//:config.bzl", "CLANG", "CLANG_RT", "LINK_SDK", "LLVM", "RESOURCE_DIR", "STAMP", "XCODE")

def _impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name)
    inputs = []
    args = ctx.actions.args()
    args.add("-target", "arm64-apple-ios" + ctx.attr.minimum_os_version)
    args.add("-fuse-ld=lld")
    args.add("--ld-path=" + LLVM["ld64.lld"])
    args.add("--sysroot", LINK_SDK)
    args.add("-isysroot", LINK_SDK)
    args.add("-o", out)
    args.add("-ObjC")
    args.add("-Wl,-objc_abi_version,2")
    args.add_all(["-L", RESOURCE_DIR + "/iphoneos", "-L", LINK_SDK + "/usr/lib/swift"])
    args.add_all(["-F", LINK_SDK + "/System/Library/Frameworks"])
    args.add_all(["-F", LINK_SDK + "/System/Library/SubFrameworks"])
    args.add_all(["-F", LINK_SDK + "/System/Cryptexes/OS/System/Library/Frameworks"])
    args.add("-Wl,-platform_version,ios,%s,%s" % (ctx.attr.minimum_os_version, XCODE.get("sdk_version", "27.2")))
    args.add("-Wl,-rpath,/usr/lib/swift")
    args.add("-Wl,-rpath,@executable_path/Frameworks")
    if ctx.attr.extension:
        args.add("-Wl,-rpath,@executable_path/../../Frameworks")
        args.add("-fapplication-extension")
        args.add_all(["-e", "_NSExtensionMain"])
    args.add("-fobjc-link-runtime")
    args.add("-dead_strip")
    args.add("-headerpad_max_install_names")
    args.add("-Wl,-no_warn_duplicate_libraries")
    args.add("-Wl,-reproducible")

    libs = []
    flags = []
    seen = {}
    linker_inputs = []
    for dep in ctx.attr.deps:
        linker_inputs.append(dep[CcInfo].linking_context.linker_inputs)
    # The generic swift_toolchain adds ELF link flags (swiftrt.o, -lstdc++, -static-libgcc,
    # an rpath into the Linux toolchain); none apply to a Mach-O link.
    elf_flags = ["-LNone", "-pie", "-lm", "-lstdc++", "-lrt", "-ldl", "-static-libgcc"]
    for li in depset(transitive = linker_inputs, order = "topological").to_list():
        for lib in li.libraries:
            f = lib.pic_static_library or lib.static_library
            if f and f.path not in seen:
                seen[f.path] = True
                libs.append(f)
        pending = None
        for flag in li.user_link_flags:
            if pending:  # the operand of -framework and friends
                pair = pending + " " + flag
                pending = None
                if pair not in seen:
                    seen[pair] = True
                    flags.extend(pair.split(" "))
                continue
            if flag in ["-framework", "-weak_framework", "-weak-framework"]:
                pending = flag
                continue
            if flag in elf_flags or "/usr/lib/swift/ios" in flag or flag.endswith("swiftrt.o"):
                continue
            if flag not in seen:
                seen[flag] = True
                flags.append(flag)
    for f in libs:
        args.add("-Wl,-force_load," + f.path)
        inputs.append(f)
    # Framework / library flags from objc_library sdk_frameworks and Swift autolink.
    args.add_all(flags)
    args.add("-lc++")
    args.add(CLANG_RT)
    ctx.actions.run(
        executable = CLANG,
        arguments = [args],
        inputs = inputs,
        outputs = [out],
        mnemonic = "LinuxIosLink",
        progress_message = "Linking %s for iOS" % ctx.label.name,
        use_default_shell_env = False,
        env = {"IOS_SETUP_STAMP": STAMP},
        execution_requirements = {"no-sandbox": "1"},
    )
    return [DefaultInfo(files = depset([out])), OutputGroupInfo(binary = depset([out]))]

linux_ios_binary = rule(
    implementation = _impl,
    attrs = {
        "deps": attr.label_list(providers = [CcInfo]),
        "minimum_os_version": attr.string(default = "26.0"),
        "extension": attr.bool(default = False),
    },
)
