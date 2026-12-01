use std::path::Path;
use std::rc::Rc;

use adw::prelude::*;
use gtk::{gio, glib};
use webkit6::prelude::*;

use super::EditorView;

pub(super) fn is_html(path: &Path) -> bool {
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
        let row = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        row.add_css_class("toolbar");
        row.append(&switch);
        root.append(&row);

        let web = webkit6::WebView::new();
        web.set_hexpand(true);
        web.set_vexpand(true);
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
