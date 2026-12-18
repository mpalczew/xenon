use std::cell::RefCell;
use std::rc::Rc;

use adw::prelude::*;
use gtk::{gdk, glib, pango};
use webkit6::prelude::*;

const MAX_VISIBLE: usize = 8;

pub(crate) fn attach(entry: &gtk::Entry, web: &webkit6::WebView) {
    let list = gtk::ListBox::new();
    list.set_selection_mode(gtk::SelectionMode::Single);
    list.set_activate_on_single_click(true);
    list.set_focusable(false);
    list.add_css_class("xurl-list");

    let scroll = gtk::ScrolledWindow::new();
    scroll.set_child(Some(&list));
    scroll.set_policy(gtk::PolicyType::Never, gtk::PolicyType::Automatic);
    scroll.set_propagate_natural_height(true);
    scroll.set_max_content_height(260);
    scroll.set_focusable(false);

    let popover = gtk::Popover::new();
    popover.set_autohide(false);
    popover.set_has_arrow(false);
    popover.set_focusable(false);
    popover.set_position(gtk::PositionType::Bottom);
    popover.add_css_class("xurl-pop");
    popover.set_child(Some(&scroll));
    popover.set_parent(entry);

    let shown: Rc<RefCell<Vec<String>>> = Rc::default();

    let refresh: Rc<dyn Fn()> = {
        let entry = entry.downgrade();
        let list = list.downgrade();
        let popover = popover.downgrade();
        let shown = shown.clone();
        Rc::new(move || {
            let (Some(entry), Some(list), Some(popover)) =
                (entry.upgrade(), list.upgrade(), popover.upgrade())
            else {
                return;
            };
            if !entry.has_focus() {
                popover.popdown();
                return;
            }
            let query = entry.text().trim().to_ascii_lowercase();
            let matches: Vec<String> = xenon_store::load_web_history()
                .into_iter()
                .filter(|u| query.is_empty() || u.to_ascii_lowercase().contains(&query))
                .take(MAX_VISIBLE)
                .collect();
            list.remove_all();
            *shown.borrow_mut() = matches.clone();
            if matches.is_empty() {
                popover.popdown();
                return;
            }
            let width = entry.width().max(260);
            popover.set_size_request(width, -1);
            for url in matches {
                let label = gtk::Label::new(Some(&url));
                label.set_xalign(0.0);
                label.set_hexpand(true);
                label.set_ellipsize(pango::EllipsizeMode::End);

                let del = gtk::Button::from_icon_name("window-close-symbolic");
                del.add_css_class("flat");
                del.add_css_class("xurl-del");
                del.set_focusable(false);
                del.set_tooltip_text(Some("Remove from history"));
                let url_del = url.clone();
                let list_del = list.downgrade();
                let pop_del = popover.downgrade();
                let entry_del = entry.downgrade();
                let shown_del = shown.clone();
                del.connect_clicked(move |_| {
                    let url_del = url_del.clone();
                    let list_del = list_del.clone();
                    let pop_del = pop_del.clone();
                    let entry_del = entry_del.clone();
                    let shown_del = shown_del.clone();
                    glib::idle_add_local_once(move || {
                        xenon_store::remove_web_url(&url_del);
                        let (Some(list), Some(pop), Some(entry)) =
                            (list_del.upgrade(), pop_del.upgrade(), entry_del.upgrade())
                        else {
                            return;
                        };
                        let mut cur = shown_del.borrow_mut();
                        if let Some(pos) = cur.iter().position(|u| u == &url_del) {
                            cur.remove(pos);
                            if let Some(row) = list.row_at_index(pos as i32) {
                                list.remove(&row);
                            }
                        }
                        if cur.is_empty() {
                            pop.popdown();
                        }
                        entry.grab_focus();
                    });
                });

                let row_box = gtk::Box::new(gtk::Orientation::Horizontal, 6);
                row_box.append(&label);
                row_box.append(&del);
                let row = gtk::ListBoxRow::new();
                row.set_focusable(false);
                row.set_child(Some(&row_box));
                list.append(&row);
            }
            popover.popup();
        })
    };

    let navigate = {
        let web = web.downgrade();
        let popover = popover.downgrade();
        let shown = shown.clone();
        Rc::new(move |idx: usize| {
            let Some(url) = shown.borrow().get(idx).cloned() else {
                return;
            };
            if let Some(pop) = popover.upgrade() {
                pop.popdown();
            }
            if let Some(web) = web.upgrade() {
                xenon_store::record_web_url(&url);
                web.load_uri(&url);
                web.grab_focus();
            }
        })
    };

    let nav_row = navigate.clone();
    list.connect_row_activated(move |_, row| {
        let idx = row.index().max(0) as usize;
        let nav_row = nav_row.clone();
        glib::idle_add_local_once(move || nav_row(idx));
    });

    let on_change = refresh.clone();
    entry.connect_changed(move |_| {
        let on_change = on_change.clone();
        glib::idle_add_local_once(move || on_change());
    });

    let focus = gtk::EventControllerFocus::new();
    let on_enter = refresh.clone();
    focus.connect_enter(move |_| {
        let on_enter = on_enter.clone();
        glib::idle_add_local_once(move || on_enter());
    });
    let pop_leave = popover.downgrade();
    let entry_leave = entry.downgrade();
    focus.connect_leave(move |_| {
        let pop_leave = pop_leave.clone();
        let entry_leave = entry_leave.clone();
        glib::idle_add_local_once(move || {
            let keep = entry_leave.upgrade().is_some_and(|e| e.has_focus())
                || pop_leave
                    .upgrade()
                    .is_some_and(|p| p.has_focus() || p.focus_child().is_some());
            if !keep && let Some(pop) = pop_leave.upgrade() {
                pop.popdown();
            }
        });
    });
    entry.add_controller(focus);

    let keys = gtk::EventControllerKey::new();
    let list_k = list.downgrade();
    let pop_k = popover.downgrade();
    let shown_k = shown.clone();
    let nav_k = navigate.clone();
    keys.connect_key_pressed(move |_, key, _, _| {
        let (Some(list), Some(pop)) = (list_k.upgrade(), pop_k.upgrade()) else {
            return glib::Propagation::Proceed;
        };
        if !pop.is_visible() {
            return glib::Propagation::Proceed;
        }
        let len = shown_k.borrow().len() as i32;
        if len == 0 {
            return glib::Propagation::Proceed;
        }
        match key {
            gdk::Key::Down | gdk::Key::Up => {
                let down = key == gdk::Key::Down;
                let list_sel = list.downgrade();
                glib::idle_add_local_once(move || {
                    if let Some(list) = list_sel.upgrade() {
                        let cur = list.selected_row().map(|r| r.index());
                        let next = match (down, cur) {
                            (true, None) => 0,
                            (true, Some(i)) => (i + 1) % len,
                            (false, None) => len - 1,
                            (false, Some(i)) => (i + len - 1) % len,
                        };
                        if let Some(row) = list.row_at_index(next) {
                            list.select_row(Some(&row));
                        }
                    }
                });
                glib::Propagation::Stop
            }
            gdk::Key::Return | gdk::Key::KP_Enter => {
                // sync: read selection to decide whether Enter activates a suggestion
                if let Some(row) = list.selected_row() {
                    let idx = row.index().max(0) as usize;
                    let nav_k = nav_k.clone();
                    glib::idle_add_local_once(move || nav_k(idx));
                    return glib::Propagation::Stop;
                }
                glib::Propagation::Proceed
            }
            gdk::Key::Escape => {
                let pop_esc = pop.downgrade();
                glib::idle_add_local_once(move || {
                    if let Some(pop) = pop_esc.upgrade() {
                        pop.popdown();
                    }
                });
                glib::Propagation::Stop
            }
            _ => glib::Propagation::Proceed,
        }
    });
    entry.add_controller(keys);

    let pop_drop = popover.downgrade();
    entry.connect_destroy(move |_| {
        if let Some(pop) = pop_drop.upgrade() {
            // sync: GTK requires unparenting owned popover during widget teardown
            pop.unparent();
        }
    });
}
