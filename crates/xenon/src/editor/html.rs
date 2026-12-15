use std::path::Path;
use std::rc::{Rc, Weak};

use adw::prelude::*;
use gtk::{gio, glib};
use webkit6::prelude::*;

use super::EditorView;
use crate::app::App;
use crate::commands::Cmd;

thread_local! {
    static EPHEMERAL_SESSION: webkit6::NetworkSession = webkit6::NetworkSession::new_ephemeral();
}

pub(crate) fn is_html(path: &Path) -> bool {
    gio::content_type_guess(Some(path), None::<&[u8]>).0 == "text/html"
}

pub(super) struct HtmlPreview {
    web: webkit6::WebView,
    stack: gtk::Stack,
    switch: adw::ToggleGroup,
}

impl HtmlPreview {
    pub(super) fn build(
        app: &Rc<App>,
        path: &Path,
        root: &gtk::Box,
        scroller: &gtk::ScrolledWindow,
    ) -> Option<Self> {
        if !is_html(path) {
            return None;
        }
        let switch = adw::ToggleGroup::new();
        for (name, label) in [("preview", "Preview"), ("code", "Code")] {
            let toggle = adw::Toggle::new();
            toggle.set_name(Some(name));
            toggle.set_label(Some(label));
            switch.add(toggle);
        }
        switch.set_active_name(Some("preview"));

        let reload = gtk::Button::from_icon_name("view-refresh-symbolic");
        reload.set_action_name(Some(Cmd::ReloadHtml.action()));
        let tip = Cmd::ReloadHtml.chord().map_or_else(
            || "Reload HTML preview".into(),
            |c| format!("Reload HTML preview ({c})"),
        );
        reload.set_tooltip_text(Some(&tip));
        reload.set_focusable(false);
        reload.set_hexpand(true);
        reload.set_halign(gtk::Align::End);
        reload.add_css_class("flat");

        let open = gtk::Button::with_label("Open in Browser");
        open.set_action_name(Some(Cmd::OpenInBrowser.action()));
        open.set_tooltip_text(Some("Open in the default browser"));
        open.set_focusable(false);
        open.add_css_class("flat");

        let row = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        row.add_css_class("toolbar");
        row.append(&switch);
        row.append(&reload);
        row.append(&open);
        root.append(&row);

        let settings = webkit6::Settings::new();
        settings.set_allow_file_access_from_file_urls(false);
        settings.set_allow_universal_access_from_file_urls(false);
        let session = EPHEMERAL_SESSION.with(Clone::clone);
        let web = webkit6::WebView::builder()
            .network_session(&session)
            .settings(&settings)
            .hexpand(true)
            .vexpand(true)
            .build();
        let weak_app: Weak<App> = Rc::downgrade(app);
        // sync: decide-policy must inspect the navigation action and ignore external links before returning.
        web.connect_decide_policy(move |_, decision, kind| {
            if !matches!(
                kind,
                webkit6::PolicyDecisionType::NavigationAction
                    | webkit6::PolicyDecisionType::NewWindowAction
            ) {
                return false;
            }
            let Some(nav) = decision.downcast_ref::<webkit6::NavigationPolicyDecision>() else {
                return false;
            };
            let Some(action) = nav.navigation_action() else {
                return false;
            };
            if action.navigation_type() != webkit6::NavigationType::LinkClicked {
                return false;
            }
            let Some(uri) = action
                .request()
                .and_then(|r| r.uri())
                .map(|u| u.to_string())
            else {
                return false;
            };
            if uri.starts_with("http://") || uri.starts_with("https://") {
                decision.ignore();
                let weak_app = weak_app.clone();
                glib::idle_add_local_once(move || {
                    if let Some(app) = weak_app.upgrade() {
                        app.launch(&uri);
                    }
                });
                return true;
            }
            false
        });

        let stack = gtk::Stack::new();
        stack.set_vexpand(true);
        stack.add_named(&web, Some("preview"));
        stack.add_named(scroller, Some("code"));
        stack.set_visible_child_name("preview");
        root.append(&stack);

        Some(Self { web, stack, switch })
    }

    pub(super) fn showing(&self) -> bool {
        self.stack.visible_child_name().as_deref() == Some("preview")
    }

    pub(super) fn focus(&self) {
        self.web.grab_focus();
    }
}

impl EditorView {
    pub(super) fn connect_html(self: &Rc<Self>) {
        let Some(html) = &self.html else { return };
        let weak = Rc::downgrade(self);
        crate::web::suspend_when_hidden(&html.web, true, move |_| {
            if let Some(this) = weak.upgrade() {
                this.refresh_html();
            }
        });
        let weak = Rc::downgrade(self);
        html.switch.connect_active_name_notify(move |switch| {
            let Some(this) = weak.upgrade() else { return };
            let name = switch.active_name().unwrap_or_default();
            glib::idle_add_local_once(move || {
                let Some(html) = &this.html else { return };
                html.stack.set_visible_child_name(name.as_str());
                if name == "preview" {
                    this.refresh_html();
                    html.web.grab_focus();
                } else {
                    if !this.loaded.get() && !this.loading.get() {
                        this.load();
                    }
                    this.view.grab_focus();
                }
            });
        });
    }

    pub(crate) fn is_html_preview(&self) -> bool {
        self.html.as_ref().is_some_and(HtmlPreview::showing)
    }

    pub(crate) fn reload_html(self: &Rc<Self>) {
        if !(self.loaded.get() && self.buffer.is_modified()) {
            self.loaded.set(false);
        }
        self.refresh_html();
    }

    pub(super) fn refresh_html(&self) {
        let Some(html) = &self.html else { return };
        if !html.showing() {
            return;
        }
        let uri = gio::File::for_path(&self.path).uri();
        if self.loaded.get() && self.buffer.is_modified() {
            let text = self
                .buffer
                .text(&self.buffer.start_iter(), &self.buffer.end_iter(), true);
            html.web.load_html(&text, Some(uri.as_str()));
        } else {
            html.web.load_uri(uri.as_str());
        }
    }
}
