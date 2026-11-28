"""Bundles an iOS app or app extension from a Linux host (no rules_apple actions).

Mirrors what rules_apple's ios_application/ios_extension produce, step by step (the
comparison against an air-built bundle is in docs/LINUX_IOS.md):
  Info.plist   info_plist.py: merged inputs + the DT*/SDK keys Xcode writes
  assets       actool on the Mac (remote_actool.py), cached by input hash
  entitlements entitlements.py: the entitlements file or the profile's own
  bundle       bundle_tool.py: the .app tree and an unsigned .ipa
Signing is a separate step (src/scripts/deploy/linux-sign.py): it needs the private key.
"""

load("@linux_ios_sdk//:config.bzl", "XCODE")
load(":link.bzl", "linux_ios_binary")

LinuxIosBundleInfo = provider(
    doc = "An unsigned bundle tree.",
    fields = {"bundle": "the .app/.appex directory", "name": "its file name", "profile": "provisioning profile", "entitlements": "xcent file"},
)

LinuxIosResourceBundles = provider(
    doc = "Resource bundles (apple_resource_bundle targets) among the dependencies.",
    fields = {"bundles": "depset of structs(name, resources, infoplists)"},
)

def _bundles_aspect_impl(target, ctx):
    found = []
    transitive = []
    if ctx.rule.kind == "apple_resource_bundle":
        found.append(struct(
            name = ctx.rule.attr.bundle_name,
            resources = tuple([f for t in ctx.rule.attr.resources for f in t.files.to_list()]),
            infoplists = tuple([f for t in ctx.rule.attr.infoplists for f in t.files.to_list()]),
        ))
    for attr in ["deps", "data", "implementation_deps"]:
        for d in getattr(ctx.rule.attr, attr, []):
            if LinuxIosResourceBundles in d:
                transitive.append(d[LinuxIosResourceBundles].bundles)
    return [LinuxIosResourceBundles(bundles = depset(found, transitive = transitive))]

_bundles_aspect = aspect(
    implementation = _bundles_aspect_impl,
    attr_aspects = ["deps", "data", "implementation_deps"],
)

def _py(ctx, script, args, inputs, outputs, name, extra_exec = None):
    ctx.actions.run(
        executable = "/usr/bin/env",
        arguments = ["python3", "-I", script.path] + args,
        inputs = inputs + [script],
        outputs = outputs,
        mnemonic = name,
        progress_message = "%s %s" % (name, ctx.label),
        execution_requirements = extra_exec or {},
    )

