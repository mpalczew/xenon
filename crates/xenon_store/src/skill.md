---
name: xenon
description: Show the user a file with xenon open whenever they ask to see one ("open it", "show me"), never another editor. Read or update the workspace worklist, or set a workspace icon.
metadata:
  xenon_managed: true
  xenon_skill_version: 11
---

# Xenon

## Open a file

To show the user a file use `xenon open`.

```
xenon open path/to/file.rs:42
xenon open path/to/file.rs:42-80
xenon open --workspace other-project notes.md
```

- `--workspace <name|path>` opens it in another open workspace.
- Locations are 1-based: `:line`, `:line:col`, or `:start-end`.

## Worklist

When the user asks to capture, check, or update work, edit
`<workspace-root>/.xenon/worklist.md` directly and follow this template. An item there
is context, not permission to do the work.

```md
# Worklist

## Now

- [ ] Short title for one outcome that can be finished on its own
  - One detail per sub-bullet, indented two spaces.
- [x] A finished item, checked off

## Next

- [ ] Another open item
```

- Check off finished items and leave unfinished work open. Split an item that is only
  partly done.

## Workspace icon

Save workspace icons to `<workspace-root>/.xenon/icon.svg` or `.xenon/icon.png`.

- Reuse an existing app icon or favicon from the repo before creating a new one.
- For new SVGs, use a square `viewBox="0 0 64 64"`, a background fill, ~15% padding, and
  shapes legible at `22px` (no fine text or thin lines).
