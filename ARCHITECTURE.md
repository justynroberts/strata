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
scripts/sftp-check.sh              # the same, against a temporary ssh server on this Mac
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

**Servers are folders with impossible paths.** A folder on a server is `/sftp:/host/path`, which can't exist on a Mac, so code that forgets to ask `Remote.isRemote` finds nothing rather than a local file. `FileOps` sends those paths to `RemoteOps`. Listing one can block for as long as a password prompt, so never do it on the main thread. Commands that touch files directly belong in `Cmd.localOnly`.

**Only the outermost transfer finishes a job.** A finished `FileJob` ignores Cancel, so a helper that calls `finish()` early makes the rest uncancellable.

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

## SFTP

`SFTP.swift` speaks protocol version 3 over `/usr/bin/ssh -s host sftp`. Doing it through the Mac's ssh means keys, agents, jump hosts and known hosts work without any code here. When ssh needs a password it runs Strata itself as `SSH_ASKPASS` (`main.swift` checks `STRATA_ASKPASS` before anything else). That helper only shows the dialog. It asks the running app over a private socket (`Questions`), and each end checks the other's code signature: the app answers only its own helper, started by the ssh it launched. Nothing is answered by itself when the ssh settings start another program (`ProxyCommand`), since that program could start the helper too. What remains is someone who can already edit `~/.ssh/config`. Answers are filed in the Keychain under the server and ssh's exact question, are kept only once a connection works, and are dropped when one fails. For a chosen key only the path is kept.

macOS decomposes accented letters in URL paths and Linux servers compare bytes, so a connection remembers each name exactly as the server spelled it (`spelled`). Uploads go to a hidden name and are renamed into place. Downloads land in a `.strata-partial-` folder and then go through the ordinary local transfer, which gives them the same conflict rules and undo.
