"""xenon_ios_app: one declaration, two builds (rules_apple on macOS, linux_ios on Linux)."""

load("@rules_apple//apple:ios.bzl", "ios_application")
load("//build_defs/linux_ios:bundle.bzl", "linux_ios_application")

def xenon_ios_app(name, provisioning_profile = None, **kwargs):
    apple_kwargs = dict(kwargs)
    if provisioning_profile:
        apple_kwargs["provisioning_profile"] = select({
            "//build_defs:ios_device": provisioning_profile,
            "//conditions:default": None,
        })
    ios_application(
        name = name,
        target_compatible_with = select({
            "//build_defs:linux_ios": ["@platforms//:incompatible"],
            "//conditions:default": [],
        }),
        **apple_kwargs
    )
    linux_ios_application(
        name = name + "_linux",
        bundle_id = kwargs["bundle_id"],
        minimum_os_version = kwargs["minimum_os_version"],
        deps = kwargs["deps"],
        infoplists = kwargs["infoplists"],
        provisioning_profile = provisioning_profile,
        families = kwargs.get("families", ["iphone", "ipad"]),
        entitlements = kwargs.get("entitlements"),
        app_icons = kwargs.get("app_icons", []),
        resources = kwargs.get("resources", []),
        extensions = [],
        extension = False,
        target_compatible_with = select({
            "//build_defs:linux_ios": [],
            "//conditions:default": ["@platforms//:incompatible"],
        }),
    )
    native.alias(
        name = name + "_host",
        actual = select({
            "//build_defs:linux_ios": ":%s_linux" % name,
            "//conditions:default": ":" + name,
        }),
        visibility = kwargs.get("visibility"),
    )
