// MIT License - Copyright (c) fintonlabs.com
import AppKit
import StrataCore

/// The one list of things the app can do. Menus, the palette, context menus and the key bar all read it.
enum Cmd: String, CaseIterable {
    case newWindow, newTab, closeTab, newFolder, newFile, open, openOther, openTab, quickLook, edit, rename, batchRename, duplicate, link, compress, extract, share
    case copyAcross, moveAcross, copyTo, moveTo, addTray, trash, deleteNow, emptyTrash
    case undo, redo, cut, copy, paste, pasteMove, selectAll, selectPattern, invert, copyPath, find
    case asList, asIcons, asColumns, asGallery, asMap, hidden, foldersFirst, sidebar, inspector, tray, split, swap, mirror, refresh, bigger, smaller, calcSizes
    case back, forward, up, palette, goTo, home, desktop, documents, downloads, applications, recents, health, otherPane, nextTab, prevTab, connect, favourite
    case ask, terminal, duplicates
    case saveSearch, cloudGet, cloudDrop

    struct Key { let k: String; let m: NSEvent.ModifierFlags; init(_ k: String, _ m: NSEvent.ModifierFlags = .command) { self.k = k; self.m = m } }
    static func f(_ n: Int) -> Key { Key(String(UnicodeScalar(UInt32(NSF1FunctionKey + n - 1))!), []) }

