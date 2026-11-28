"""A C/C++/Objective-C toolchain for iOS, run from a Linux host (clang + the iOS SDK).

objc_library (KSCrash) needs a cc toolchain that enables the `objc-compile` action; the
Apple toolchain from apple_support needs Xcode, so this one is a small clang config.
Linking is done by link_ios.bzl, not by this toolchain; the link actions are declared only so
rules_cc is satisfied.
"""

load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/toolchains:cc_toolchain_config_info.bzl", "CcToolchainConfigInfo")
load(
    "@rules_cc//cc:cc_toolchain_config_lib.bzl",
    "action_config",
    "feature",
    "flag_group",
    "flag_set",
    "tool",
    "tool_path",
    "variable_with_value",
)

_C_COMPILE = [ACTION_NAMES.c_compile, ACTION_NAMES.objc_compile]
_CXX_COMPILE = [ACTION_NAMES.cpp_compile, ACTION_NAMES.objcpp_compile, ACTION_NAMES.cpp_header_parsing, ACTION_NAMES.cpp_module_compile, ACTION_NAMES.cpp_module_codegen]
_ASM = [ACTION_NAMES.assemble, ACTION_NAMES.preprocess_assemble]
_ALL_COMPILE = _C_COMPILE + _CXX_COMPILE + _ASM
_LINK = [ACTION_NAMES.cpp_link_executable, ACTION_NAMES.cpp_link_dynamic_library, ACTION_NAMES.cpp_link_nodeps_dynamic_library]

