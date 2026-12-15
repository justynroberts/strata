// MIT License - Copyright (c) fintonlabs.com
#if DEBUG
import AppKit
import Quartz
import StrataCore

/// Runs the real app from a script and checks what happened. Debug builds only.
/// STRATA_SCRIPT is a file with one step per line; see scripts/ui-check.sh.
@MainActor
enum Driver {
    static var failures = 0
    static func startIfAsked() {
        guard let f = ProcessInfo.processInfo.environment["STRATA_SCRIPT"], let s = try? String(contentsOfFile: f, encoding: .utf8) else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            let board = NSPasteboard.general, kept = (board.pasteboardItems ?? []).map { i in
                let c = NSPasteboardItem(); for t in i.types { if let d = i.data(forType: t) { c.setData(d, forType: t) } }; return c
            }
            for line in s.split(separator: "\n").map(String.init) where !line.hasPrefix("#") && !line.isEmpty { await step(line); noteTrash(under: (f as NSString).deletingLastPathComponent) }
            // Leave the Mac as it was: the clipboard back, and only the fixture's own files out of the Trash.
            board.clearContents(); if !kept.isEmpty { board.writeObjects(kept) }
            for u in binned { try? FileManager.default.removeItem(at: u) }
            print(failures == 0 ? "UI OK" : "UI FAILED: \(failures)"); fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }
    static var binned: Set<URL> = []
    static func noteTrash(under root: String) {
        guard root.count > 10 else { return }
        for r in AppState.shared.undoStack + AppState.shared.redoStack { for case let .trashed(original, inTrash) in r.steps where original.path.hasPrefix(root + "/") && inTrash.path.contains("/.Trash/") { binned.insert(inTrash) } }
    }
    static func expect(_ ok: Bool, _ line: String, _ got: String = "") { print("\(ok ? "ok  " : "FAIL") \(line) \(ok ? "" : "got: " + got)"); fflush(stdout); if !ok { failures += 1 } }

