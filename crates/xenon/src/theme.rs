pub(crate) const CSS: &str = "\
listview.xfiles > row { min-height: 24px; padding: 0 6px; }
listview.xfiles treeexpander:drop(active) { background: alpha(@accent_color, 0.25); }
listview.xfiles:drop(active) { box-shadow: inset 0 0 0 2px @accent_color; }
vte-terminal { padding: 4px 8px; }
listbox.xworkspaces:drop(active) { box-shadow: none; }
listbox.xworkspaces > row.xdragging { opacity: 0.45; }
.xdrop-line, .xdrop-cap { background: @accent_color; border-radius: 99px; }
.xdrop-line { min-height: 2px; }
.xdrop-cap { min-width: 6px; min-height: 6px; }
.xdrag-ghost { background: @view_bg_color; border-radius: 99px; padding: 3px 10px; font-weight: bold; box-shadow: 0 1px 3px alpha(black, 0.18), 0 6px 16px alpha(black, 0.14); }
.xdrop { background: alpha(@accent_color, 0.35); border: 2px solid @accent_color; }
.xpane { border-top: 2px solid transparent; }
.xpane:focus-within:not(:only-child) { border-top-color: @accent_color; }
.xfind { border-bottom: 1px solid @borders; padding: 4px 8px; }
.xdiff-head { border-bottom: 1px solid @borders; padding: 6px 16px; min-height: 28px; }
.xpill { border: 1px solid @borders; border-radius: 6px; padding: 2px 8px; }
.xdiff-note { padding: 14px 16px; }
.xdiff-half.right { border-left: 1px solid @borders; }
.xclean-tick { opacity: 0.72; }
.xdiff-bar { border-radius: 99px; background: alpha(currentColor, 0.12); min-width: 28px; min-height: 4px; }
.xdiff-bar.xdirty { background: @warning_color; }
.xdiff-bar.xstaged { background: @accent_color; }
.xdiff-bar.xconflict { background: @error_color; }
.xdiff-add { background: @success_color; }
.xdiff-del { background: @error_color; }
.xswitcher.xgit-clean button:last-child { color: @success_color; background-image: linear-gradient(to right, @success_color, @success_color); background-size: 18px 2px; background-position: center bottom 3px; background-repeat: no-repeat; }
.xswitcher.xgit-staged button:last-child { color: @accent_color; background-image: linear-gradient(to right, @accent_color, @accent_color); background-size: 18px 2px; background-position: center bottom 3px; background-repeat: no-repeat; }
.xswitcher.xgit-dirty button:last-child { color: @warning_color; background-size: 18px 2px; background-position: center bottom 3px; background-repeat: no-repeat; }
.xswitcher.xgit-conflict button:last-child { color: @error_color; background-image: linear-gradient(to right, @error_color, @error_color); background-size: 18px 2px; background-position: center bottom 3px; background-repeat: no-repeat; }
.xswitcher.xgit-flat button:last-child { background-image: linear-gradient(to right, @warning_color, @warning_color); }
.xswitcher.xgit-r0 button:last-child { background-image: linear-gradient(to right, @error_color, @error_color); }
.xswitcher.xgit-r1 button:last-child { background-image: linear-gradient(to right, @success_color 0%, @success_color 10%, @error_color 10%, @error_color 100%); }
.xswitcher.xgit-r2 button:last-child { background-image: linear-gradient(to right, @success_color 0%, @success_color 20%, @error_color 20%, @error_color 100%); }
.xswitcher.xgit-r3 button:last-child { background-image: linear-gradient(to right, @success_color 0%, @success_color 30%, @error_color 30%, @error_color 100%); }
.xswitcher.xgit-r4 button:last-child { background-image: linear-gradient(to right, @success_color 0%, @success_color 40%, @error_color 40%, @error_color 100%); }
.xswitcher.xgit-r5 button:last-child { background-image: linear-gradient(to right, @success_color 0%, @success_color 50%, @error_color 50%, @error_color 100%); }
.xswitcher.xgit-r6 button:last-child { background-image: linear-gradient(to right, @success_color 0%, @success_color 60%, @error_color 60%, @error_color 100%); }
.xswitcher.xgit-r7 button:last-child { background-image: linear-gradient(to right, @success_color 0%, @success_color 70%, @error_color 70%, @error_color 100%); }
.xswitcher.xgit-r8 button:last-child { background-image: linear-gradient(to right, @success_color 0%, @success_color 80%, @error_color 80%, @error_color 100%); }
.xswitcher.xgit-r9 button:last-child { background-image: linear-gradient(to right, @success_color 0%, @success_color 90%, @error_color 90%, @error_color 100%); }
.xswitcher.xgit-r10 button:last-child { background-image: linear-gradient(to right, @success_color, @success_color); }
";

pub(crate) fn scheme(dark: bool) -> Option<sourceview::StyleScheme> {
    sourceview::StyleSchemeManager::default().scheme(if dark { "Adwaita-dark" } else { "Adwaita" })
}

pub(crate) fn dark() -> bool {
    adw::StyleManager::default().is_dark()
}
