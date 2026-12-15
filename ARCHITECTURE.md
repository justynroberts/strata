# Architecture

Strata is a two-pane file manager for macOS 14 and later. Swift, AppKit for the file views, SwiftUI for everything around them, no third-party packages.

## Commands

```bash
make help                          # everything below, and more
swift build                        # debug build
swift test                         # core tests
swift test --filter FileOpsTests   # one suite; add /testName for one test
make ui-check                      # drives the real app against a throwaway folder
scripts/ui-check.sh /tmp/shots     # the same, saving a screenshot of each screen
make app                           # signed release build in build/Strata.app
```

`ui-check` opens a window and takes the keyboard for about two minutes. It puts the clipboard back and removes its own files from the Trash when it finishes.

## Layout

- `Sources/StrataCore` has no interface code. Everything that touches a disk lives here and is tested.
- `Sources/Strata/Model` holds state: `AppState` (shared), `WindowModel` (one per window, with two `Pane`s), `BrowserTab` (one folder), `Assistant` (AI), `Actions` (the only place that starts a file operation).
- `Sources/Strata/Browser` has the views of files. `Sources/Strata/Panels` has the sheets, side panels, Health and Settings.

## Rules that hold it together

**One list of commands.** `Cmd` in `Commands.swift` has every command with its title, symbol, key, enabled test and action. Menus, the palette, context menus and the key bar all read it. Add a command there and nowhere else.

**One way to change a file.** Views call `Actions`, which calls `FileOps` on a background task. Every operation returns an `UndoRecord`, and undoing returns the record that redoes it. Never call `FileManager` to change something from a view.

**Quitting waits.** An operation without a progress row must count itself in `AppState.working`, or quitting and updates can interrupt it.

**Never act on what can not be seen.** After an `await`, do not read `w.tab` again to set a selection: capture the tab first and check the person has not moved on. Rows in the palette must match the text typed.

**Nothing is overwritten in place.** A copy is written to a `.strata-partial-*` name beside its destination and renamed when complete. A file being replaced goes to the Trash first, so undo can bring it back. A move between disks removes the original only after the copy is finished.

**AI proposes, the person decides.** A provider returns JSON that becomes a `FilePlan`. Each step is checked against the folder: names that do not exist, paths that leave the folder and clashes are refused. The person ticks what to apply, trash steps start unticked, and the plan then runs through `FileOps` like anything else.

**Colour means a kind of file.** `FileKind` to colour is in `Theme`. Sizes by kind come from `FolderScanner` through `StatsStore`.

## Things that will catch you out

- No SwiftPM resources. They generate `Bundle.module`, which holds this machine's `.build` path and crashes elsewhere. `scripts/bundle.sh` copies files in, and fails if the app contains a local path.
- `BrowserTab.revision` is what tells the AppKit views to reload. Change `shown` without bumping it and nothing redraws.
- File views must register through `WindowModel.adopt`, or keyboard focus is lost when the view changes.
- Starting an FSEvents stream can block for 200 ms, so `Watcher` does it on its own queue.
- A menu key equivalent with Shift only matches a real key code. `Driver` builds its events from `CGEvent` for that reason.
- Spotlight can hang while it is indexing. Every query has an 8 second limit.
- Folder scans never open iCloud files that are not on this Mac.
- `Driver.swift` is inside `#if DEBUG`. It must not reach a release build, and `bundle.sh` checks.
- Claude requests use raw HTTP because there is no Swift SDK. They ask for the server-side refusal fallback. The key is in the Keychain.

## Updates and releases

`Updater` asks GitHub for the latest release of the repo named in `StrataUpdateRepo` (written by `bundle.sh`), on launch and hourly. The repo must be public, because GitHub answers 404 for a private one and the app treats that as "nothing published". A debug build has no repo set and never checks.

An update is installed only if it has this app's identifier, the same signing team, a notarisation macOS accepts and the version the release claims. `scripts/release.sh` is the only thing that publishes; building never does.
