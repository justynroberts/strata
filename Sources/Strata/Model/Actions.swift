// MIT License - Copyright (c) fintonlabs.com
import AppKit
import StrataCore

/// Everything that changes files goes through here, so undo, errors and progress behave the same everywhere.
@MainActor
enum Actions {
    static var app: AppState { .shared }

    /// What was selected where when an operation began, to tell whether the person has moved on since.
    struct Before {
        let at = Date(); let tabs: [(tab: BrowserTab, path: String?, selection: Set<String>)]
        @MainActor init(_ w: WindowModel) { tabs = w.panes.map { ($0.tab, $0.tab.path, $0.tab.selection) } }
        /// Results may be selected only where nobody has touched anything, and never under the keyboard after a long wait.
        @MainActor func untouched(_ t: BrowserTab, _ w: WindowModel) -> Bool {
            guard let b = tabs.first(where: { $0.tab === t }), b.path == t.path, b.selection == t.selection else { return false }
            return Date().timeIntervalSince(at) < 1 || w.tab !== t
        }
    }

    static func finish(_ r: OpResult, _ w: WindowModel, said: String? = nil, select: Bool = true, before: Before? = nil) {
        app.push(r.record)
        for win in app.windows { for p in win.panes { p.tab.reload() } }
        if select, !r.produced.isEmpty {
            let dirs = Set(r.produced.map { $0.deletingLastPathComponent().path })
            for p in w.panes where p.tab.path.map(dirs.contains) == true && before?.untouched(p.tab, w) != false {
                p.tab.selection = Set(r.produced.map(\.path)); p.tab.reveal = r.produced.first?.path
            }
        }
        if !r.errors.isEmpty { alert(w, r.errors.count == 1 ? "One item had a problem" : "\(r.errors.count) items had problems", r.errors.prefix(8).joined(separator: "\n")) }
        else if let s = said, !r.record.steps.isEmpty || r.produced.contains(where: Remote.isRemote) || (r.record.label == "Move" && !r.produced.isEmpty) { w.say(s, undo: !r.record.steps.isEmpty) }
    }

    static func alert(_ w: WindowModel, _ title: String, _ text: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.alertStyle = .warning
        if let win = w.window { a.beginSheetModal(for: win) } else { a.runModal() }
    }
    static func confirm(_ w: WindowModel, _ title: String, _ text: String, _ buttons: [String], destructive: Bool = false) async -> Int {
        let a = NSAlert(); a.messageText = title; a.informativeText = text
        for (i, b) in buttons.enumerated() {
            let x = a.addButton(withTitle: b)
            if destructive, i == 0 { x.hasDestructiveAction = true }
            if b == "Cancel" { x.keyEquivalent = "\u{1b}" }
        }
        guard let win = w.window else { return a.runModal().rawValue - 1000 }
        return await withCheckedContinuation { c in a.beginSheetModal(for: win) { c.resume(returning: $0.rawValue - 1000) } }
    }

    // MARK: Copy and move

