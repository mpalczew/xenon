use std::cell::{Cell, RefCell};
use std::rc::Weak;

use adw::prelude::*;
use xenon_core::{WorkspaceDot, WorkspaceId};
use xenon_store::SidebarPage;

use crate::app::{App, defer};
use crate::commands::Cmd;
use crate::git::GitHub;
use crate::model::Model;
use crate::pane::set_class;
use crate::sidebar_ui::DiffBar;

struct RailTile {
    id: WorkspaceId,
    btn: gtk::Button,
    dot: gtk::Box,
    diff: DiffBar,
}

pub(crate) struct Rail {
    pub revealer: gtk::Revealer,
    tiles_box: gtk::Box,
    tiles: RefCell<Vec<RailTile>>,
    app: Weak<App>,
    expanded: Cell<bool>,
    saved_width: Cell<i32>,
    anim: RefCell<Option<adw::TimedAnimation>>,
}

impl Rail {
    pub(crate) fn new(app: Weak<App>, git_page: &adw::ViewStackPage) -> Self {
        let root = gtk::Box::new(gtk::Orientation::Vertical, 4);
        root.add_css_class("sidebar-pane");
        root.add_css_class("xrail");
        root.set_width_request(56);
        root.set_hexpand(false);

        let expand = gtk::Button::from_icon_name(Cmd::ToggleSidebar.icon());
        Cmd::ToggleSidebar.bind(&expand);
        expand.add_css_class("flat");
        expand.add_css_class("xrail-btn");
        expand.set_focusable(false);
        expand.set_halign(gtk::Align::Center);
        root.append(&expand);

        for (page, icon, tip) in [
            (SidebarPage::Files, "folder-symbolic", "Files"),
            (SidebarPage::Git, "xenon-git-symbolic", "Git"),
            (SidebarPage::Ai, "xenon-ai-symbolic", "AI"),
        ] {
            let btn = gtk::Button::from_icon_name(icon);
            btn.add_css_class("flat");
            btn.add_css_class("xrail-btn");
            btn.set_focusable(false);
            btn.set_halign(gtk::Align::Center);
            btn.set_tooltip_text(Some(tip));
            if page == SidebarPage::Git {
                git_page
                    .bind_property("visible", &btn, "visible")
                    .sync_create()
                    .build();
            }
            let weak = app.clone();
            btn.connect_clicked(move |_| {
                defer(&weak, move |app| app.open_sidebar_page(page));
            });
            root.append(&btn);
        }

        let sep = gtk::Separator::new(gtk::Orientation::Horizontal);
        sep.add_css_class("xrail-sep");
        root.append(&sep);

        let tiles_box = gtk::Box::new(gtk::Orientation::Vertical, 8);
        tiles_box.set_margin_top(4);
        tiles_box.set_margin_bottom(8);
        tiles_box.set_halign(gtk::Align::Center);

        let scroll = gtk::ScrolledWindow::new();
        scroll.set_child(Some(&tiles_box));
        scroll.set_policy(gtk::PolicyType::Never, gtk::PolicyType::Automatic);
        scroll.set_vexpand(true);
        root.append(&scroll);

        let revealer = gtk::Revealer::new();
        revealer.set_transition_type(gtk::RevealerTransitionType::SlideRight);
        revealer.set_transition_duration(180);
        revealer.set_reveal_child(false);
        revealer.set_child(Some(&root));

        Self {
            revealer,
            tiles_box,
            tiles: RefCell::default(),
            app,
            expanded: Cell::new(true),
            saved_width: Cell::new(244),
            anim: RefCell::new(None),
        }
    }

    pub(crate) fn is_expanded(&self) -> bool {
        self.expanded.get()
    }

    pub(crate) fn is_animating(&self) -> bool {
        self.anim
            .borrow()
            .as_ref()
            .is_some_and(|a| a.state() == adw::AnimationState::Playing)
    }

    pub(crate) fn set_saved_width(&self, width: i32) {
        self.saved_width.set(width.clamp(140, 480));
    }