    static func step(_ line: String) async {
        let p = line.split(separator: " ", maxSplits: 1).map(String.init), arg = p.count > 1 ? p[1] : ""
        guard let w = AppDelegate.shared.current ?? AppState.shared.windows.first else { expect(false, line, "no window"); return }
        let t = w.tab
        switch p[0] {
        case "size": let n = arg.split(separator: "x").compactMap { Double($0) }; w.window?.setContentSize(NSSize(width: n[0], height: n[1])); w.window?.center()
        case "go": t.go(.folder(arg))
        case "other": w.otherPane?.tab.go(.folder(arg))
        case "pane": w.activate(Int(arg)!); w.focusPane()
        case "cmd": if let c = Cmd(rawValue: arg) { if c.enabled(w) { c.run(w) } else { expect(false, line, "disabled") } } else { expect(false, line, "no such command") }
        case "select": t.selection = Set(arg.split(separator: ",").compactMap { n in t.shown.first { $0.name == n }?.path })
        case "expand": if let f = t.shown.first(where: { $0.name == arg }) { t.expand(f.path); t.refilter() }
        case "query": t.query = arg
        case "scope": t.scope = SearchScope(rawValue: arg)!
        case "key": key(arg, w)
        case "type": for c in arg { NSApp.sendEvent(event(String(c), w)) }
        case "wait": try? await Task.sleep(for: .seconds(Double(arg)!))
        case "idle": for _ in 0..<100 where !AppState.shared.jobs.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }; try? await Task.sleep(for: .milliseconds(400))
        case "closeui": w.palette = nil; w.sheet = nil; w.ask = false; w.about = false
        case "plan":
            let raw = try! JSONDecoder().decode(FilePlan.Raw.self, from: Data(arg.utf8))
            w.assistant.plan = FilePlan(raw, folder: t.url!, names: Set(t.items.map(\.name)))
        case "press":
            // The frontmost sheet's button, by title.
            func find(_ v: NSView) -> NSButton? { if let b = v as? NSButton, b.title == arg { return b }; return v.subviews.lazy.compactMap(find).first }
            // A busy Mac can take seconds to put the question up.
            for _ in 0..<100 where w.window?.sheets.first?.contentView.flatMap(find) == nil { try? await Task.sleep(for: .milliseconds(100)) }
            if let b = w.window?.sheets.first?.contentView.flatMap(find) { b.performClick(nil) } else { expect(false, line, "no such button") }
        case "drop":
            // "name,name > folder name", or "> ." for the folder itself. Goes through the list's real drop code.
            let s = arg.components(separatedBy: " > "), v = w.pane.focusView as! FileTable.Outline
            let urls = s[0].split(separator: ",").map { n in URL(fileURLWithPath: n.hasPrefix("/") ? String(n) : t.path! + "/" + n) }
            let info = FakeDrag(urls), o = v.owner!
            let row = (0..<v.numberOfRows).first { (v.item(atRow: $0) as? FileTable.Node)?.item.name == s[1] }
            let item = row.flatMap { v.item(atRow: $0) }
            let op = o.outlineView(v, validateDrop: info, proposedItem: item, proposedChildIndex: -1)
            print("note drop is \(op == .move ? "move" : op == .copy ? "copy" : "refused")")
            if !op.isEmpty { _ = o.outlineView(v, acceptDrop: info, item: item, childIndex: -1) }
        case "previewing": expect((QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible) == (arg == "yes"), line)
        case "settings": AppDelegate.shared.showSettings(); try? await Task.sleep(for: .seconds(1))
            if let x = NSApp.windows.first(where: { $0.isVisible && $0 !== w.window && $0.title == "Settings" }) ?? NSApp.keyWindow {
                _ = try? await Task.detached { [n = x.windowNumber] in try Shell.run("/usr/sbin/screencapture", ["-x", "-o", "-l\(n)", arg]) }.value; x.close()
            }
        case "timed": let a = Date(); t.go(.folder(arg)); for _ in 0..<1000 where t.loading || t.items.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
            print("note \(t.items.count) items in \(Int(Date().timeIntervalSince(a) * 1000)) ms")
        case "mapped": let a = Date(); for _ in 0..<1200 where t.map == nil { try? await Task.sleep(for: .milliseconds(50)) }
            print("note map ready after \(Int(Date().timeIntervalSince(a) * 1000)) ms, \(t.map.map { Fmt.bytes($0.bytes) } ?? "none")")
        case "make": FileManager.default.createFile(atPath: arg, contents: Data("x".utf8))
        case "quick":
            // Expands a folder and fails if the window froze over it.
            let a = Date(); if let f = t.shown.first(where: { $0.name == arg }) { t.expand(f.path); t.refilter() }
            try? await Task.sleep(for: .milliseconds(60)); let ms = Int(Date().timeIntervalSince(a) * 1000)
            print("note \(arg) opened in \(ms) ms"); expect(ms < 1500, line, "\(ms) ms"); t.collapse(t.path! + "/" + arg); t.refilter()
        case "about": w.about = arg == "yes"
        case "ask": w.assistant.ask(arg, tab: t)
        case "answered":
            for _ in 0..<600 where w.assistant.busy { try? await Task.sleep(for: .milliseconds(100)) }
            print("note AI said: \(w.assistant.problem ?? w.assistant.plan.map { "\($0.reply) | " + $0.steps.map { "\($0.op) \($0.source?.lastPathComponent ?? "") -> \($0.target) [\($0.problem ?? "ok")]" }.joined(separator: "; ") } ?? "nothing")")
        case "provider": AISettings.shared.provider = Provider(rawValue: arg)!
        case "shot": await shot(arg, w)
        case "exists": expect(FileManager.default.fileExists(atPath: arg), line)
        case "holds": let x = arg.split(separator: " ", maxSplits: 1).map(String.init); expect((try? String(contentsOfFile: x[1], encoding: .utf8)) == x[0], line)
        case "missing": expect(!FileManager.default.fileExists(atPath: arg), line)
        case "loaded": for _ in 0..<300 where t.loading { try? await Task.sleep(for: .milliseconds(50)) }; try? await Task.sleep(for: .milliseconds(300)); expect(!t.loading && t.failure == nil, line, t.failure ?? "still loading")
        case "fails": for _ in 0..<300 where t.loading { try? await Task.sleep(for: .milliseconds(50)) }; expect(t.failure != nil, line, "no failure"); print("note failure: \(t.failure ?? "")")
        case "off": if let c = Cmd(rawValue: arg) { expect(!c.enabled(w), line, "enabled") }
        case "keepsearch": AppState.shared.searches.append(SavedSearch(name: arg, query: t.query, scope: t.scope.rawValue, folder: t.path!))
        case "runsearch": if let s = AppState.shared.searches.first(where: { $0.name == arg }) { t.run(s) } else { expect(false, line, "not saved") }
        case "answer": setenv("STRATA_ASKPASS_ANSWER", arg, 1)
        case "hangup": SFTPPool.shared.close(arg)
        case "sh": expect((try? Shell.run("/bin/sh", ["-c", arg])) != nil, line)
        case "asked": let n = ((try? String(contentsOfFile: ProcessInfo.processInfo.environment["STRATA_ASKPASS_LOG"] ?? "", encoding: .utf8)) ?? "").split(separator: "\n").count; expect(n == Int(arg), line, "\(n)")
        case "serverkey": let x = arg.split(separator: " ", maxSplits: 1).map(String.init); AppState.shared.serverKeys[x[0]] = x[1]
        case "server": AppState.shared.servers = [arg]
        case "recents": t.go(.recents)
        case "tagged": t.go(.tag(arg))
        case "searched":
            // Spotlight answers when it likes, so this waits for it and only insists that it ended.
            try? await Task.sleep(for: .milliseconds(400))
            for _ in 0..<200 where t.searching || t.loading { try? await Task.sleep(for: .milliseconds(50)) }
            print("note “\(t.query)” in \(t.scope.rawValue): \(t.shown.count) found"); expect(!t.searching && !t.loading, line, "still searching")
        case "shown": expect(t.shown.map(\.name).joined(separator: ",") == arg, line, t.shown.map(\.name).joined(separator: ","))
        case "selected": let s = t.selected.map(\.name).joined(separator: ","); expect(s == arg, line, s)
        case "at": expect(t.path == arg, line, t.path ?? "-")
        case "active": expect(w.active == Int(arg), line, "\(w.active)")
        case "focus": let r = String(describing: type(of: w.window!.firstResponder!)); expect(r.contains(arg), line, r)
        default: expect(false, line, "unknown step")
        }
        try? await Task.sleep(for: .milliseconds(250))
    }

    static func event(_ s: String, _ w: WindowModel, _ m: NSEvent.ModifierFlags = []) -> NSEvent {
        let codes: [String: UInt16] = ["\u{F700}": 126, "\u{F701}": 125, "\u{F702}": 123, "\u{F703}": 124, "\r": 36, "\t": 48, " ": 49, "\u{7f}": 51, "\u{1b}": 53, "Z": 6, "z": 6, "x": 7, "v": 9, "o": 31, "[": 33, "b": 11]
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.window!.windowNumber,
                         context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: codes[s] ?? 0)!
    }
    /// "down", "F5", "cmd+c": sent through the app like a real press, menus included.
    static func key(_ s: String, _ w: WindowModel) {
        var parts = s.split(separator: "+").map(String.init), m: NSEvent.ModifierFlags = []
        let k = parts.removeLast()
        for x in parts { m.insert(["cmd": .command, "shift": .shift, "opt": .option, "ctrl": .control][x]!) }
        let names = ["up": "\u{F700}", "down": "\u{F701}", "left": "\u{F702}", "right": "\u{F703}", "return": "\r", "tab": "\t", "space": " ", "delete": "\u{7f}", "esc": "\u{1b}"]
        let c = names[k] ?? (k.hasPrefix("F") && k.count > 1 ? Cmd.f(Int(k.dropFirst())!).k : m.contains(.shift) ? k.uppercased() : k)
        var e = event(c, w, m)
        // Letters with modifiers are built from the key code, so macOS itself works out the characters.
        let code: [String: CGKeyCode] = ["z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "o": 31, "[": 33]
        if !m.isEmpty, let n = code[k], let cg = CGEvent(keyboardEventSource: nil, virtualKey: n, keyDown: true) {
            cg.flags = CGEventFlags(rawValue: UInt64(m.rawValue)); if let real = NSEvent(cgEvent: cg) { e = real }
            if m.contains(.shift) { print("note \(s): chars \(e.characters ?? "-") / \(e.charactersIgnoringModifiers ?? "-")") }
        }
        if !m.isEmpty || k.hasPrefix("F"), NSApp.mainMenu!.performKeyEquivalent(with: e) { return }
        NSApp.sendEvent(e)
    }
    static func shot(_ path: String, _ w: WindowModel) async {
        let win = w.window!.sheets.first ?? w.window!
        _ = try? await Task.detached { [n = win.windowNumber] in try Shell.run("/usr/sbin/screencapture", ["-x", "-o", "-l\(n)", path]) }.value
        if !FileManager.default.fileExists(atPath: path), let v = win.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)); print("note cached render for \(path)")
        }
    }
}

final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    init(_ u: [URL]) { super.init(); draggingPasteboard.clearContents(); draggingPasteboard.writeObjects(u.map { $0 as NSURL }) }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic] }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to p: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for v: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using b: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
#endif
