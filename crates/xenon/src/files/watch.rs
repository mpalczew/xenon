use std::path::{Path, PathBuf};
use std::rc::Rc;

use adw::prelude::*;

use super::{FilesView, row_path, tree_row};

impl FilesView {
    pub(crate) fn reveal(self: &Rc<Self>, dir: &Path) {
        self.reveal_with(dir, true);
    }

    pub(crate) fn reveal_open(self: &Rc<Self>) {
        if let Some(path) = self.open_file.borrow().clone() {
            self.reveal_with(&path, false);
        }
    }

    fn reveal_with(self: &Rc<Self>, target: &Path, focus: bool) {
        if !self
            .root_dir
            .borrow()
            .as_deref()
            .is_some_and(|root| target.starts_with(root))
        {
            return;
        }
        self.reveal_focus.set(focus);
        *self.reveal_target.borrow_mut() = Some(target.to_path_buf());
        self.advance_reveal();
    }

    pub(super) fn advance_reveal(&self) {
        let Some(target) = self.reveal_target.borrow().clone() else {
            return;
        };
        let Some(root) = self.root_dir.borrow().clone() else {
            return;
        };
        let mut chain: Vec<&Path> = target
            .ancestors()
            .take_while(|p| *p != root.as_path())
            .collect();
        chain.reverse();
        for path in chain {
            let Some((_, row)) = self.find(path) else {
                return;
            };
            if row.is_expandable() && !row.is_expanded() {
                row.set_expanded(true);
            }
        }
        self.reveal_target.take();
        self.select_path(&target, self.reveal_focus.get());
    }

    pub(super) fn find(&self, path: &Path) -> Option<(u32, gtk::TreeListRow)> {
        (0..self.tree.n_items()).find_map(|i| {
            let row = tree_row(self.tree.item(i))?;
            (row_path(&row).as_deref() == Some(path)).then_some((i, row))
        })
    }

    pub(crate) fn mark_open(&self, path: Option<PathBuf>) -> bool {
        if *self.open_file.borrow() == path {
            return false;
        }
        *self.open_file.borrow_mut() = path;
        self.ignores.redraw();
        true
    }
}
