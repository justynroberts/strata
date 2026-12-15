# Strata

A two-pane file manager for the Mac, built to be used instead of Finder.

- Two panes, tabs, five views: list, icons, columns, gallery and a space map
- F5 copies to the other pane and F6 moves. Cut, copy and paste work on any number of files, and so do drag and drop, pause, cancel, undo and redo
- A tray that collects files from different folders, then copies or moves them together
- Folders show what is inside them: colour bands for each kind of file, sized by the space they take
- ⌘K jumps to any folder or runs any command
- Search by name or content, with filters such as `kind:image size:>10mb date:<7d`
- Favourites, tags, recents, servers, git status
- Opens your terminal in the current folder (Ghostty, iTerm, Warp, kitty, WezTerm, Alacritty, Terminal)
- Health: disk wear and temperature, processor, memory, battery, and space you can get back
- Ask AI to sort or rename files. It proposes, you tick what to apply, and ⌘Z puts it back. Uses Claude with your own key, the model built into macOS, or Ollama
- Updates itself from GitHub Releases, after checking the download is signed and notarised
- Batch rename, duplicates, zip and extract, checksums, Quick Look

## Build

Needs Xcode 26, macOS 14 or later and Apple silicon.

```bash
make app
open build/Strata.app
```

macOS keeps some folders private, the Trash among them. To let Strata show them, turn it on in System Settings under Privacy & Security, Full Disk Access.

The F keys need `fn` unless "Use F1, F2, etc. keys as standard function keys" is on in Keyboard settings. The bar along the bottom of the window does the same things with a click.

## Release

`make release-check V=0.2.0` does everything except publish. `scripts/release.sh 0.2.0` publishes, and every copy of Strata then offers the update.

MIT licence. Made by [FintonLabs](https://fintonlabs.com).