    var info: (title: String, symbol: String, key: Key?) {
        switch self {
        case .newWindow: return ("New Window", "macwindow.badge.plus", Key("n"))
        case .newTab: return ("New Tab", "plus.rectangle", Key("t"))
        case .closeTab: return ("Close Tab", "xmark", Key("w"))
        case .newFolder: return ("New Folder", "folder.badge.plus", Key("n", [.command, .shift]))
        case .newFile: return ("New File", "doc.badge.plus", Key("n", [.command, .option]))
        case .open: return ("Open", "arrow.up.forward.app", Key("o"))
        case .openOther: return ("Open in Other Pane", "rectangle.righthalf.inset.filled.arrow.right", Key("o", [.command, .option]))
        case .openTab: return ("Open in New Tab", "plus.rectangle.on.rectangle", Key("o", [.command, .shift]))
        case .quickLook: return ("Quick Look", "eye", Key("y"))
        case .edit: return ("Edit as Text", "square.and.pencil", Self.f(4))
        case .rename: return ("Rename", "pencil", Self.f(2))
        case .batchRename: return ("Rename Several…", "character.cursor.ibeam", Key("r", [.command, .shift]))
        case .duplicate: return ("Duplicate", "plus.square.on.square", Key("d"))
        case .link: return ("Make Link", "link", Key("l", [.command, .control]))
        case .compress: return ("Compress", "archivebox", nil)
        case .extract: return ("Extract", "shippingbox", nil)
        case .share: return ("Share…", "square.and.arrow.up", nil)
        case .copyAcross: return ("Copy to Other Pane", "arrow.right.doc.on.clipboard", Self.f(5))
        case .moveAcross: return ("Move to Other Pane", "arrow.right.square", Self.f(6))
        case .copyTo: return ("Copy To…", "doc.on.doc", Key("c", [.command, .shift]))
        case .moveTo: return ("Move To…", "folder", Key("m", [.command, .shift]))
        case .addTray: return ("Add to Tray", "tray.and.arrow.down", Key("b"))
        case .trash: return ("Move to Trash", "trash", Key("\u{8}"))
        case .deleteNow: return ("Delete Immediately…", "trash.slash", Key("\u{8}", [.command, .option]))
        case .emptyTrash: return ("Empty Trash…", "trash.circle", nil)
        case .undo: return ("Undo", "arrow.uturn.backward", Key("z"))
        case .redo: return ("Redo", "arrow.uturn.forward", Key("z", [.command, .shift]))
        case .cut: return ("Cut", "scissors", Key("x"))
        case .copy: return ("Copy", "doc.on.doc", Key("c"))
        case .paste: return ("Paste", "doc.on.clipboard", Key("v"))
        case .pasteMove: return ("Move Copied Items Here", "arrow.down.doc", Key("v", [.command, .option]))
        case .selectAll: return ("Select All", "checkmark.circle", Key("a"))
        case .selectPattern: return ("Select by Pattern…", "asterisk", Key("a", [.command, .option]))
        case .invert: return ("Invert Selection", "circle.lefthalf.filled", Key("i", [.command, .shift]))
        case .copyPath: return ("Copy Path", "point.topleft.down.to.point.bottomright.curvepath", Key("c", [.command, .option]))
        case .find: return ("Search", "magnifyingglass", Key("f"))
        case .asList: return ("List", "list.bullet", Key("1"))
        case .asIcons: return ("Icons", "square.grid.2x2", Key("2"))
        case .asColumns: return ("Columns", "rectangle.split.3x1", Key("3"))
        case .asGallery: return ("Gallery", "photo.on.rectangle", Key("4"))
        case .asMap: return ("Space Map", "square.grid.3x3.square", Key("5"))
        case .hidden: return ("Show Hidden Files", "eye.slash", Key(".", [.command, .shift]))
        case .foldersFirst: return ("Folders First", "folder", nil)
        case .sidebar: return ("Sidebar", "sidebar.left", Key("s", [.command, .option]))
        case .inspector: return ("Inspector", "sidebar.right", Key("i"))
        case .tray: return ("Tray", "tray", Key("b", [.command, .shift]))
        case .split: return ("Two Panes", "rectangle.split.2x1", Key("\\"))
        case .swap: return ("Swap Panes", "arrow.left.arrow.right", Key("u"))
        case .mirror: return ("Show This Folder in Other Pane", "equal.square", Key("=", [.command, .option]))
        case .refresh: return ("Refresh", "arrow.clockwise", Key("r"))
        case .bigger: return ("Bigger Icons", "plus.magnifyingglass", Key("="))
        case .smaller: return ("Smaller Icons", "minus.magnifyingglass", Key("-"))
        case .calcSizes: return ("Measure Folders", "ruler", nil)
        case .back: return ("Back", "chevron.left", Key("["))
        case .forward: return ("Forward", "chevron.right", Key("]"))
        case .up: return ("Enclosing Folder", "arrow.up", Key("\u{F700}"))
        case .palette: return ("Jump or Run…", "command", Key("k"))
        case .goTo: return ("Go to Folder…", "arrow.right.circle", Key("g", [.command, .shift]))
        case .home: return ("Home", "house", Key("h", [.command, .shift]))
        case .desktop: return ("Desktop", "menubar.dock.rectangle", Key("d", [.command, .shift]))
        case .documents: return ("Documents", "doc.text", nil)
        case .downloads: return ("Downloads", "arrow.down.circle", Key("l", [.command, .option]))
        case .applications: return ("Applications", "square.grid.2x2", Key("a", [.command, .shift]))
        case .recents: return ("Recents", "clock", Key("f", [.command, .shift]))
        case .health: return ("Mac Health", "waveform.path.ecg", Key("0"))
        case .otherPane: return ("Switch Pane", "rectangle.lefthalf.inset.filled", Key("\t", [.control, .option]))
        case .nextTab: return ("Next Tab", "chevron.right.square", Key("]", [.command, .shift]))
        case .prevTab: return ("Previous Tab", "chevron.left.square", Key("[", [.command, .shift]))
        case .connect: return ("Connect to Server…", "network", nil)
        case .favourite: return ("Add to Favourites", "star", Key("t", [.command, .control]))
        case .ask: return ("Ask AI", "sparkle.magnifyingglass", Key("j"))
        case .terminal: return ("Open in Terminal", "terminal", Key("t", [.command, .option]))
        case .duplicates: return ("Find Duplicates…", "square.on.square.dashed", nil)
        case .saveSearch: return ("Save This Search…", "bookmark", Key("s"))
        case .cloudGet: return ("Download from Cloud", "icloud.and.arrow.down", nil)
        case .cloudDrop: return ("Remove Download", "icloud.slash", nil)
        }
    }

