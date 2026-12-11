use adw::prelude::*;
use gtk::pango;
use xenon_git::status::{DirtState, GitStatus};

use crate::pane::set_class;

pub(crate) struct DiffBar {
    pub root: gtk::Box,
    add: gtk::Box,
    del: gtk::Box,
    width: i32,
}

impl DiffBar {
    pub(crate) fn new(width: i32, height: i32) -> Self {
        let add = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        add.add_css_class("xdiff-add");
        let del = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        del.add_css_class("xdiff-del");
        del.set_hexpand(true);
        let root = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        root.add_css_class("xdiff-bar");
        root.set_size_request(width, height);
        root.set_hexpand(false);
        root.set_halign(gtk::Align::Center);
        root.set_valign(gtk::Align::Center);
        root.set_overflow(gtk::Overflow::Hidden);
        root.append(&add);
        root.append(&del);
        Self {
            root,
            add,
            del,
            width,
        }
    }

    pub(crate) fn paint(&self, status: Option<&GitStatus>) {
        let Some(status) = status else {
            self.root.set_visible(false);
            return;
        };
        self.root.set_visible(true);
        let conflict = status.has_conflicts();
        let clean = status.state == DirtState::Clean && !conflict;
        let (add, del) = status.diff_totals();
        let total = add + del;
        let solid = clean || total == 0;
        set_class(&self.root, "xclean", clean);
        set_class(&self.root, "xconflict", !clean && solid && conflict);
        set_class(
            &self.root,
            "xstaged",
            !clean && solid && !conflict && status.state == DirtState::IndexOnly,
        );
        set_class(
            &self.root,
            "xdirty",
            !clean && solid && !conflict && status.state == DirtState::Dirty,
        );
        if solid {
            self.add.set_visible(false);
            self.del.set_visible(false);
        } else if add > 0 && del > 0 {
            let w =
                ((self.width as u64 * add as u64) / total as u64).clamp(2, (self.width - 2) as u64);
            self.add.set_size_request(w as i32, -1);
            self.add.set_visible(true);
            self.del.set_visible(true);
        } else if add > 0 {
            self.add.set_size_request(self.width, -1);
            self.add.set_visible(true);
            self.del.set_visible(false);
        } else {
            self.add.set_visible(false);
            self.del.set_visible(true);
        }
    }
}

pub(crate) struct Row {
    pub root: gtk::Box,
    pub icon: gtk::Image,
    pub title: gtk::Label,
    pub detail: gtk::Label,
    pub trailing: gtk::Box,
}

impl Row {
    pub(crate) fn new() -> Self {
        let icon = gtk::Image::new();
        icon.set_visible(false);
        let title = gtk::Label::new(None);
        title.set_xalign(0.0);
        title.set_ellipsize(pango::EllipsizeMode::End);
        let detail = gtk::Label::new(None);
        detail.add_css_class("dim-label");
        detail.add_css_class("caption");
        detail.set_xalign(0.0);
        detail.set_hexpand(true);
        detail.set_ellipsize(pango::EllipsizeMode::End);
        let trailing = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        trailing.set_valign(gtk::Align::Center);
        let root = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        root.append(&icon);
        root.append(&title);
        root.append(&detail);
        root.append(&trailing);
        Self {
            root,
            icon,
            title,
            detail,
            trailing,
        }
    }

    pub(crate) fn of(root: &gtk::Widget) -> Option<Self> {
        let root = root.downcast_ref::<gtk::Box>()?.clone();
        let icon = root.first_child()?;
        let title = icon.next_sibling()?;
        let detail = title.next_sibling()?;
        let trailing = detail.next_sibling()?;
        Some(Self {
            icon: icon.downcast().ok()?,
            title: title.downcast().ok()?,
            detail: detail.downcast().ok()?,
            trailing: trailing.downcast().ok()?,
            root,
        })
    }

    pub(crate) fn set(&self, icon: Option<&str>, title: &str, detail: &str) {
        self.icon.set_visible(icon.is_some());
        if let Some(icon) = icon {
            self.icon.set_icon_name(Some(icon));
        }
        self.title.set_text(title);
        self.detail.set_text(detail);
    }