    pub(crate) fn set_expanded(
        &self,
        split: &gtk::Paned,
        sidebar_root: &adw::ToolbarView,
        expand: bool,
    ) {
        if self.expanded.get() == expand {
            return;
        }
        self.expanded.set(expand);
        let in_flight = self.anim.borrow_mut().take().is_some_and(|prev| {
            let playing = prev.state() == adw::AnimationState::Playing;
            prev.pause();
            playing
        });
        let current = split.position().max(0);
        let target = if expand {
            sidebar_root.set_visible(true);
            self.revealer.set_reveal_child(false);
            self.saved_width.get().clamp(140, 480)
        } else {
            if !in_flight && current > 100 {
                self.saved_width.set(current);
            }
            self.revealer.set_reveal_child(true);
            0
        };
        split.set_shrink_start_child(true);
        let weak_split = split.downgrade();
        let cb = adw::CallbackAnimationTarget::new(move |val| {
            if let Some(split) = weak_split.upgrade() {
                // sync: animation frame drives paned position directly
                split.set_position(val.round() as i32);
            }
        });
        let anim = adw::TimedAnimation::new(split, current as f64, target as f64, 180, cb);
        anim.set_easing(adw::Easing::EaseOutCubic);
        let weak_root = sidebar_root.downgrade();
        let weak_split = split.downgrade();
        let weak_rev = self.revealer.downgrade();
        anim.connect_done(move |_| {
            let weak_root = weak_root.clone();
            let weak_split = weak_split.clone();
            let weak_rev = weak_rev.clone();
            gtk::glib::idle_add_local_once(move || {
                let collapsed = weak_rev.upgrade().is_some_and(|r| r.reveals_child());
                if collapsed {
                    if let Some(root) = weak_root.upgrade() {
                        root.set_visible(false);
                    }
                } else if let Some(split) = weak_split.upgrade() {
                    split.set_shrink_start_child(false);
                }
            });
        });
        anim.play();
        *self.anim.borrow_mut() = Some(anim);
    }

    pub(crate) fn rebuild(&self, model: &Model) {
        let mut tiles = self.tiles.borrow_mut();
        while let Some(child) = self.tiles_box.first_child() {
            self.tiles_box.remove(&child);
        }
        tiles.clear();
        for (index, rec) in model.registry.workspaces.iter().enumerate() {
            let label = gtk::Label::new(Some(&monogram(&rec.name)));
            label.add_css_class("xrail-mono");

            let diff = DiffBar::new(14, 2);
            diff.root.set_halign(gtk::Align::Center);
            diff.root.set_valign(gtk::Align::End);
            diff.root.set_margin_bottom(3);
            diff.root.set_can_target(false);

            let dot = gtk::Box::new(gtk::Orientation::Horizontal, 0);
            dot.add_css_class("xrail-dot");
            dot.set_halign(gtk::Align::End);
            dot.set_valign(gtk::Align::Start);
            dot.set_margin_top(2);
            dot.set_margin_end(2);
            dot.set_can_target(false);
            dot.set_visible(false);

            let overlay = gtk::Overlay::new();
            overlay.set_child(Some(&label));
            overlay.add_overlay(&diff.root);
            overlay.add_overlay(&dot);

            let btn = gtk::Button::new();
            btn.add_css_class("flat");
            btn.add_css_class("xrail-tile");
            btn.set_focusable(false);
            btn.set_size_request(36, 36);
            btn.set_halign(gtk::Align::Center);
            btn.set_child(Some(&overlay));
            btn.set_tooltip_text(Some(&format!(
                "{}\n{}",
                rec.name,
                xenon_core::shorten_home(&rec.display_root())
            )));
            let weak = self.app.clone();
            btn.connect_clicked(move |_| {
                defer(&weak, move |app| app.activate_workspace_index(index));
            });

            self.tiles_box.append(&btn);
            tiles.push(RailTile {
                id: rec.id,
                btn,
                dot,
                diff,
            });
        }
    }

    pub(crate) fn paint(&self, model: &Model, git: &GitHub) {
        let active = model.active();
        for tile in self.tiles.borrow().iter() {
            set_class(&tile.btn, "active", Some(tile.id) == active);
            let dot = model.workspace_dot(tile.id);
            let working = matches!(dot, Some(WorkspaceDot::Working));
            let attention = matches!(dot, Some(WorkspaceDot::Attention(_)));
            tile.dot.set_visible(working || attention);
            set_class(&tile.dot, "accent", working);
            set_class(&tile.dot, "warning", attention);
            tile.dot.set_opacity(1.0);
            tile.diff.paint(git.status_of(tile.id).as_ref());
        }
    }

    pub(crate) fn pulse(&self, opacity: f64) {
        for tile in self.tiles.borrow().iter() {
            if tile.dot.has_css_class("accent") {
                tile.dot.set_opacity(opacity);
            }
        }
    }
}

fn monogram(name: &str) -> String {
    let words: Vec<&str> = name
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .collect();
    if words.len() >= 2 {
        let a = words[0].chars().next();
        let b = words[1].chars().next();
        if let (Some(a), Some(b)) = (a, b) {
            return format!("{a}{b}").to_uppercase();
        }
    }
    name.chars().take(2).collect::<String>().to_uppercase()
}