    static let menus: [(String, [Cmd?])] = [
        ("File", [.newWindow, .newTab, .newFolder, .newFile, nil, .open, .openTab, .openOther, .quickLook, .edit, .terminal, nil,
                  .rename, .batchRename, .duplicate, .link, .compress, .extract, .share, nil,
                  .copyAcross, .moveAcross, .copyTo, .moveTo, .addTray, nil, .cloudGet, .cloudDrop, nil, .trash, .deleteNow, .emptyTrash, nil, .closeTab]),
        ("Edit", [.undo, .redo, nil, .cut, .copy, .paste, .pasteMove, .copyPath, nil, .selectAll, .selectPattern, .invert, nil, .find, .saveSearch]),
        ("View", [.asList, .asIcons, .asColumns, .asGallery, .asMap, nil, .split, .swap, .mirror, nil, .sidebar, .inspector, .tray, nil,
                  .hidden, .foldersFirst, nil, .bigger, .smaller, .calcSizes, .refresh]),
        ("Go", [.palette, .goTo, nil, .back, .forward, .up, nil, .home, .desktop, .documents, .downloads, .applications, .recents, nil, .health, .connect, nil,
                .otherPane, .nextTab, .prevTab, nil, .favourite]),
        ("Tools", [.ask, .duplicates]),
    ]

    @MainActor func title(_ w: WindowModel?) -> String {
        guard let w else { return info.title }
        switch self {
        case .terminal: return "Open in \(Actions.terminal.name)"
        case .undo: return AppState.shared.undoStack.last.map { "Undo \($0.label)" } ?? "Undo"
        case .redo: return AppState.shared.redoStack.last.map { "Redo \($0.label)" } ?? "Redo"
        case .favourite:
            let p = Cmd.folderTarget(w)
            return AppState.shared.favourites.contains { $0.path == p } ? "Remove from Favourites" : "Add to Favourites"
        case .copyAcross, .moveAcross:
            guard let o = w.otherFolder else { return info.title }
            return "\(self == .copyAcross ? "Copy" : "Move") to \(Fmt.name(o))"
        default: return info.title
        }
    }

    @MainActor func isOn(_ w: WindowModel) -> Bool {
        switch self {
        case .asList: return w.tab.mode == .list
        case .asIcons: return w.tab.mode == .icons
        case .asColumns: return w.tab.mode == .columns
        case .asGallery: return w.tab.mode == .gallery
        case .asMap: return w.tab.mode == .map
        case .hidden: return AppState.shared.showHidden
        case .foldersFirst: return AppState.shared.foldersFirst
        case .sidebar: return w.sidebar
        case .inspector: return w.inspector
        case .tray: return w.tray
        case .split: return w.split
        case .ask: return w.ask
        default: return false
        }
    }

    @MainActor static func folderTarget(_ w: WindowModel) -> String? {
        let s = w.tab.selected
        return s.count == 1 && s[0].isBrowsable ? s[0].path : w.tab.path
    }

    /// These read or change files directly, or would fetch whole folders from a server without saying so.
    static let localOnly: Set<Cmd> = [.quickLook, .edit, .batchRename, .link, .compress, .extract, .share, .asColumns, .asGallery, .asMap, .calcSizes, .terminal, .ask, .duplicates, .saveSearch]

    @MainActor func enabled(_ w: WindowModel) -> Bool {
        let t = w.tab, any = !t.selection.isEmpty, inFolder = t.path != nil
        if t.isRemote, Self.localOnly.contains(self) { return false }
        switch self {
        case .open, .quickLook, .duplicate, .compress, .copyTo, .moveTo, .addTray, .trash, .deleteNow, .cut, .copy, .share, .link: return any
        case .saveSearch: return !t.query.isEmpty && inFolder
        case .cloudGet: return t.selected.contains { $0.cloud == .away }
        case .cloudDrop: return t.selected.contains { $0.cloud == .here }
        case .edit: return t.selected.contains { !$0.isDirectory }
        case .rename: return any
        case .batchRename: return t.selection.count > 1
        case .extract: return t.selected.contains { Archive.canExtract($0.name) }
        case .openOther, .openTab: return t.selected.contains(where: \.isBrowsable)
        case .copyAcross: return any && w.otherFolder != nil
        case .moveAcross: return any && w.otherFolder != nil && w.otherFolder != t.path
        case .undo: return !AppState.shared.undoStack.isEmpty
        case .redo: return !AppState.shared.redoStack.isEmpty
        case .newFolder, .newFile, .asMap, .calcSizes, .terminal, .duplicates, .copyPath, .paste, .pasteMove, .ask, .favourite: return inFolder
        case .back: return t.canGoBack
        case .forward: return t.canGoForward
        case .up: return inFolder && t.path != "/"
        case .swap, .otherPane: return w.split
        case .mirror: return w.split && inFolder
        case .bigger, .smaller: return t.mode == .icons
        case .nextTab, .prevTab: return w.pane.tabs.count > 1
        default: return true
        }
    }

