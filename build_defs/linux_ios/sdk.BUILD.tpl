load("@rules_cc//cc:defs.bzl", "cc_toolchain")
load("@rules_swift//swift/toolchains:swift_toolchain.bzl", "swift_toolchain")
load("@xenon//build_defs/linux_ios:cc_toolchain_config.bzl", "linux_ios_cc_toolchain_config")

package(default_visibility = ["//visibility:public"])

# Swift packages build for their own minimum iOS (spm_minimum_os_target moves
# --ios_minimum_os), the app for 26.0. The target triple follows it, as it does on a Mac:
# deprecations such as Text's `+` (iOS 26.0) must not fire for a package built for 17.0.
_MIN_OS = ["12.0", "13.0", "14.0", "15.0", "16.0", "17.0", "18.0"]

[config_setting(
    name = "min_os_" + v.replace(".", "_"),
    values = {"ios_minimum_os": v},
) for v in _MIN_OS]

MIN_OS = select(
    {":min_os_" + v.replace(".", "_"): v for v in _MIN_OS} |
    {"//conditions:default": "26.0"},
)

linux_ios_cc_toolchain_config(
    name = "cc_config",
    min_os = MIN_OS,
    clang = "%CLANG%",
    ar = "%LIBTOOL%",
    strip = "%STRIP%",
    ld_wrapper = "%CLANG%",
    sdk = "%SDK%",
    clang_resource = "%CLANG_RESOURCE%",
)

filegroup(name = "no_files")

cc_toolchain(
    name = "cc_ios_arm64",
    all_files = ":no_files",
    compiler_files = ":no_files",
    dwp_files = ":no_files",
    linker_files = ":no_files",
    objcopy_files = ":no_files",
    strip_files = ":no_files",
    as_files = ":no_files",
    ar_files = ":no_files",
    toolchain_config = ":cc_config",
    toolchain_identifier = "linux-ios",
)

toolchain(
    name = "cc_ios_arm64_toolchain",
    exec_compatible_with = ["@platforms//os:linux", "@platforms//cpu:x86_64"],
    target_compatible_with = ["@platforms//os:ios", "@platforms//cpu:arm64"],
    toolchain = ":cc_ios_arm64",
    toolchain_type = "@bazel_tools//tools/cpp:toolchain_type",
)

swift_toolchain(
    name = "swift_ios_arm64",
    arch = "arm64",
    os = "ios",
    root = "%SWIFT_ROOT%",
    version_file = "@xenon//build_defs/linux_ios:swift_version.txt",
    features = [
        # The generic toolchain does not know the compiler's age; it is 6.4.
        "swift._supports_upcoming_features",
        "swift._supports_v6",
    ],
    copts = [
        "-sdk", "%SDK%",
        # Darwin-style resource dir: the Linux toolchain's own lib/swift has Linux
        # headers (os/, dispatch/, Block/) that shadow the SDK's.
        "-resource-dir", "%RESOURCE%",
        # The Linux-built compiler does not add the SDK's SwiftShims module map; -Isystem
        # (not -I) so its header warnings do not trip -warnings-as-errors.
        "-Isystem", "%RESOURCE%/shims",
        # On by default only in Apple's compiler; SwiftUI + AuthenticationServices needs it.
        "-Xfrontend", "-enable-cross-import-overlays",
        # Closed-source macro plugins (SwiftUI @State/@Entry, SwiftData @Model, Apple's
        # FoundationMacros) are macOS dylibs: expand them on the Mac over ssh.
        "-external-plugin-path", "%MACRO_STUBS%#%PLUGIN%",
    ],
    exec_compatible_with = ["@platforms//os:linux", "@platforms//cpu:x86_64"],
)

toolchain(
    name = "swift_ios_arm64_toolchain",
    exec_compatible_with = ["@platforms//os:linux", "@platforms//cpu:x86_64"],
    target_compatible_with = ["@platforms//os:ios", "@platforms//cpu:arm64"],
    toolchain = ":swift_ios_arm64",
    toolchain_type = "@rules_swift//toolchains:toolchain_type",
)