    static func transfer(_ sources: [URL], to dest: URL, move: Bool, _ w: WindowModel, after: (@MainActor (OpResult) -> Void)? = nil) {
        guard !sources.isEmpty else { return }
        // Selecting a folder and something inside it must not move the inner item twice.
        let paths = Set(sources.map(\.path))
        let top = sources.filter { s in
            var p = (s.path as NSString).deletingLastPathComponent
            while p != "/" && !p.isEmpty { if paths.contains(p) { return false }; p = (p as NSString).deletingLastPathComponent }
            return true
        }
        Task {
            var policy = ConflictPolicy.keepBoth
            let clash = await onOwnThread { FileOps.conflicts(top, in: dest) }
            if !clash.isEmpty {
                let dirs = Remote.isRemote(dest) || top.contains(where: Remote.isRemote) || clash.contains { u in (try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { $0.isDirectory == true && $0.isPackage != true } ?? false }
                let what = clash.count == 1 ? "“\(clash[0].lastPathComponent)” is already in \(Fmt.name(dest.path))" : "\(clash.count) of these are already in \(Fmt.name(dest.path))"
                let buttons = ["Keep Both"] + (dirs ? ["Merge"] : []) + ["Replace", "Skip", "Cancel"]
                let after = Remote.isRemote(dest) ? "Anything replaced is deleted from the server for good." : "Anything replaced goes to the Trash."
                let pick = await confirm(w, what, (dirs ? "Merge combines folders and replaces files with the same name. " : "") + after, buttons)
                switch buttons.indices.contains(pick) ? buttons[pick] : "Cancel" {
                case "Keep Both": policy = .keepBoth
                case "Merge": policy = .merge
                case "Replace": policy = .replace
                case "Skip": policy = .skip
                default: return
                }
            }
            let n = Fmt.count(top.count, "item")
            let job = FileJob(label: "\(move ? "Moving" : "Copying") \(top.count == 1 ? top[0].lastPathComponent : n)")
            let run = RunningJob(job, detail: "to \(Fmt.name(dest.path))")
            app.start(run)
            let chosen = policy, before = Before(w)
            let r = await onOwnThread { FileOps.transfer(top, to: dest, move: move, policy: chosen, job: job) }
            app.finish(run)
            finish(r, w, said: job.isCancelled ? "Stopped. \(Fmt.count(r.produced.count, "item")) already done." : "\(move ? "Moved" : "Copied") \(Fmt.count(r.produced.count, "item")) to \(Fmt.name(dest.path))", before: before)
            after?(r)
        }
    }

    static func background(_ label: String, _ w: WindowModel, said: String, _ work: @escaping @Sendable () throws -> OpResult) {
        let run = RunningJob(FileJob(label: label), detail: "")
        app.start(run)
        let before = Before(w)
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { try work() } }.value
            app.finish(run)
            switch r {
            case let .success(v): finish(v, w, said: said, before: before)
            case let .failure(e): alert(w, "\(label) didn’t work", e.localizedDescription)
            }
        }
    }

    // MARK: Clipboard

    static func copy(_ files: [FileItem], cut: Bool, _ w: WindowModel) {
        guard !files.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(files.map { $0.url as NSURL })
        app.cutPaths = cut ? Set(files.map(\.path)) : []
        app.cutChange = pb.changeCount
        w.say("\(cut ? "Cut" : "Copied") \(Fmt.count(files.count, "item")). Paste to put \(files.count == 1 ? "it" : "them") somewhere.")
    }
    static func urls(_ pb: NSPasteboard) -> [URL] {
        pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    static func paste(move: Bool, _ w: WindowModel) {
        guard let dest = w.tab.url else { return }
        let pb = NSPasteboard.general, list = urls(pb)
        if !list.isEmpty {
            let cut = !app.cutPaths.isEmpty && app.cutChange == pb.changeCount
            let here = cut ? list.filter { Remote.isRemote($0) || FileOps.exists($0) } : list
            transfer(here, to: dest, move: move || cut, w) { r in
                // Skipped and failed items stay cut. Anything copied in the meantime stays on the clipboard.
                guard cut, app.cutChange == pb.changeCount else { return }
                app.cutPaths = app.cutPaths.filter { p in Remote.isRemote(p) ? !r.finished.contains { $0.path == p } : FileOps.exists(URL(fileURLWithPath: p)) }
                if app.cutPaths.isEmpty { pb.clearContents() }
            }
        } else if let png = pb.data(forType: .png) ?? pb.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) {
            make(in: dest, w, said: "Saved the copied image here") { try FileOps.newFile(in: dest, name: "Pasted image.png", data: png) }
        } else if let s = pb.string(forType: .string), !s.isEmpty {
            make(in: dest, w, said: "Saved the copied text here") { try FileOps.newFile(in: dest, name: "Pasted text.txt", data: Data(s.utf8)) }
        }
    }

    /// Small changes are instant on a disk and happen at once. On a server they wait their turn off the main thread.
    static func make(in dir: URL, _ w: WindowModel, said: String? = nil, _ work: @escaping @Sendable () throws -> OpResult, then: (@MainActor (OpResult) -> Void)? = nil) {
        guard Remote.isRemote(dir) else { attempt(w) { let r = try work(); finish(r, w, said: said); then?(r) }; return }
        let before = Before(w); app.working += 1
        Task {
            let r = await onOwnThread { Result { try work() } }
            app.working -= 1
            switch r {
            case let .success(v): finish(v, w, said: said, before: before); then?(v)
            case let .failure(e): alert(w, "That didn’t work", e.localizedDescription)
            }
        }
    }

    /// Puts the new item's name up for editing. After a wait for a server, only if nobody has started doing something else.
    static func nameNew(_ r: OpResult, in t: BrowserTab, _ w: WindowModel) {
        guard let u = r.produced.first else { return }
        if Remote.isRemote(u), w.tab !== t || t.selection != [u.path] || w.sheet != nil || w.window?.firstResponder is NSText { return }
        t.renaming = u.path
    }

    static func attempt(_ w: WindowModel, _ f: () throws -> Void) {
        do { try f() } catch { alert(w, "That didn’t work", error.localizedDescription) }
    }

    // MARK: Trash

    static func trash(_ files: [FileItem], _ w: WindowModel) {
        guard !files.isEmpty else { return }
        if files.contains(where: \.isRemote) { deleteForever(files, w); return }
        let urls = files.map(\.url)
        let tab = w.tab, at = tab.path, gone = Set(files.map(\.path))
        let next = neighbour(of: files, in: tab)
        Task {
            app.working += 1
            let r = await Task.detached { FileOps.trash(urls) }.value
            app.working -= 1
            finish(r, w, said: "Moved \(Fmt.count(r.record.steps.count, "item")) to the Trash", select: false)
            // The person may have gone elsewhere by now. Only this list, and only if they picked nothing new.
            if r.errors.isEmpty, tab.path == at, tab.selection.isSubset(of: gone) { tab.selection = next.map { [$0] } ?? [] }
        }
    }
    static func neighbour(of files: [FileItem], in tab: BrowserTab) -> String? {
        let gone = Set(files.map(\.path))
        guard let i = tab.shown.lastIndex(where: { gone.contains($0.path) }) else { return nil }
        return (tab.shown[(i + 1)...].first { !gone.contains($0.path) } ?? tab.shown[..<i].last { !gone.contains($0.path) })?.path
    }
    static func deleteForever(_ files: [FileItem], _ w: WindowModel) {
        guard !files.isEmpty else { return }
        Task {
            let what = files.count == 1 ? "“\(files[0].name)”" : Fmt.count(files.count, "item")
            guard await confirm(w, "Delete \(what) for good?", files.contains(where: \.isRemote) ? "A server has no Trash, so this can’t be undone." : "This skips the Trash and can’t be undone.", ["Delete", "Cancel"], destructive: true) == 0 else { return }
            let urls = files.map(\.url)
            app.working += 1
            let errors = await onOwnThread { FileOps.delete(urls) }
            app.working -= 1
            finish(OpResult(record: UndoRecord(label: ""), errors: errors), w)
            if errors.isEmpty { w.say("Deleted \(what)") }
        }
    }

    /// One at a time: undoing an older step while a newer one is half undone would work on half a folder.
    static func undo(_ w: WindowModel, redo: Bool) {
        guard !app.undoing else { w.say("Still \(redo ? "redoing" : "undoing") the last one"); return }
        guard let r = redo ? app.redoStack.popLast() : app.undoStack.popLast() else { return }
        app.undoing = true; app.working += 1
        Task {
            let back = await onOwnThread { FileOps.undo(r) }
            app.undoing = false; app.working -= 1
            if !back.record.steps.isEmpty { if redo { app.undoStack.append(back.record) } else { app.redoStack.append(back.record) } }
            // What failed can be tried once more, for example after making room on the disk.
            if !back.failed.isEmpty, !r.retried {
                var again = UndoRecord(label: r.label, steps: back.failed); again.retried = true
                if redo { app.redoStack.append(again) } else { app.undoStack.append(again) }
            }
            for win in app.windows { for p in win.panes { p.tab.reload() } }
            if back.errors.isEmpty { w.say("\(redo ? "Redid" : "Undid") \(r.label)") }
            else { alert(w, "Some of that couldn’t be \(redo ? "redone" : "undone")", back.errors.prefix(8).joined(separator: "\n")) }
        }
    }

    // MARK: Opening

    static func open(_ files: [FileItem], _ w: WindowModel) {
        if files.count == 1, let f = files.first, f.isBrowsable { w.tab.go(.folder(f.isSymlink && !f.isRemote ? f.url.resolvingSymlinksInPath().path : f.path)); return }
        let far = files.filter { $0.isRemote && !$0.isBrowsable }
        if !far.isEmpty { openCopies(far, w) }
        for f in files.prefix(40) { if f.isBrowsable { w.pane.open(.folder(f.path)) } else if !f.isRemote { NSWorkspace.shared.open(f.url) } }
    }

    /// Files on a server open as copies. They are locked, because edits to them would never reach the server.
    static func openCopies(_ files: [FileItem], _ w: WindowModel) {
        let urls = files.prefix(10).map(\.url), job = FileJob(label: "Opening \(files.count == 1 ? files[0].name : Fmt.count(urls.count, "file"))"), run = RunningJob(job, detail: "")
        app.start(run)
        Task {
            let r = await onOwnThread { () -> Result<OpResult, Error> in
                Result {
                    let d = FileManager.default.temporaryDirectory.appendingPathComponent("Strata opened/\(UUID().uuidString)")
                    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
                    return FileOps.copiesToRead(urls, in: d, job: job)
                }
            }
            app.finish(run)
            switch r {
            case let .success(v):
                if job.isCancelled { return }
                for u in v.produced { NSWorkspace.shared.open(u) }
                if v.errors.isEmpty { w.say("Opened a copy to read. To change it, copy it to this Mac first.") } else { alert(w, "That didn’t open", v.errors.joined(separator: "\n")) }
            case let .failure(e): alert(w, "That didn’t open", e.localizedDescription)
            }
        }
    }

    // MARK: Cloud

    static func cloud(_ files: [FileItem], download: Bool, _ w: WindowModel) {
        let urls = files.filter { download ? $0.cloud == .away : $0.cloud == .here }.map(\.url)
        guard !urls.isEmpty else { return }
        Task {
            let errors = await Task.detached { urls.compactMap { u -> String? in
                do { if download { try FileManager.default.startDownloadingUbiquitousItem(at: u) } else { try FileManager.default.evictUbiquitousItem(at: u) }; return nil }
                catch { return "\(u.lastPathComponent): \(error.localizedDescription)" }
            } }.value
            for win in app.windows { for p in win.panes { p.tab.reload() } }
            if errors.isEmpty { w.say(download ? "Downloading \(Fmt.count(urls.count, "item"))" : "Removed the download of \(Fmt.count(urls.count, "item")). \(urls.count == 1 ? "It is" : "They are") still in the cloud.") }
            else { alert(w, download ? "Some of that couldn’t be downloaded" : "Some downloads couldn’t be removed", errors.prefix(8).joined(separator: "\n")) }
        }
    }

    // MARK: Searches

    static func ask(_ w: WindowModel, _ title: String, _ value: String, _ button: String, _ done: @escaping @MainActor (String) -> Void) {
        let a = NSAlert(), f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        a.messageText = title; f.stringValue = value; a.accessoryView = f; a.window.initialFirstResponder = f
        a.addButton(withTitle: button); a.addButton(withTitle: "Cancel")
        guard let win = w.window else { return }
        a.beginSheetModal(for: win) { r in
            let n = f.stringValue.trimmingCharacters(in: .whitespaces)
            if r == .alertFirstButtonReturn, !n.isEmpty { MainActor.assumeIsolated { done(n) } }
        }
    }
    static func saveSearch(_ w: WindowModel) {
        let t = w.tab
        guard !t.query.isEmpty, let p = t.path, !t.isRemote else { return }
        let q = t.query, s = t.scope.rawValue
        ask(w, "Name this search", q, "Save") { n in app.searches.append(SavedSearch(name: n, query: q, scope: s, folder: p)); w.say("Saved “\(n)” in the sidebar") }
    }

    static let terminals: [(name: String, id: String)] = [
        ("Ghostty", "com.mitchellh.ghostty"), ("iTerm", "com.googlecode.iterm2"), ("Warp", "dev.warp.Warp-Stable"),
        ("kitty", "net.kovidgoyal.kitty"), ("WezTerm", "com.github.wez.wezterm"), ("Alacritty", "org.alacritty"), ("Terminal", "com.apple.Terminal"),
    ]
    static var installedTerminals: [(name: String, id: String)] { terminals.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil } }
    static var terminal: (name: String, id: String) { 
        // Until one is chosen, the terminal already running is the one in use.
        installedTerminals.first { $0.id == app.terminal }
            ?? installedTerminals.first { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.id).isEmpty }
            ?? installedTerminals.first ?? terminals.last!
    }

    static func openTerminal(_ dir: URL, _ w: WindowModel) {
        let t = terminal
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: t.id) else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        // These take a folder as an argument; the others open one they are handed.
        switch t.id {
        case "com.github.wez.wezterm": cfg.arguments = ["start", "--cwd", dir.path]; cfg.createsNewApplicationInstance = true
        case "org.alacritty": cfg.arguments = ["--working-directory", dir.path]; cfg.createsNewApplicationInstance = true
        default:
            NSWorkspace.shared.open([dir], withApplicationAt: app, configuration: cfg) { _, e in
                if let e { DispatchQueue.main.async { alert(w, "\(t.name) didn’t open", e.localizedDescription) } }
            }
            return
        }
        NSWorkspace.shared.openApplication(at: app, configuration: cfg)
    }

    static func edit(_ files: [FileItem]) {
        let urls = files.filter { !$0.isDirectory }.map(\.url)
        guard !urls.isEmpty else { return }
        let id = app.editor.isEmpty ? "com.apple.TextEdit" : app.editor
        if let a = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { NSWorkspace.shared.open(urls, withApplicationAt: a, configuration: NSWorkspace.OpenConfiguration()) }
    }

    static func setTag(_ tag: String, _ files: [FileItem], _ w: WindowModel) {
        let on = !files.allSatisfy { $0.tags.contains(tag) }
        for f in files {
            var t = f.tags.filter { $0 != tag }
            if on { t.append(tag) }
            attempt(w) { try (f.url as NSURL).setResourceValue(t, forKey: .tagNamesKey) }
        }
        for p in w.panes { p.tab.reload() }
    }
}