    @MainActor func run(_ w: WindowModel) {
        guard enabled(w) else { NSSound.beep(); return }
        let app = AppState.shared, t = w.tab, sel = t.selected
        func place(_ p: String) { t.go(.folder(p)); w.focusPane() }
        let home = NSHomeDirectory()
        switch self {
        case .newWindow: AppDelegate.shared.newWindow(t.path.map { .folder($0) })
        case .newTab: w.pane.open(t.path.map { .folder($0) } ?? .folder(home)); w.focusPane()
        case .closeTab: if w.pane.tabs.count > 1 { w.pane.close(w.pane.current) } else { w.window?.performClose(nil) }
        case .newFolder:
            let d = t.url!
            Actions.make(in: d, w, { try FileOps.newFolder(in: d) }) { r in Actions.nameNew(r, in: t, w) }
        case .newFile:
            let d = t.url!
            Actions.make(in: d, w, { try FileOps.newFile(in: d, name: "untitled.txt") }) { r in Actions.nameNew(r, in: t, w) }
        case .open: Actions.open(sel, w)
        case .openOther:
            guard let f = sel.first(where: \.isBrowsable) else { return }
            if !w.split { w.split = true }
            w.otherPane?.tab.go(.folder(f.path))
        case .openTab: for f in sel where f.isBrowsable { w.pane.open(.folder(f.path)) }
        case .quickLook: QuickLook.shared.toggle(w)
        case .edit: Actions.edit(sel)
        case .rename: if sel.count > 1, !t.isRemote { w.sheet = .rename } else { t.renaming = sel.first?.path }
        case .batchRename: w.sheet = .rename
        case .duplicate:
            let by = Dictionary(grouping: sel.map(\.url)) { $0.deletingLastPathComponent().path }
            for (d, u) in by { Actions.transfer(u, to: URL(fileURLWithPath: d), move: false, w) }
        case .link: Actions.finish(FileOps.symlink(sel.map(\.url), in: t.url ?? sel[0].url.deletingLastPathComponent()), w, said: "Made \(Fmt.count(sel.count, "link"))")
        case .compress:
            let u = sel.map(\.url), d = t.url ?? u[0].deletingLastPathComponent()
            Actions.background("Compressing \(Fmt.count(u.count, "item"))", w, said: "Compressed \(Fmt.count(u.count, "item"))") { try Archive.zip(u, in: d) }
        case .extract:
            for f in sel where Archive.canExtract(f.name) {
                let u = f.url
                Actions.background("Extracting \(f.name)", w, said: "Extracted \(f.name)") { try Archive.extract(u, in: u.deletingLastPathComponent()) }
            }
        case .share: if let v = w.pane.focusView { NSSharingServicePicker(items: sel.map(\.url)).show(relativeTo: v.visibleRect.insetBy(dx: v.visibleRect.width / 2 - 1, dy: 20), of: v, preferredEdge: .minY) }
        case .copyAcross: Actions.transfer(sel.map(\.url), to: URL(fileURLWithPath: w.otherFolder!), move: false, w)
        case .moveAcross: Actions.transfer(sel.map(\.url), to: URL(fileURLWithPath: w.otherFolder!), move: true, w)
        case .copyTo: w.palette = .send(move: false)
        case .moveTo: w.palette = .send(move: true)
        case .addTray: app.addToTray(sel.map(\.url)); w.tray = true
        case .trash: Actions.trash(sel, w)
        case .deleteNow: Actions.deleteForever(sel, w)
        case .emptyTrash:
            let bin = URL(fileURLWithPath: home + "/.Trash")
            Task {
                guard let list = try? DirectoryLoader.load(bin, showHidden: true) else {
                    Actions.alert(w, "macOS is keeping the Trash private", "Give Strata Full Disk Access in System Settings, then try again."); return
                }
                let files = list.filter { $0.name != ".DS_Store" }
                if files.isEmpty { w.say("The Trash is already empty") } else { Actions.deleteForever(files, w) }
            }
        case .undo: Actions.undo(w, redo: false)
        case .redo: Actions.undo(w, redo: true)
        case .cut: Actions.copy(sel, cut: true, w)
        case .copy: Actions.copy(sel, cut: false, w)
        case .paste: Actions.paste(move: false, w)
        case .pasteMove: Actions.paste(move: true, w)
        case .selectAll: t.selection = Set(t.shown.map(\.path))
        case .selectPattern: w.sheet = .pattern
        case .invert: t.selection = Set(t.shown.map(\.path)).subtracting(t.selection)
        case .copyPath:
            let p = (sel.isEmpty ? [t.path!] : sel.map(\.path)).map(Remote.spoken)
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(p.joined(separator: "\n"), forType: .string)
            w.say(p.count == 1 ? "Copied \(Fmt.path(p[0]))" : "Copied \(p.count) paths")
        case .find: w.searchFocus += 1
        case .asList: t.mode = .list
        case .asIcons: t.mode = .icons
        case .asColumns: t.mode = .columns
        case .asGallery: t.mode = .gallery
        case .asMap: t.mode = .map
        case .hidden: app.showHidden.toggle(); for x in app.windows { for p in x.panes { for b in p.tabs { b.load() } } }
        case .foldersFirst: app.foldersFirst.toggle(); for x in app.windows { for p in x.panes { p.tab.refilter() } }
        case .sidebar: w.sidebar.toggle()
        case .inspector: w.inspector.toggle()
        case .tray: w.tray.toggle()
        case .split: w.split.toggle()
        case .swap: w.panes.swapAt(0, 1)
        case .mirror: w.otherPane?.tab.go(t.location)
        case .refresh: t.load(); if t.mode == .map { t.loadMap(force: true) }
        case .bigger: t.iconSize = min(256, t.iconSize + 32)
        case .smaller: t.iconSize = max(48, t.iconSize - 32)
        case .calcSizes:
            StatsStore.shared.request(sel.filter(\.isBrowsable).isEmpty ? t.shown : sel, force: true)
        case .back: t.goBack(); w.focusPane()
        case .forward: t.goForward(); w.focusPane()
        case .up: t.goUp(); w.focusPane()
        case .palette: w.palette = .all
        case .goTo: w.palette = .go
        case .home: place(home)
        case .desktop: place(home + "/Desktop")
        case .documents: place(home + "/Documents")
        case .downloads: place(home + "/Downloads")
        case .applications: place("/Applications")
        case .recents: t.go(.recents)
        case .health: t.go(.health)
        case .otherPane: w.switchPane()
        case .nextTab: w.pane.current = (w.pane.current + 1) % w.pane.tabs.count; w.focusPane()
        case .prevTab: w.pane.current = (w.pane.current + w.pane.tabs.count - 1) % w.pane.tabs.count; w.focusPane()
        case .connect: w.sheet = .connect
        case .favourite: if let p = Cmd.folderTarget(w) { app.toggleFavourite(p) }
        case .ask: w.ask.toggle()
        case .terminal: if let p = Cmd.folderTarget(w) { Actions.openTerminal(URL(fileURLWithPath: p), w) }
        case .duplicates: w.sheet = .duplicates
        case .saveSearch: Actions.saveSearch(w)
        case .cloudGet: Actions.cloud(sel, download: true, w)
        case .cloudDrop: Actions.cloud(sel, download: false, w)
        }
    }

    /// "⇧⌘N", for menus the app draws itself.
    var shortcut: String {
        guard let k = info.key else { return "" }
        var s = ""
        if k.m.contains(.control) { s += "⌃" }; if k.m.contains(.option) { s += "⌥" }
        if k.m.contains(.shift) { s += "⇧" }; if k.m.contains(.command) { s += "⌘" }
        let v = Int(k.k.unicodeScalars.first!.value)
        if v >= NSF1FunctionKey, v <= NSF1FunctionKey + 11 { return s + "F\(v - NSF1FunctionKey + 1)" }
        return s + ([8: "⌫", 9: "⇥", NSUpArrowFunctionKey: "↑"][v] ?? k.k.uppercased())
    }
}
