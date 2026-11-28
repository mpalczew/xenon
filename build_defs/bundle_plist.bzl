def _bundle_plist_impl(ctx):
    substitutions = {
        "DEVELOPMENT_LANGUAGE": "en",
        "EXECUTABLE_NAME": ctx.attr.bundle_name,
        "PRODUCT_NAME": ctx.attr.bundle_name,
        "PRODUCT_BUNDLE_IDENTIFIER": ctx.attr.bundle_id,
        "PRODUCT_BUNDLE_PACKAGE_TYPE": "APPL",
        "MARKETING_VERSION": ctx.attr.marketing_version,
        "CURRENT_PROJECT_VERSION": ctx.var.get("build_number", "1"),
    }
    output = ctx.actions.declare_file(ctx.label.name + ".plist")
    ctx.actions.expand_template(
        template = ctx.file.src,
        output = output,
        substitutions = {"$(%s)" % key: value for key, value in substitutions.items()},
    )
    return [DefaultInfo(files = depset([output]))]

bundle_plist = rule(
    implementation = _bundle_plist_impl,
    attrs = {
        "src": attr.label(allow_single_file = [".plist"], mandatory = True),
        "bundle_name": attr.string(mandatory = True),
        "bundle_id": attr.string(mandatory = True),
        "marketing_version": attr.string(mandatory = True),
    },
)
