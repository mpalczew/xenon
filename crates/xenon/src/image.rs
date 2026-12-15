use std::cell::Cell;
use std::path::Path;
use std::rc::Rc;

use adw::prelude::*;
use gtk::{gio, glib};

pub(crate) fn is_image(path: &Path) -> bool {
    let (kind, _) = gio::content_type_guess(Some(path), None::<&[u8]>);
    kind.starts_with("image/")
}

pub(crate) fn view(path: &Path) -> (gtk::Widget, Option<gio::FileMonitor>) {
    let picture = gtk::Picture::for_filename(path);
    picture.set_content_fit(gtk::ContentFit::ScaleDown);
    picture.set_can_shrink(true);
    let scroller = gtk::ScrolledWindow::new();
    scroller.set_child(Some(&picture));
    scroller.set_focusable(true);
    scroller.set_hexpand(true);
    scroller.set_vexpand(true);
    install_zoom(&scroller, &picture);
    let monitor = gio::File::for_path(path)
        .monitor_file(gio::FileMonitorFlags::NONE, gio::Cancellable::NONE)
        .ok();
    if let Some(monitor) = &monitor {
        let (weak, path) = (picture.downgrade(), path.to_path_buf());
        monitor.connect_changed(move |_, _, _, event| {
            if event != gio::FileMonitorEvent::ChangesDoneHint {
                return;
            }
            let (weak, path) = (weak.clone(), path.clone());
            glib::idle_add_local_once(move || {
                if let Some(picture) = weak.upgrade() {
                    set_scale(&picture, None);
                    picture.set_filename(Some(&path));
                }
            });
        });
    }
    (scroller.upcast(), monitor)
}

const MAX_SCALE: f64 = 32.0;

type Anchor = Rc<Cell<Option<(f64, f64)>>>;

fn install_zoom(scroller: &gtk::ScrolledWindow, picture: &gtk::Picture) {
    let start = Rc::new(Cell::new(1.0));
    let anchors: [Anchor; 2] = Default::default();
    let gesture = gtk::GestureZoom::new();
    gesture.connect_begin({
        let (scroller, picture, start) = (scroller.downgrade(), picture.downgrade(), start.clone());
        move |_, _| {
            let (Some(scroller), Some(picture)) = (scroller.upgrade(), picture.upgrade()) else {
                return;
            };
            if let Some((iw, ih)) = intrinsic(&picture) {
                start.set(shown(&scroller, &picture, iw, ih));
            }
        }
    });
    gesture.connect_scale_changed({
        let (scroller, picture, start, anchors) = (
            scroller.downgrade(),
            picture.downgrade(),
            start.clone(),
            anchors.clone(),
        );
        move |gesture, delta| {
            let (Some(scroller), Some(picture)) = (scroller.upgrade(), picture.upgrade()) else {
                return;
            };
            let Some((iw, ih)) = intrinsic(&picture) else {
                return;
            };
            let fit = fit(&scroller, iw, ih);
            let next = (start.get() * delta).clamp(fit, MAX_SCALE.max(fit));
            let (cx, cy) = gesture.bounding_box_center().unwrap_or((
                scroller.width() as f64 / 2.0,
                scroller.height() as f64 / 2.0,
            ));
            let ratio = next / shown(&scroller, &picture, iw, ih);
            for (adj, c, anchor) in [
                (scroller.hadjustment(), cx, &anchors[0]),
                (scroller.vadjustment(), cy, &anchors[1]),
            ] {
                anchor.set(Some(((adj.value() + c) * ratio, c)));
            }
            set_scale(&picture, (next > fit).then_some((iw * next, ih * next)));
        }
    });
    gesture.connect_end({
        let anchors = anchors.clone();
        move |_, _| anchors.iter().for_each(|a| a.set(None))
    });
    for (adj, anchor) in [
        (scroller.hadjustment(), &anchors[0]),
        (scroller.vadjustment(), &anchors[1]),
    ] {
        let anchor = anchor.clone();
        adj.connect_changed(move |adj| {
            if let Some((point, c)) = anchor.take() {
                let adj = adj.clone();
                glib::idle_add_local_once(move || adj.set_value(point - c));
            }
        });
    }
    scroller.add_controller(gesture);
}

fn set_scale(picture: &gtk::Picture, size: Option<(f64, f64)>) {
    match size {
        Some((w, h)) => {
            picture.set_size_request(w as i32, h as i32);
            picture.set_content_fit(gtk::ContentFit::Contain);
        }
        None => {
            picture.set_size_request(-1, -1);
            picture.set_content_fit(gtk::ContentFit::ScaleDown);
        }
    }
}

fn shown(scroller: &gtk::ScrolledWindow, picture: &gtk::Picture, iw: f64, ih: f64) -> f64 {
    let fit = fit(scroller, iw, ih);
    match picture.content_fit() {
        gtk::ContentFit::Contain => (picture.width_request() as f64 / iw).max(fit),
        _ => fit,
    }
}

fn intrinsic(picture: &gtk::Picture) -> Option<(f64, f64)> {
    let paintable = picture.paintable()?;
    let (w, h) = (paintable.intrinsic_width(), paintable.intrinsic_height());
    (w > 0 && h > 0).then_some((w as f64, h as f64))
}

fn fit(scroller: &gtk::ScrolledWindow, iw: f64, ih: f64) -> f64 {
    let (vw, vh) = (scroller.width() as f64, scroller.height() as f64);
    (vw / iw).min(vh / ih).min(1.0)
}
