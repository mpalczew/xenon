# Web tab

## Problem

A pane tab that shows a WebKit page, mainly a local dev app. The UX is settled
(`.scratch/mock-web-tab/`): back and forward buttons, an address entry with load
progress and an Open in Browser icon, the page title as the tab label, and libadwaita's
tab spinner. The commands are a new Open URL (header globe button) and the existing Open
in Browser, extended to web tabs.

The shape isn't obvious because the WebView navigates on its own (link clicks,
redirects, `pushState`), yet the URI is also needed without a widget: for the saved
session (`Tab::state`), the tab tooltip (`tab_full_path`) and Open in Browser. The
constraints are:

- `TabState` is the saved session format.
- `AdwTabPage.title` already has one writer, `Tab::label` through `paint`/`relabel`.
- The phone remote and iOS client only mirror terminals.

## Usage (caller's view)

```rust
// commands.rs: the header button comes from Spec.icon; window.rs adds Cmd::OpenUrl to pack_end
OpenUrl = "open-url" => Spec {
    label: "Open URL", icon: "web-browser-symbolic", keys: &["<Control><Shift>l"],
    ..Spec::run(|a| a.open_url())
},

// app.rs sync_bodies: one arm, no side map
TabKind::Web { uri } => crate::web::body(self, ws, tab.id, uri.as_deref()),

// clipboard.rs
pub(crate) fn open_in_browser(self: &Rc<Self>) {
    if let Some(uri) = self.model.borrow().active_web_uri() {
        return self.launch(&uri);
    }
    // existing HTML-editor path; toast "Open a web page or HTML file first"
}
```

## Shape

**Data.** `TabKind::Web { uri: Option<String> }`, where `None` is an empty "New Tab".
`TabState::Web { id, uri }` has `uri` skipped when `None`. The page title goes in the
existing `Tab.title`. Loading is not stored; the widget owns it.

**One writer.** The WebView is the only writer of the URI and the title. `notify::uri`
and `notify::title` go through idle to `App::web_page` and then `Model::set_web_page`,
which is idempotent and returns "URI changed" so the session is saved only then. The
model's URI is read once, when the body is built, to pick the first load. The entry
calls `load_uri` and never touches the model.

**Pure core** (`model.rs`, `model_tabs.rs`):

- `Tab::new(id, kind)` replaces the five copy-pasted struct literals.
- `Tab::label` for `Web`: the title, else host:port from `glib::Uri`, else the raw URI,
  else "New Tab".
- `Model::open_web(ws, uri)` always pushes a new tab.
- Terminal link clicks open a web tab.
- `Model::set_web_page(ws, tab, uri, title) -> bool`.
- `Model::active_web_uri()`.

**Shell: new `web.rs`.** Its surface is `web::body(app, ws, tab, uri) -> gtk::Widget`,
plus `App::open_url` and the private `App::web_page`. Everything inside uses platform
wiring:

| Need                   | Mechanism                                                                                                                                                                                               |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Entry shows the URI    | `bind_property("uri" → "text")`                                                                                                                                                                         |
| Progress               | `estimated-load-progress` → `progress-fraction` (1.0 → 0)                                                                                                                                               |
| Open in Browser icon   | `uri` → `secondary-icon-name` (hidden when `None`); `icon-press` → `app.launch`                                                                                                                         |
| Typed address          | pure `typed_uri`: `""` → None, no scheme → `http://` prefix                                                                                                                                             |
| Back and forward       | a "web" `SimpleActionGroup`; buttons use `set_action_name`; `back_forward_list().connect_changed` enables the actions                                                                                   |
| Alt+Left and Alt+Right | a local `ShortcutController` on the body (capture phase); not app-wide, because an accel would steal Alt+Left/Right from terminals, and Ctrl+Alt+arrows is GNOME workspace switching                    |
| Spinner                | `is-loading` → `root.ancestor(adw::TabView)` → `page(&root).set_loading`                                                                                                                                |
| `target=_blank`        | `connect_create` sends the URI to `app.launch` and returns no view                                                                                                                                      |
| Cookies                | `WebView::new()`, the default persistent session                                                                                                                                                        |
| Focus                  | `focus_terminal` calls `body.child_focus(TabForward)`. the buttons aren't focusable, so a new tab focuses the entry; with a URI, `body` calls `set_focus_child(web)` so a restored tab focuses the page |

**Non-goals.** A reload button, find in page, zoom, dev tools, gestures, saving history
or scroll position, and removing duplicate URLs.

**Files.** Ten, one of them new: `xenon_core/content.rs`, `model.rs`, `model_tabs.rs`,
`web.rs`, `main.rs`, `app.rs`, `tabs.rs`, `commands.rs`, `window.rs`, `clipboard.rs`.

## Synthesis decision

The base is candidate B (model mirror, single widget writer, `Option` URI, loading kept
in the widget, a plain `WebView::new()`). Taken from candidate A:

- the `Tab::new` constructor;
- GTK's remembered focus child, which removes B's `webs` side map.

Rejected from A:

- storing `loading` in the model and painting it in `pane.rs` (a hand-synced copy);
- a shared `Links` builder for `html.rs` (it costs more code than `WebView::new()`);
- `web_tab_label` in `xenon_core` (`Tab::label` is already pure).

## Tradeoffs accepted

- We accept that the model's URI lags the widget by one idle tick, in exchange for a
  snapshot, tooltip and Open in Browser that never ask a widget.
- We accept that an older Xenon build drops a workspace layout that contains a web tab,
  in exchange for a plain `TabState::Web` variant.
- We accept that a redirect while you're typing overwrites the entry, in exchange for a
  plain binding instead of focus-aware sync code.
- We accept that the tooltip URI refreshes on the next `paint_all`; the label updates
  right away.
- We accept that web tabs don't share the HTML preview's WebView builder, because that
  builder's settings are the wrong ones here.

## Alternatives considered

- **The widget owns the URI.** The snapshot and Open in Browser would need widget
  lookups, which puts I/O in the core, and the title still has to enter the model.
- **The model drives navigation.** That makes two writers and needs loop guards.
- **Binding the title straight to the WebView.** It collides with `relabel`, and the
  fallbacks need code anyway.

## Decisions

- Cookies and logins persist across restarts (the default WebKit session).
- `target=_blank` links open in the external browser.
- Losing a workspace layout on downgrade is acceptable.

## Risks

- If WebKit eats Alt+Left before the controller, the fallback is to put the controller
  on the WebView itself.

## Next implementation step

Add `TabState::Web`, `TabKind::Web` and `Tab::new` with their `label`, `state` and
`live_node` arms, then build `web.rs` against them.