    pub(crate) fn stack(&self) {
        let text = gtk::Box::new(gtk::Orientation::Vertical, 0);
        text.set_hexpand(true);
        text.set_valign(gtk::Align::Center);
        self.root.insert_child_after(&text, Some(&self.icon));
        self.root.remove(&self.title);
        self.root.remove(&self.detail);
        text.append(&self.title);
        text.append(&self.detail);
    }

    pub(crate) fn set_open(&self, open: bool) {
        set_class(&self.title, "accent", open);
    }

    pub(crate) fn swap_on_hover(
        &self,
        status: &impl IsA<gtk::Widget>,
        hover: &impl IsA<gtk::Widget>,
    ) {
        hover.set_visible(false);
        self.trailing.append(status);
        self.trailing.append(hover);
        let motion = gtk::EventControllerMotion::new();
        let (status, hover) = (
            status.clone().upcast(),
            hover.clone().upcast::<gtk::Widget>(),
        );
        let swap = move |over: bool| {
            status.set_visible(!over);
            hover.set_visible(over);
        };
        let show = swap.clone();
        motion.connect_enter(move |_, _, _| {
            let show = show.clone();
            gtk::glib::idle_add_local_once(move || show(true));
        });
        motion.connect_leave(move |_| {
            let swap = swap.clone();
            gtk::glib::idle_add_local_once(move || swap(false));
        });
        self.root.add_controller(motion);
    }
}

pub(crate) fn struck(label: &gtk::Label, on: bool) {
    let attrs = pango::AttrList::new();
    if on {
        attrs.insert(pango::AttrInt::new_strikethrough(true));
    }
    label.set_attributes(Some(&attrs));
}

pub(crate) fn build_switcher(
    stack: &adw::ViewStack,
    git_page: &adw::ViewStackPage,
    git_bar: &DiffBar,
) -> (gtk::Box, gtk::ToggleButton) {
    let row = gtk::Box::new(gtk::Orientation::Horizontal, 2);
    let specs = [
        ("workspaces", "Workspaces", "view-grid-symbolic"),
        ("files", "Files", "folder-symbolic"),
        ("git", "Git", "xenon-git-symbolic"),
        ("ai", "AI", "xenon-ai-symbolic"),
    ];
    let mut buttons: Vec<(&'static str, gtk::ToggleButton)> = Vec::new();
    for (name, title, icon) in specs {
        let btn = gtk::ToggleButton::new();
        btn.add_css_class("flat");
        btn.set_tooltip_text(Some(title));
        let img = gtk::Image::from_icon_name(icon);
        if name == "git" {
            btn.add_css_class("xgit-tab");
            let col = gtk::Box::new(gtk::Orientation::Vertical, 2);
            col.set_valign(gtk::Align::Center);
            col.append(&img);
            col.append(&git_bar.root);
            btn.set_child(Some(&col));
        } else {
            btn.set_child(Some(&img));
        }
        if let Some((_, first)) = buttons.first() {
            btn.set_group(Some(first));
        }
        let weak_stack = stack.downgrade();
        btn.connect_toggled(move |b| {
            if b.is_active()
                && let Some(s) = weak_stack.upgrade()
                // sync: skip redundant switch when sync() activates the button
                && s.visible_child_name().as_deref() != Some(name)
            {
                // sync: user toggle switches stack immediately without idle races
                s.set_visible_child_name(name);
            }
        });
        row.append(&btn);
        buttons.push((name, btn));
    }
    let git_btn = buttons[2].1.clone();
    git_btn.set_visible(git_page.is_visible());
    let weak_git = git_btn.downgrade();
    git_page.connect_visible_notify(move |p| {
        if let Some(btn) = weak_git.upgrade() {
            // sync: visibility only, does not mutate stack selection
            btn.set_visible(p.is_visible());
        }
    });
    let weak_btns: Vec<_> = buttons
        .iter()
        .map(|(name, btn)| (*name, btn.downgrade()))
        .collect();
    let sync = move |s: &adw::ViewStack| {
        let cur = s.visible_child_name();
        for (name, weak) in &weak_btns {
            if cur.as_deref() == Some(*name)
                && let Some(btn) = weak.upgrade()
                && !btn.is_active()
            {
                btn.set_active(true);
            }
        }
    };
    sync(stack);
    stack.connect_visible_child_name_notify(sync);
    (row, git_btn)
}
