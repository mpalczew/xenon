use std::cell::{Cell, RefCell};
use std::rc::Rc;

use adw::prelude::*;
use gtk::{gio, glib};
use webkit6::prelude::*;
use xenon_core::{PaneId, TabId, WorkspaceId};

use crate::app::{App, defer};

const SUSPEND_AFTER_SECS: u32 = 30;

pub(crate) fn suspend_when_hidden(
    web: &webkit6::WebView,
    start_suspended: bool,
    on_resume: impl Fn(&webkit6::WebView) + 'static,
) {
    let timer: Rc<RefCell<Option<glib::SourceId>>> = Rc::default();
    let suspended = Rc::new(Cell::new(start_suspended));
    let on_resume: Rc<dyn Fn(&webkit6::WebView)> = Rc::new(on_resume);

    let (timer_u, suspended_u) = (timer.clone(), suspended.clone());
    web.connect_unmap(move |web| {
        if let Some(id) = timer_u.borrow_mut().take() {
            id.remove();
        }
        let (weak, timer_t, suspended_t) = (web.downgrade(), timer_u.clone(), suspended_u.clone());
        let id = glib::timeout_add_seconds_local_once(SUSPEND_AFTER_SECS, move || {
            timer_t.borrow_mut().take();
            if let Some(web) = weak.upgrade()
                && !web.is_mapped()
                && web.uri().is_some()
            {
                suspended_t.set(true);
                web.terminate_web_process();
            }
        });
        *timer_u.borrow_mut() = Some(id);
    });

    web.connect_map(move |web| {
        if let Some(id) = timer.borrow_mut().take() {
            id.remove();
        }
        if suspended.get() {
            let (weak, suspended, on_resume) =
                (web.downgrade(), suspended.clone(), on_resume.clone());
            glib::idle_add_local_once(move || {
                if let Some(web) = weak.upgrade()
                    && web.is_mapped()
                    && suspended.replace(false)
                {
                    on_resume(&web);
                }
            });
        }
    });
}

fn typed_uri(text: &str) -> Option<String> {
    let text = text.trim();
    match text {
        "" => None,
        t if t.contains("://") => Some(t.to_string()),
        t => Some(format!("http://{t}")),
    }
}

fn nav_button(icon: &str, action: &str) -> gtk::Button {
    let button = gtk::Button::from_icon_name(icon);
    button.set_action_name(Some(action));
    button.set_focusable(false);
    button.add_css_class("flat");
    button
}

fn ensure_cookies() {
    thread_local! {
        static CONFIGURED: Cell<bool> = const { Cell::new(false) };
    }
    if CONFIGURED.with(|c| c.replace(true)) {
        return;
    }
    if let Some(cookies) = webkit6::NetworkSession::default().and_then(|s| s.cookie_manager()) {
        let dir = xenon_store::data_dir();
        let _ = std::fs::create_dir_all(&dir);
        let path = dir.join("cookies.sqlite");
        if let Some(path) = path.to_str() {
            cookies.set_persistent_storage(path, webkit6::CookiePersistentStorage::Sqlite);
        }
    }
}

