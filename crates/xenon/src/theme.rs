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
.xdiff-bar { border-radius: 99px; background: alpha(currentColor, 0.12); }
.xdiff-bar.xclean { background: @success_color; }
.xdiff-bar.xdirty { background: @warning_color; }
.xdiff-bar.xstaged { background: @accent_color; }
.xdiff-bar.xconflict { background: @error_color; }
.xdiff-add { background: @success_color; }
.xdiff-del { background: @error_color; }
.xgit-tab.xclean { color: @success_color; }
.xgit-tab.xstaged { color: @accent_color; }
.xgit-tab.xdirty { color: @warning_color; }
.xgit-tab.xconflict { color: @error_color; }
.xai-sec { padding: 8px 4px 2px; }
.xai-global-toggle { border-top: 1px solid @borders; margin-top: 4px; }
.xai-title { font-weight: 600; }
.xai-path { font-size: 11px; }
.xai-cmd { min-height: 22px; padding: 0 6px; font-size: 11px; color: @accent_color; }
.xrail { background: @sidebar_bg_color; border-right: 1px solid @borders; padding: 8px 0 4px; }
.xrail-btn { min-width: 36px; min-height: 32px; padding: 0; border-radius: 8px; transition: background-color 120ms ease; }
.xrail-sep { margin: 4px 10px; }
.xrail-tile { min-width: 36px; min-height: 36px; padding: 0; border-radius: 10px; background: alpha(currentColor, 0.06); transition: background-color 140ms ease, color 140ms ease; }
.xrail-tile:hover { background: alpha(currentColor, 0.11); }
.xrail-tile.active { background: @accent_bg_color; color: @accent_fg_color; }
.xrail-tile.active:hover { background: @accent_bg_color; }
.xrail-tile.xrail-art { background: transparent; }
.xrail-tile.xrail-art.active { background: transparent; box-shadow: 0 0 0 2px @sidebar_bg_color, 0 0 0 4px @accent_bg_color; }
.xrail-tile.xrail-art .xws-art { border-radius: 10px; }
.xws-badge { min-width: 24px; min-height: 24px; border-radius: 6px; background: alpha(currentColor, 0.08); }
.xws-badge.xws-badge-art { background: transparent; }
.xws-badge .xws-art { border-radius: 6px; }
.xws-mono { font-size: 11px; font-weight: 700; }
.xrail-mono { font-size: 12px; font-weight: 600; }
.xrail-dot { min-width: 8px; min-height: 8px; border-radius: 99px; }
.xrail-dot.accent { background: @accent_color; }
.xrail-dot.warning { background: @warning_color; }
popover.xurl-pop > contents { padding: 4px; }
listbox.xurl-list > row { padding: 2px 6px; border-radius: 6px; }
.xurl-del { min-width: 24px; min-height: 24px; padding: 0; opacity: 0.7; }
.xurl-del:hover { opacity: 1.0; }
";

pub(crate) fn scheme(dark: bool) -> Option<sourceview::StyleScheme> {
    sourceview::StyleSchemeManager::default().scheme(if dark { "Adwaita-dark" } else { "Adwaita" })
}

pub(crate) fn dark() -> bool {
    adw::StyleManager::default().is_dark()
}

pub(crate) fn language(path: &std::path::Path) -> Option<sourceview::Language> {
    let langs = sourceview::LanguageManager::default();
    if let Some(lang) = langs.guess_language(Some(path), None::<&str>) {
        return Some(lang);
    }
    let name = path.file_name().and_then(|n| n.to_str())?;
    (name.starts_with(".env.")
        || name.ends_with(".env")
        || name == ".envrc"
        || name.ends_with(".dotenv"))
    .then(|| langs.language("sh"))
    .flatten()
}
