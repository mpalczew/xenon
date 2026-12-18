# Xenon

**The anti-IDE for people who run agents.**

A fast, native Linux shell for driving coding agents across workspaces. Any harness that
speaks a terminal. No vendor religion. Chrome that gets out of the way.

> Noble gas. Present, inert, not trying to be your whole stack.

**Linux · Rust · GTK 4 / VTE · Native iOS & iPadOS Remote · GPL-3.0-or-later**

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/desktop-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/media/desktop-light.png">
  <img
    alt="Xenon desktop with workspaces, terminal, and Rust editor split"
    src="docs/media/desktop-light.png"
  >
</picture>

---

## Why

Most "AI IDEs" bolt a chat panel onto an editor and lock the session inside the app.
Terminal multiplexers give you panes and no project model.

Xenon is the missing layer:

| You use today                | Gap                                                    |
| ---------------------------- | ------------------------------------------------------ |
| Many terminal tabs / tmux    | No workspaces, weak editor, no attention model         |
| Cursor / VS Code AI / Studio | Strong single-flow UX; often one harness; heavier feel |
| Multiple IDE windows         | Context soup; slow switch                              |

**Positioning:** a native, harness-neutral multi-agent workbench between a multiplexer
and an AI IDE.

---

## Anti-IDE (product rule, not slogan)

1. **The harness is primary.** Agents run in a real PTY inside independent terminal
   holder processes. Start Claude Code, Codex, Grok, Kimi, or anything else in Xenon and
   keep it running even when you close the window. The agent is free to leave.
2. **No harness religion.** Defaults never imply one model vendor. Zero special config
   for any agent; anything that runs in a terminal works the same way.
3. **Chrome disappears.** Workspaces, tabs, status, keyboard. No decorative AI chrome.
   No Electron lag when you type.
4. **Familiar bones, different job.** File tree, Ctrl+P, splits, editor, diffs, images,
   web tabs, and a workspace worklist: enough to live here all day without chasing full
   VS Code parity.

---

## Features

- **Multi-workspace sessions** with saved pane trees, horizontal/vertical splits, and
  tab drag-and-drop
- **Persistent terminal holders** (`xenon-term`): closing or upgrading the Xenon window
  keeps every shell and agent running
- **First-class terminals** with working/attention status indicators across workspaces
- **Editors, diffs, images, and web tabs**: GtkSourceView syntax highlighting, vim mode,
  inline Markdown prose mode, side-by-side git diffs, pinch-zoom image viewer, and
  embedded WebKit browser tabs
- **Workspace sidebar**: Workspaces, Files, Git, AI (skills/rules), and a shared
  workspace Worklist synced between desktop and mobile
- **Phone remote & native iOS/iPadOS client**: press `Ctrl+Shift+M` to pair over
  [Tailscale](https://tailscale.com) or Headscale (tailnet only, never public Wi-Fi).
  Works via the built-in mobile web app or the native Swift 6 iOS/iPadOS client (full
  hardware keyboard support, file editor, worklist, web tabs, and multi-window iPad
  layout; [join the public TestFlight beta](https://testflight.apple.com/join/1tXnqdY5))
- **Keyboard-first**: `Ctrl+N` new terminal, `Ctrl+P` file finder, `Ctrl+Shift+P`
  command palette, `Ctrl+Shift+T` reopen closed tab, `Ctrl+?` full shortcut list
- **Native**: Rust on GTK 4, libadwaita, VTE, GtkSourceView 5, and WebKitGTK

---

## Install

Linux desktop (Ubuntu 24.04+, Wayland or X11). Today you build from source.

### Prerequisites

| Tool            | Notes                                                             |
| --------------- | ----------------------------------------------------------------- |
| **Rust**        | stable (`rustup`); edition 2024                                   |
| **Build tools** | `build-essential pkg-config curl git rsync`                       |
| **GTK 4 stack** | GTK 4, libadwaita, VTE, GtkSourceView 5, and WebKitGTK 6 dev libs |

### Build and install

```bash
sudo apt install build-essential pkg-config curl git rsync \
  libgtk-4-dev libadwaita-1-dev libvte-2.91-gtk4-dev \
  libgtksourceview-5-dev libwebkitgtk-6.0-dev
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
git clone https://github.com/mpalczew/xenon.git && cd xenon
./scripts/release/install --force
```

Installs the GTK app as `~/.local/share/xenon/xenon-bin`, `xenon-term` (terminal holders
and the phone server) beside it, the launcher as `~/.local/bin/xenon`, the
`xenon-term.slice`, `xenon-phone.socket`, and `xenon-phone.service` systemd user units,
and a `.desktop` entry. Update with `git pull && ./scripts/release/install --force`.
Quit is `Ctrl+Q`.

Each terminal runs in its own holder process, so closing the window keeps every shell
and agent running. Use "Quit and End Terminals" in the header-bar menu, or `xenon quit
--end`, to stop them. Install never touches a running terminal. State lives in
`~/.xenon`. `xenon <dir>` and `xenon open path[:line[:col]]` target the running window,
and `xenon status` prints window, phone server, and terminal status.

### Dev loop

```bash
cargo run -p xenon
cargo fmt --all
cargo clippy --workspace --all-targets -- -D warnings
bin/check               # full gate: Rust (fmt, shape, gtk-events, clippy), dprint, iOS
```

---

## First minutes

1. Open a **workspace** (project / checkout root).
2. **Ctrl+N** opens a terminal. Run your agent: `claude`, `codex`, `grok`, whatever.
3. Open more terminals or workspaces for parallel streams instead of more Electron
   windows.
4. **Ctrl+P** opens files, **Ctrl+Shift+P** opens commands, and dragging a tab to a pane
   edge splits the layout.
5. **Ctrl+Shift+M** pairs your phone or iPad over your tailnet so you can keep steering
   agents away from your desk.

---

## Status

Xenon is **early, public, and daily-driven** by its author on Linux and iPadOS. Expect
sharp edges.

---

## Stack

| Crate / dir        | Role                                              |
| ------------------ | ------------------------------------------------- |
| `xenon`            | The app: window, panes, terminals, editor, web    |
| `xenon_core`       | Pure session / workspace / pane-tree model        |
| `xenon_store`      | `~/.xenon` JSON persistence, CLI, open socket     |
| `xenon_settings`   | Settings model                                    |
| `xenon_git`        | Git status model                                  |
| `xenon_finder`     | Ignore-respecting walk + fuzzy match              |
| `xenon_prose`      | Markdown prose mode                               |
| `xenon_worklist`   | Shared content-keyed workspace worklist           |
| `xenon_term`       | Terminal holders and the client API               |
| `xenon_phone`      | Phone server: remote HTTP, WebSocket, pairing     |
| `xenon_eventcheck` | Compile-time GTK event-rule checker               |
| `ios/`             | Native iOS & iPadOS remote client (Swift 6/Bazel) |

Product: [`PRODUCT.md`](PRODUCT.md).

---

## Contributing

Issues and PRs that improve the multi-agent daily path are welcome. Prefer signal over
volume.

**Before you open a PR:** run `bin/check`. Read [`PRODUCT.md`](PRODUCT.md) before chrome
or positioning changes.

---

## License

[GPL-3.0-or-later](LICENSE) (SPDX).

---

**Xenon**: present but inert. The anti-IDE for people who run agents.
