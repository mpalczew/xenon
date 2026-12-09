# Status

- App and crashes: healthy since the GTK event-rule fixes. `crates/xenon_eventcheck`
- Files sidebar: built on GTK's `DirectoryList`, not yet tried by hand; moving a folder
  to another disk fails. `PRODUCT.md`
- Sidebar and header: healthy. `docs/designs/header-trim.md`
- Markdown prose mode: task items show a stray bullet; blank-line shading in code blocks
  is fixed but not yet checked on screen; Enter inside a code block sometimes ends the
  block (suspected inside list items). `crates/xenon_prose`
- Phone remote: healthy; native scrollback and `ipc.sock` workspace close work with no
  window open. `docs/designs/mobile-remote-v2.md`
- iOS & iPadOS client: live on internal TestFlight; occasional mid-typing disconnect
  observed on iPad (uninvestigated). `docs/designs/ios-client.md`
- Worklist: desktop list, capture dialog, and phone/iOS views not yet fully tried by
  hand. `docs/designs/workspace-worklist.md`
- Web tab: new, not yet tried by hand; Alt+Left/Right (WebKit may swallow them) and the
  spinner after a pane drag are unverified. `docs/designs/web-tab.md`
- Keyboard: healthy; per-tab zoom not yet tried by hand. `crates/xenon/src/commands.rs`
- Terminal holders: healthy and in daily use; desktop terminal occasionally snaps back
  to bottom on two-finger scroll up (temporary `[term-scroll]` log active).
  `docs/designs/terminal-holders.md`
- Review CI: healthy; Claude Sonnet reviews every push to `main`. `docs/review.md`
