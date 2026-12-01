use std::path::Path;
use std::rc::Rc;

use adw::prelude::*;
use gtk::{gio, glib};
use webkit6::prelude::*;

use super::EditorView;
use crate::commands::Cmd;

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

        let open = gtk::Button::with_label("Open in Browser");
        open.set_action_name(Some(Cmd::OpenPathDefault.action()));
        open.set_action_target_value(Some(&path.to_string_lossy().to_variant()));
        open.set_tooltip_text(Some("Open in the default browser"));
        open.set_focusable(false);
        open.set_hexpand(true);
        open.set_halign(gtk::Align::End);
        open.add_css_class("flat");

        let row = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        row.add_css_class("toolbar");
        row.append(&switch);
        row.append(&open);
        root.append(&row);

        let settings = webkit6::Settings::new();
        settings.set_allow_file_access_from_file_urls(false);
        settings.set_allow_universal_access_from_file_urls(false);
        let session = webkit6::NetworkSession::new_ephemeral();
        let web = webkit6::WebView::builder()
            .network_session(&session)
            .settings(&settings)
            .hexpand(true)
            .vexpand(true)
            .build();
        // sync: decide-policy must inspect the navigation action and ignore external links before returning.
        web.connect_decide_policy(|_, decision, kind| {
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
                glib::idle_add_local_once(move || {
                    gtk::UriLauncher::new(&uri).launch(
                        None::<&gtk::Window>,
                        gio::Cancellable::NONE,
                        |_| {},
                    );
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
                    this.view.grab_focus();
                }
            });
        });
    }

    pub(super) fn refresh_html(&self) {
        let Some(html) = &self.html else { return };
        if !html.showing() {
            return;
        }
        let text = self
            .buffer
            .text(&self.buffer.start_iter(), &self.buffer.end_iter(), true);
        let base = gio::File::for_path(&self.path).uri();
        html.web.load_html(&text, Some(base.as_str()));
    }
}