def _impl(ctx):
    clang = ctx.attr.clang
    target = "arm64-apple-ios" + ctx.attr.min_os
    tools = [tool(path = clang)]
    configs = [
        action_config(action_name = a, enabled = True, tools = tools)
        for a in _ALL_COMPILE
    ] + [
        action_config(action_name = a, enabled = True, tools = [tool(path = ctx.attr.ld_wrapper)])
        for a in _LINK
    ] + [
        action_config(
            action_name = ACTION_NAMES.cpp_link_static_library,
            enabled = True,
            tools = [tool(path = ctx.attr.ar)],
            flag_sets = [flag_set(flag_groups = [
                flag_group(flags = ["-static", "-o", "%{output_execpath}"]),
                flag_group(
                    iterate_over = "libraries_to_link",
                    flag_groups = [
                        flag_group(
                            iterate_over = "libraries_to_link.object_files",
                            flags = ["%{libraries_to_link.object_files}"],
                            expand_if_equal = variable_with_value(name = "libraries_to_link.type", value = "object_file_group"),
                        ),
                        flag_group(
                            flags = ["%{libraries_to_link.name}"],
                            expand_if_equal = variable_with_value(name = "libraries_to_link.type", value = "object_file"),
                        ),
                    ],
                    expand_if_available = "libraries_to_link",
                ),
            ])],
        ),
        action_config(action_name = ACTION_NAMES.strip, enabled = True, tools = [tool(path = ctx.attr.strip)]),
    ]

    default_compile = feature(
        name = "default_compile_flags",
        enabled = True,
        flag_sets = [
            flag_set(
                actions = _ALL_COMPILE,
                flag_groups = [flag_group(flags = [
                    "-target",
                    target,
                    "-isysroot",
                    ctx.attr.sdk,
                    "-Wno-builtin-macro-redefined",
                    "-D__DATE__=\"redacted\"",
                    "-D__TIMESTAMP__=\"redacted\"",
                    "-D__TIME__=\"redacted\"",
                ])],
            ),
            flag_set(
                actions = [ACTION_NAMES.objc_compile, ACTION_NAMES.objcpp_compile],
                flag_groups = [flag_group(flags = ["-fobjc-arc"])],
            ),
            flag_set(
                actions = _CXX_COMPILE,
                flag_groups = [flag_group(flags = ["-std=c++17", "-stdlib=libc++"])],
            ),
        ],
    )
    dependency_file = feature(
        name = "dependency_file",
        enabled = True,
        flag_sets = [flag_set(
            actions = _ALL_COMPILE,
            flag_groups = [flag_group(
                flags = ["-MD", "-MF", "%{dependency_file}"],
                expand_if_available = "dependency_file",
            )],
        )],
    )
    output_file = feature(
        name = "output_flags",
        enabled = True,
        flag_sets = [flag_set(
            actions = _ALL_COMPILE,
            flag_groups = [
                flag_group(flags = ["-c", "%{source_file}"], expand_if_available = "source_file"),
                flag_group(flags = ["-o", "%{output_file}"], expand_if_available = "output_file"),
            ],
        )],
    )
    includes = feature(
        name = "include_paths",
        enabled = True,
        flag_sets = [flag_set(
            actions = _ALL_COMPILE,
            flag_groups = [
                flag_group(flags = ["-iquote", "%{quote_include_paths}"], iterate_over = "quote_include_paths"),
                flag_group(flags = ["-I", "%{include_paths}"], iterate_over = "include_paths"),
                flag_group(flags = ["-isystem", "%{system_include_paths}"], iterate_over = "system_include_paths"),
            ],
        )],
    )
    defines = feature(
        name = "preprocessor_defines",
        enabled = True,
        flag_sets = [flag_set(
            actions = _ALL_COMPILE,
            flag_groups = [flag_group(flags = ["-D%{preprocessor_defines}"], iterate_over = "preprocessor_defines")],
        )],
    )
    user_compile = feature(
        name = "user_compile_flags",
        enabled = True,
        flag_sets = [flag_set(
            actions = _ALL_COMPILE,
            flag_groups = [flag_group(flags = ["%{user_compile_flags}"], iterate_over = "user_compile_flags", expand_if_available = "user_compile_flags")],
        )],
    )
    sysroot = feature(name = "sysroot", enabled = True)
    opt = feature(
        name = "opt",
        flag_sets = [flag_set(actions = _ALL_COMPILE, flag_groups = [flag_group(flags = ["-O2", "-DNDEBUG"])])],
    )
    dbg = feature(
        name = "dbg",
        flag_sets = [flag_set(actions = _ALL_COMPILE, flag_groups = [flag_group(flags = ["-g", "-O0"])])],
    )
    # rules_cc/apple_support names these; objc_library only needs them to exist.
    names = [
        "supports_dynamic_linker",
        "supports_pic",
        "no_legacy_features",
        "objc_arc",
        "no_objc_arc",
        "apple_env",
        "archive_param_file",
        "compiler_param_file",
        "link_libcpp",
    ]
    simple = [feature(name = n, enabled = n in ["supports_pic", "archive_param_file", "compiler_param_file"]) for n in names]

    return cc_common.create_cc_toolchain_config_info(
        ctx = ctx,
        toolchain_identifier = "linux-ios-" + ctx.attr.min_os,
        host_system_name = "x86_64-linux",
        target_system_name = target,
        target_cpu = "ios_arm64",
        target_libc = "ios",
        compiler = "clang",
        abi_version = "darwin_arm64",
        abi_libc_version = "darwin_arm64",
        features = [default_compile, dependency_file, output_file, includes, defines, user_compile, sysroot, opt, dbg] + simple,
        action_configs = configs,
        cxx_builtin_include_directories = [
            ctx.attr.sdk,
            ctx.attr.clang_resource,
        ],
        builtin_sysroot = ctx.attr.sdk,
        tool_paths = [
            tool_path(name = "gcc", path = clang),
            tool_path(name = "ld", path = ctx.attr.ld_wrapper),
            tool_path(name = "ar", path = ctx.attr.ar),
            tool_path(name = "cpp", path = clang),
            tool_path(name = "gcov", path = "/bin/false"),
            tool_path(name = "nm", path = "/bin/false"),
            tool_path(name = "objdump", path = "/bin/false"),
            tool_path(name = "strip", path = ctx.attr.strip),
        ],
    )

linux_ios_cc_toolchain_config = rule(
    implementation = _impl,
    attrs = {
        "min_os": attr.string(mandatory = True),
        "clang": attr.string(mandatory = True),
        "ar": attr.string(mandatory = True),
        "strip": attr.string(mandatory = True),
        "ld_wrapper": attr.string(mandatory = True),
        "sdk": attr.string(mandatory = True),
        "clang_resource": attr.string(mandatory = True),
    },
    provides = [CcToolchainConfigInfo],
)