def _bundle_impl(ctx):
    name = ctx.attr.bundle_name
    ext = ".app" if ctx.attr.product_type == "application" else ".appex"
    app = ctx.actions.declare_directory(ctx.label.name + "/" + name + ext)
    xcode_info = ctx.actions.declare_file(ctx.label.name + "_xcode-info.json")
    ctx.actions.write(xcode_info, json.encode(XCODE))

    copies = []
    inputs = []

    # Executable
    binary = ctx.file.binary
    copies.append({"src": binary.path, "dest": name})
    inputs.append(binary)

    # Assets (actool on the Mac): asset catalogs and the Icon Composer bundle.
    assets = [f for f in ctx.files.resources if ".xcassets/" in f.path or ".icon/" in f.path]
    other_resources = [f for f in ctx.files.resources if f not in assets]
    icon_names = {f.path.split(".icon/")[0].split("/")[-1]: True for f in assets if ".icon/" in f.path}
    partial = []
    if assets:
        assets_dir = ctx.actions.declare_directory(ctx.label.name + "_assets")
        partial_plist = ctx.actions.declare_file(ctx.label.name + "_assets-partial.plist")
        args = ["--out", assets_dir.path, "--partial-plist", partial_plist.path, "--min-os", ctx.attr.minimum_os_version]
        for fam in ctx.attr.families:
            args += ["--target-device", fam]
        if len(icon_names) > 1:
            fail("one app icon expected, found " + ", ".join(icon_names))
        if icon_names:
            args += ["--app-icon", icon_names.keys()[0]]
        _py(ctx, ctx.file._actool, args + [f.path for f in assets], assets, [assets_dir, partial_plist], "RemoteActool", {"no-sandbox": "1", "requires-network": "1", "no-remote": "1"})
        # The tree's files land at the bundle root (Assets.car, icon PNGs).
        copies.append({"src": assets_dir.path + "/.", "dest": "", "tree": True})
        inputs.append(assets_dir)
        partial = ["--partial", partial_plist.path]
        inputs.append(partial_plist)

    # Info.plist
    plist = ctx.actions.declare_file(ctx.label.name + "_Info.plist")
    plist_args = [
        "--out", plist.path,
        "--xcode-info", xcode_info.path,
        "--product-type", ctx.attr.product_type,
        "--min-os", ctx.attr.minimum_os_version,
        "--families", ",".join(ctx.attr.families),
        "--platform-keys",
    ] + partial
    for f in ctx.files.infoplists:
        plist_args += ["--merge", f.path]
    _py(ctx, ctx.file._info_plist, plist_args, ctx.files.infoplists + [xcode_info] + ([partial_plist] if partial else []), [plist], "InfoPlist")
    copies.append({"src": plist.path, "dest": "Info.plist"})
    inputs.append(plist)

    # Resources at the bundle root, by file name.
    for f in other_resources:
        copies.append({"src": f.path, "dest": f.basename})
        inputs.append(f)

    # Resource bundles from dependencies (KSCrash privacy manifests).
    seen = {}
    for dep in ctx.attr.bundle_deps:
        for b in dep[LinuxIosResourceBundles].bundles.to_list():
            if b.name in seen:
                continue
            seen[b.name] = True
            bplist = ctx.actions.declare_file("%s_%s_Info.plist" % (ctx.label.name, b.name))
            bargs = [
                "--out", bplist.path, "--xcode-info", xcode_info.path, "--product-type", "bundle",
                "--subst", "PRODUCT_NAME=" + b.name, "--subst", "BUNDLE_NAME=%s.bundle" % b.name,
                "--subst", "TARGET_NAME=" + b.name,
            ]
            for f in b.infoplists:
                bargs += ["--merge", f.path]
            _py(ctx, ctx.file._info_plist, bargs, list(b.infoplists) + [xcode_info], [bplist], "ResourceBundleInfoPlist")
            copies.append({"src": bplist.path, "dest": "%s.bundle/Info.plist" % b.name})
            inputs.append(bplist)
            for f in b.resources:
                copies.append({"src": f.path, "dest": "%s.bundle/%s" % (b.name, f.basename)})
                inputs.append(f)

    # PkgInfo and the provisioning profile.
    writes = []
    if ctx.attr.product_type == "application":
        writes.append({"dest": "PkgInfo", "text": "APPL????"})
    if ctx.file.provisioning_profile:
        copies.append({"src": ctx.file.provisioning_profile.path, "dest": "embedded.mobileprovision"})
        inputs.append(ctx.file.provisioning_profile)

    # Extensions
    for e in ctx.attr.extensions:
        info = e[LinuxIosBundleInfo]
        copies.append({"src": info.bundle.path, "dest": "PlugIns/" + info.name})
        inputs.append(info.bundle)

    # Entitlements (for the signing step)
    xcent = ctx.actions.declare_file(ctx.label.name + ".entitlements")
    ent_args = ["--profile", ctx.file.provisioning_profile.path, "--out", xcent.path, "--get-task-allow", ctx.attr.get_task_allow]
    ent_inputs = [ctx.file.provisioning_profile]
    if ctx.file.entitlements:
        ent_args += ["--entitlements", ctx.file.entitlements.path]
        ent_inputs.append(ctx.file.entitlements)
    _py(ctx, ctx.file._entitlements, ent_args, ent_inputs, [xcent], "Entitlements")

    # Expand tree copies ("dir/." means: its contents at dest) in the tool by listing them.
    manifest = ctx.actions.declare_file(ctx.label.name + "_manifest.json")
    ctx.actions.write(manifest, json.encode({"copy": copies, "write": writes}))
    outputs = [app]
    args = [manifest.path, app.path]
    ipa = None
    if ctx.attr.product_type == "application":
        ipa = ctx.actions.declare_file(ctx.label.name + "-unsigned.ipa")
        outputs.append(ipa)
        args += ["--ipa", ipa.path]
    _py(ctx, ctx.file._bundle_tool, args, inputs + [manifest], outputs, "LinuxIosBundle")

    ext_xcents = [e[LinuxIosBundleInfo].entitlements for e in ctx.attr.extensions]
    files = [app, xcent] + ext_xcents + ([ipa] if ipa else [])
    return [
        DefaultInfo(files = depset(files)),
        OutputGroupInfo(ipa = depset([ipa] if ipa else []), entitlements = depset([xcent])),
        LinuxIosBundleInfo(bundle = app, name = name + ext, profile = ctx.file.provisioning_profile, entitlements = xcent),
    ]

linux_ios_bundle = rule(
    implementation = _bundle_impl,
    attrs = {
        "binary": attr.label(allow_single_file = True, mandatory = True),
        "bundle_name": attr.string(mandatory = True),
        "bundle_id": attr.string(mandatory = True),
        "product_type": attr.string(values = ["application", "extension"], default = "application"),
        "minimum_os_version": attr.string(mandatory = True),
        "families": attr.string_list(default = ["iphone"]),
        "infoplists": attr.label_list(allow_files = True),
        "entitlements": attr.label(allow_single_file = True),
        "provisioning_profile": attr.label(allow_single_file = True, mandatory = True),
        "get_task_allow": attr.string(default = "false"),
        "resources": attr.label_list(allow_files = True),
        "extensions": attr.label_list(providers = [LinuxIosBundleInfo]),
        "bundle_deps": attr.label_list(aspects = [_bundles_aspect]),
        "_info_plist": attr.label(default = "//build_defs/linux_ios:info_plist.py", allow_single_file = True),
        "_entitlements": attr.label(default = "//build_defs/linux_ios:entitlements.py", allow_single_file = True),
        "_actool": attr.label(default = "//build_defs/linux_ios:remote_actool.py", allow_single_file = True),
        "_bundle_tool": attr.label(default = "//build_defs/linux_ios:bundle_tool.py", allow_single_file = True),
    },
)

def linux_ios_application(
        name,
        bundle_id,
        minimum_os_version,
        deps,
        infoplists,
        provisioning_profile,
        families = ["iphone"],
        entitlements = None,
        app_icons = [],
        resources = [],
        extensions = [],
        extension = False,
        **kwargs):
    """The Linux counterpart of ios_application / ios_extension (extension = True)."""
    linux_ios_binary(
        name = name + "_bin",
        deps = deps,
        minimum_os_version = minimum_os_version,
        extension = extension,
        **kwargs
    )
    linux_ios_bundle(
        name = name,
        binary = ":" + name + "_bin",
        bundle_name = name.removesuffix("_linux"),
        bundle_id = bundle_id,
        product_type = "extension" if extension else "application",
        minimum_os_version = minimum_os_version,
        families = families,
        infoplists = infoplists,
        entitlements = entitlements,
        provisioning_profile = provisioning_profile,
        resources = resources + app_icons,
        extensions = extensions,
        bundle_deps = deps,
        **kwargs
    )