pub(crate) fn body(app: &Rc<App>, ws: WorkspaceId, tab: TabId, uri: Option<&str>) -> gtk::Widget {
    ensure_cookies();
    let web = webkit6::WebView::new();
    web.set_vexpand(true);

    let entry = gtk::Entry::new();
    entry.set_hexpand(true);
    entry.set_placeholder_text(Some("Enter address"));
    entry.set_secondary_icon_tooltip_text(Some("Open in Browser"));
    web.bind_property("uri", &entry, "text")
        .sync_create()
        .transform_to(|_, uri: Option<String>| Some(uri.unwrap_or_default()))
        .build();
    web.bind_property("uri", &entry, "secondary-icon-name")
        .sync_create()
        .transform_to(|_, uri: Option<String>| Some(uri.map(|_| "web-browser-symbolic")))
        .build();
    web.bind_property("estimated-load-progress", &entry, "progress-fraction")
        .transform_to(|_, p: f64| Some(if p >= 1.0 { 0.0 } else { p }))
        .build();
    let weak = Rc::downgrade(app);
    let page = web.downgrade();
    entry.connect_icon_press(move |_, pos| {
        if pos != gtk::EntryIconPosition::Secondary {
            return;
        }
        let page = page.clone();
        defer(&weak, move |app| {
            if let Some(uri) = page.upgrade().and_then(|web| web.uri()) {
                app.launch(&uri);
            }
        });
    });
    let page = web.downgrade();
    entry.connect_activate(move |entry| {
        let text = entry.text();
        let page = page.clone();
        glib::idle_add_local_once(move || {
            if let (Some(uri), Some(web)) = (typed_uri(&text), page.upgrade()) {
                xenon_store::record_web_url(&uri);
                web.load_uri(&uri);
                web.grab_focus();
            }
        });
    });
    crate::web_history::attach(&entry, &web);

    let row = gtk::Box::new(gtk::Orientation::Horizontal, 6);
    row.set_margin_top(6);
    row.set_margin_bottom(6);
    row.set_margin_start(6);
    row.set_margin_end(6);
    row.append(&nav_button("go-previous-symbolic", "web.back"));
    row.append(&nav_button("go-next-symbolic", "web.forward"));
    let reload = nav_button("view-refresh-symbolic", "web.reload");
    reload.set_tooltip_text(Some("Reload"));
    row.append(&reload);
    row.append(&entry);
    let root = gtk::Box::new(gtk::Orientation::Vertical, 0);
    root.append(&row);
    root.append(&web);

    let group = gio::SimpleActionGroup::new();
    let back = gio::SimpleAction::new("back", None);
    let forward = gio::SimpleAction::new("forward", None);
    let page = web.downgrade();
    back.connect_activate(move |_, _| {
        let page = page.clone();
        glib::idle_add_local_once(move || {
            if let Some(web) = page.upgrade() {
                web.go_back();
            }
        });
    });
    let page = web.downgrade();
    forward.connect_activate(move |_, _| {
        let page = page.clone();
        glib::idle_add_local_once(move || {
            if let Some(web) = page.upgrade() {
                web.go_forward();
            }
        });
    });
    let reload = gio::SimpleAction::new("reload", None);
    let page = web.downgrade();
    reload.connect_activate(move |_, _| {
        let page = page.clone();
        glib::idle_add_local_once(move || {
            if let Some(web) = page.upgrade() {
                web.reload();
            }
        });
    });
    group.add_action(&reload);
    group.add_action(&back);
    group.add_action(&forward);
    root.insert_action_group("web", Some(&group));
    let page = web.downgrade();
    let history: Rc<dyn Fn()> = Rc::new(move || {
        if let Some(web) = page.upgrade() {
            back.set_enabled(web.can_go_back());
            forward.set_enabled(web.can_go_forward());
        }
    });
    history();
    if let Some(list) = web.back_forward_list() {
        let history = history.clone();
        list.connect_local("changed", false, move |_| {
            let history = history.clone();
            glib::idle_add_local_once(move || history());
            None
        });
    }
    web.connect_load_changed(move |_, _| {
        let history = history.clone();
        glib::idle_add_local_once(move || history());
    });

    let keys = gtk::ShortcutController::new();
    keys.set_propagation_phase(gtk::PropagationPhase::Capture);
    for (trigger, action) in [
        ("<Alt>Left", "web.back"),
        ("<Alt>Right", "web.forward"),
        ("F5", "web.reload"),
        ("<Control>r", "web.reload"),
    ] {
        keys.add_shortcut(gtk::Shortcut::new(
            gtk::ShortcutTrigger::parse_string(trigger),
            Some(gtk::NamedAction::new(action)),
        ));
    }
    root.add_controller(keys);

    let weak = Rc::downgrade(app);
    let page = web.downgrade();
    let report: Rc<dyn Fn()> = Rc::new(move || {
        if let (Some(web), Some(app)) = (page.upgrade(), weak.upgrade()) {
            let uri: Option<String> = web.uri().map(Into::into);
            if let Some(ref u) = uri {
                xenon_store::record_web_url(u);
            }
            let title = web.title().map(Into::into).unwrap_or_default();
            app.web_page(ws, tab, uri, title);
        }
    });
    let on_uri = report.clone();
    web.connect_uri_notify(move |_| {
        let report = on_uri.clone();
        glib::idle_add_local_once(move || report());
    });
    web.connect_title_notify(move |_| {
        let report = report.clone();
        glib::idle_add_local_once(move || report());
    });

    let shell = root.downgrade();
    web.connect_is_loading_notify(move |web| {
        let (shell, page) = (shell.clone(), web.downgrade());
        glib::idle_add_local_once(move || {
            let (Some(root), Some(web)) = (shell.upgrade(), page.upgrade()) else {
                return;
            };
            if let Some(view) = root
                .ancestor(adw::TabView::static_type())
                .and_downcast::<adw::TabView>()
            {
                view.page(&root).set_loading(web.is_loading());
            }
        });
    });

    let weak = Rc::downgrade(app);
    // sync: answer or ordering before return: create must return the new view (none) now; the launch is deferred.
    web.connect_create(move |_, action| {
        if let Some(uri) = action.request().and_then(|r| r.uri()) {
            let uri = uri.to_string();
            defer(&weak, move |app| app.launch(&uri));
        }
        None
    });

    let pending: Rc<RefCell<Option<String>>> = Rc::new(RefCell::new(uri.map(str::to_string)));
    if uri.is_some() {
        root.set_focus_child(Some(&web));
    }
    suspend_when_hidden(&web, uri.is_some(), move |web| {
        if let Some(uri) = pending.borrow_mut().take() {
            web.load_uri(&uri);
        } else if web.uri().is_some() {
            web.reload();
        }
    });
    root.upcast()
}

impl App {
    pub(crate) fn open_url(self: &Rc<Self>, ws: WorkspaceId, uri: Option<String>) {
        self.model.borrow_mut().open_web(ws, uri);
        self.changed(ws);
    }

    pub(crate) fn open_url_in(self: &Rc<Self>, ws: WorkspaceId, pane: PaneId) {
        if let Some(space) = self.model.borrow_mut().spaces.get_mut(&ws) {
            space.content.focused = Some(pane);
        }
        self.open_url(ws, None);
    }

    fn web_page(self: &Rc<Self>, ws: WorkspaceId, tab: TabId, uri: Option<String>, title: String) {
        if self.model.borrow_mut().set_web_page(ws, tab, uri, title) {
            self.schedule_save();
        }
        self.paint_all();
    }
}
