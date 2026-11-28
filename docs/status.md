# Status

- App and crashes: healthy since the GTK event-rule fixes. `crates/xenon_eventcheck`
- Files sidebar: now built on GTK's `DirectoryList`, not yet tried by hand; moving a
  folder to another disk fails. `PRODUCT.md`
- Sidebar and header: healthy, tried by hand. Split header with an icon-only Workspaces
  | Files | Git switcher; main menu (with theme) in the sidebar header.
  `docs/designs/header-trim.md`
- Markdown prose mode: task items show a stray bullet; shading of blank lines in code
  blocks is fixed (also inside list items) but not yet checked on screen; Enter inside a
  code block sometimes ends the block (cause unknown; suspected only inside a list
  item). `crates/xenon_prose`
- Phone & iOS remote: healthy; `xenon-phone.service` works with no window open, closing
  a workspace works over `ipc.sock`, and scrollback is native
  (`docs/designs/phone-scrollback.md`). Native iOS/iPadOS client (`ios/`, Swift 6 +
  TextKit 2) is live on internal TestFlight with calm iPad sidebar/rail, persisted input
  mode, native hardware key repeat, and last-tab restore (`docs/designs/ios-client.md`,
  `docs/designs/mobile-remote-v2.md`).
- Worklist: shared `crates/xenon_worklist` crate with content-keyed ops; phone view
  (check, add, delete with undo) and the reworked desktop list and capture dialog are
  not yet tried by hand. `docs/designs/workspace-worklist.md`
- Keyboard: healthy. Zoom now follows the active tab (terminal, code editor, markdown);
  not yet tried by hand. `crates/xenon/src/commands.rs`
- Terminal holders: healthy and in daily use; each terminal is its own `xenon-term hold`
  process and systemd unit, so window restarts and installs keep agents running, and
  older builds are marked on tabs. `docs/designs/terminal-holders.md`
- Review CI: Claude Sonnet reviews every code push to main and comments on the commit
  only when it finds something. `docs/review.md`
