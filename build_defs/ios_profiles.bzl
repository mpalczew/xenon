def _ios_profiles_impl(repo_ctx):
    home = repo_ctx.os.environ["HOME"]
    signing = repo_ctx.os.environ.get("XENON_SIGNING_DIR", home + "/.xenon-signing")
    profile_env = repo_ctx.os.environ.get("XENON_PROVISIONING_PROFILE", "")
    candidates = [c for c in [profile_env, signing + "/profile.mobileprovision"] if c]
    found = [c for c in candidates if repo_ctx.path(c).exists]
    if found:
        repo_ctx.symlink(found[0], "xenon.mobileprovision")
        has_profile = True
    else:
        # Simulator builds do not need a provisioning profile; device/linux_ios builds check this file.
        repo_ctx.file("xenon.mobileprovision", "")
        has_profile = False
    repo_ctx.file("BUILD.bazel", "\n".join([
        'exports_files(["xenon.mobileprovision"])',
        "",
    ]))
    repo_ctx.file("config.bzl", "HAS_PROFILE = %s\n" % has_profile)

ios_profiles = repository_rule(
    implementation = _ios_profiles_impl,
    environ = ["HOME", "XENON_SIGNING_DIR", "XENON_PROVISIONING_PROFILE"],
    local = True,
)
