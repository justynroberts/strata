// MIT License - Copyright (c) fintonlabs.com
import AppKit
import Quartz
import StrataCore

/// Behaviour shared by every file view: keys, menus, dragging and dropping.
@MainActor
final class Interaction {
    unowned let window: WindowModel
    let paneIndex: () -> Int
    let tab: BrowserTab
    init(_ w: WindowModel, tab: BrowserTab) {
        window = w; self.tab = tab
        paneIndex = { [weak w] in w?.panes.firstIndex { $0.tabs.contains { $0 === tab } } ?? 0 }
    }
    func activate() { window.activate(paneIndex()) }
    var isActive: Bool { window.active == paneIndex() || !window.split }

    private var typed = ""
    private var typedAt = Date.distantPast

    /// True when handled. Plain keys only; anything with ⌘ is a menu shortcut.
    func key(_ e: NSEvent, typeSelect: Bool = true) -> Bool {
        let m = e.modifierFlags.intersection([.command, .option, .control])
        guard m.isEmpty, let c = e.charactersIgnoringModifiers?.unicodeScalars.first else { return false }
        switch c {
        case " " where typed.isEmpty || Date().timeIntervalSince(typedAt) > 0.8: Cmd.quickLook.run(window); return true
        case "\r", "\u{3}":
            if AppState.shared.returnOpens || tab.selection.count > 1 { if Cmd.open.enabled(window) { Cmd.open.run(window) } } else { tab.renaming = tab.selected.first?.path }
            return true
        case "\t", "\u{19}": window.switchPane(); return true
        case "\u{7f}": if tab.path != nil, tab.path != "/" { tab.goUp() }; return true
        case "\u{1b}":
            if !tab.query.isEmpty { tab.query = "" } else { tab.selection = [] }
            return true
        default: break
        }
        guard typeSelect, c.properties.isAlphabetic || c.properties.numericType != nil || "._- ".unicodeScalars.contains(c) else { return false }
        let now = Date()
        typed = now.timeIntervalSince(typedAt) > 0.8 ? String(c) : typed + String(c)
        typedAt = now
        let q = typed.lowercased()
        if let hit = tab.shown.first(where: { $0.name.lowercased().hasPrefix(q) }) ?? tab.shown.first(where: { $0.name.lowercased().contains(q) }) {
            tab.selection = [hit.path]; tab.reveal = hit.path
        }
        return true
    }

    // MARK: Context menu

    func menu(clicked: FileItem?) -> NSMenu {
        activate()
        if let f = clicked { if !tab.selection.contains(f.path) { tab.selection = [f.path] } } else { tab.selection = [] }
        let m = NSMenu()
        m.autoenablesItems = false
        func add(_ c: Cmd) {
            guard c.enabled(window) else { return }
            m.addItem(MenuItem(c.title(window), symbol: c.info.symbol) { [window] in c.run(window) })
        }
        func sep() { if let l = m.items.last, !l.isSeparatorItem { m.addItem(.separator()) } }
        if clicked == nil {
            [.newFolder, .newFile, .paste].forEach(add); sep()
            [.terminal, .copyPath, .favourite].forEach(add); sep()
            [.calcSizes, .duplicates, .ask].forEach(add)
            return m
        }
        let sel = tab.selected
        [.open, .openTab].forEach(add)
        if let f = sel.first, !f.isBrowsable, !tab.isRemote { m.addItem(openWith(sel)) }
        [.quickLook, .edit].forEach(add); sep()
        [.cloudGet, .cloudDrop].forEach(add); sep()
        [.copyAcross, .moveAcross, .copyTo, .moveTo, .addTray].forEach(add); sep()
        [.cut, .copy, .copyPath].forEach(add); sep()
        add(sel.count > 1 ? .batchRename : .rename)
        [.duplicate, .link, .compress, .extract].forEach(add)
        if !tab.isRemote { m.addItem(tags(sel)) }; sep()
        if sel.contains(where: \.isBrowsable) { [.terminal, .favourite, .calcSizes].forEach(add); sep() }
        add(.share); sep()
        add(tab.isRemote ? .deleteNow : .trash)
        return m
    }

    private func openWith(_ sel: [FileItem]) -> NSMenuItem {
        let item = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let urls = sel.map(\.url)
        let fallback = NSWorkspace.shared.urlForApplication(toOpen: urls[0])
        for a in NSWorkspace.shared.urlsForApplications(toOpen: urls[0]).prefix(20) {
            let i = MenuItem(FileManager.default.displayName(atPath: a.path) + (a == fallback ? " (default)" : "")) {
                NSWorkspace.shared.open(urls, withApplicationAt: a, configuration: NSWorkspace.OpenConfiguration())
            }
            let icon = NSWorkspace.shared.icon(forFile: a.path); icon.size = NSSize(width: 16, height: 16); i.image = icon
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(MenuItem("Other…") { [window] in
            let p = NSOpenPanel(); p.directoryURL = URL(fileURLWithPath: "/Applications"); p.allowedContentTypes = [.application]
            p.beginSheetModal(for: window.window!) { r in
                if r == .OK, let a = p.url { NSWorkspace.shared.open(urls, withApplicationAt: a, configuration: NSWorkspace.OpenConfiguration()) }
            }
        })
        item.submenu = sub
        return item
    }

    static let tagNames = ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"]
    private func tags(_ sel: [FileItem]) -> NSMenuItem {
        let item = NSMenuItem(title: "Tags", action: nil, keyEquivalent: ""), sub = NSMenu()
        for t in Self.tagNames {
            let i = MenuItem(t) { [window] in Actions.setTag(t, sel, window) }
            i.state = sel.allSatisfy { $0.tags.contains(t) } ? .on : .off
            i.image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in Theme.NS.tag(t).setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill(); return true }
            sub.addItem(i)
        }
        item.submenu = sub
        return item
    }

    // MARK: Drag and drop

    /// Finder's rule: move within a disk, copy between disks, ⌥ copies, ⌘ moves.
    static func operation(_ info: NSDraggingInfo, to dest: String) -> NSDragOperation {
        let pb = info.draggingPasteboard
        let urls = Actions.urls(pb)
        if urls.isEmpty { return !Remote.isRemote(dest) && pb.canReadObject(forClasses: [NSFilePromiseReceiver.self]) ? .copy : [] }
        let d = URL(fileURLWithPath: dest)
        if urls.contains(where: { $0.path == dest || dest.hasPrefix($0.path + "/") }) { return [] }
        let mods = NSEvent.modifierFlags, mask = info.draggingSourceOperationMask
        if mods.contains(.option) { return .copy }
        if urls.allSatisfy({ $0.deletingLastPathComponent().path == dest }) { return [] }
        if mods.contains(.command) || sameDisk(urls[0], d) { return mask.contains(.move) ? .move : .copy }
        return .copy
    }
    static func drop(_ info: NSDraggingInfo, on dest: String, _ w: WindowModel) -> Bool {
        let op = operation(info, to: dest)
        guard !op.isEmpty else { return false }
        let urls = Actions.urls(info.draggingPasteboard), d = URL(fileURLWithPath: dest)
        if !urls.isEmpty { Actions.transfer(urls, to: d, move: op == .move, w); return true }
        // Attachments from Mail, pictures from Photos: files that don't exist until asked for.
        let promises = info.draggingPasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        for p in promises {
            p.receivePromisedFiles(atDestination: d, options: [:], operationQueue: promiseQueue) { url, err in
                DispatchQueue.main.async {
                    if let err { Actions.alert(w, "A dragged item didn’t arrive", err.localizedDescription) }
                    else { AppState.shared.push(UndoRecord(label: "Save", steps: [.created(url)])) }
                }
            }
        }
        return !promises.isEmpty
    }
    private static let promiseQueue = OperationQueue()
    static let dragTypes: [NSPasteboard.PasteboardType] = [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
}

final class MenuItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, symbol: String? = nil, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let s = symbol { image = NSImage(systemSymbolName: s, accessibilityDescription: nil) }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}

/// Name label that turns into an editor in place.
final class NameField: NSTextField, NSTextFieldDelegate {
    var commit: ((String?) -> Void)?
    private var original = ""
    private(set) var editing = false

    convenience init(size: CGFloat) {
        self.init(labelWithString: "")
        font = .systemFont(ofSize: size); textColor = Theme.NS.text
        lineBreakMode = .byTruncatingMiddle; cell?.truncatesLastVisibleLine = true
        delegate = self; focusRingType = .none
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    func begin(folder: Bool, commit: @escaping (String?) -> Void) {
        guard !editing, let w = window else { return }
        self.commit = commit; original = stringValue; editing = true
        isEditable = true; isSelectable = true; drawsBackground = true; backgroundColor = Theme.NS.side
        usesSingleLineMode = true
        w.makeFirstResponder(self)
        let base = folder ? stringValue : (stringValue as NSString).deletingPathExtension
        currentEditor()?.selectedRange = NSRange(location: 0, length: (base as NSString).length)
    }
    static func isEditing(in v: NSView) -> Bool {
        guard let t = v.window?.firstResponder as? NSTextView, t.isFieldEditor, let f = (t.delegate as AnyObject?) as? NameField else { return false }
        return f.editing && f.isDescendant(of: v)
    }
    private func end(_ v: String?) {
        guard editing else { return }
        editing = false
        isEditable = false; isSelectable = false; drawsBackground = false
        let c = commit; commit = nil
        c?(v == original ? nil : v)
    }
    func controlTextDidEndEditing(_ n: Notification) { let v = stringValue; end(v) }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        guard s == #selector(cancelOperation(_:)) else { return false }
        stringValue = original; end(nil); window?.makeFirstResponder(superview); return true
    }
}

extension Interaction {
    /// A drag that started in this app. SwiftUI drop targets can't see whether another app offered a copy only,
    /// so from elsewhere they copy unless Command is held.
    static var dragging = false
    static func moves(_ urls: [URL], to d: URL) -> Bool {
        let k = NSEvent.modifierFlags
        if k.contains(.option) { return false }
        if k.contains(.command) { return true }
        return dragging && urls.first.map { sameDisk($0, d) } == true
    }
    static func sameDisk(_ a: URL, _ b: URL) -> Bool {
        if Remote.isRemote(a) || Remote.isRemote(b) { return Remote.place(a.path)?.host == Remote.place(b.path)?.host }
        return FileOps.device(a) == FileOps.device(b)
    }
    func rename(_ f: FileItem, to name: String?, then focus: NSView?) {
        tab.renaming = nil
        if let n = name { let u = f.url; Actions.make(in: u, window) { try FileOps.rename(u, to: n) } }
        if let v = focus { v.window?.makeFirstResponder(v) }
    }
}

// MARK: Quick Look

@MainActor
final class QuickLook: NSObject, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    static let shared = QuickLook()
    private weak var w: WindowModel?
    private var items: [URL] = []

    func toggle(_ w: WindowModel) {
        self.w = w
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().orderOut(nil); return }
        items = w.tab.selected.map(\.url)
        guard !items.isEmpty else { return }
        QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
    }
    func selectionChanged(_ w: WindowModel) {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let p = QLPreviewPanel.shared(), p.isVisible, w === self.w else { return }
        let next = w.tab.selected.map(\.url)
        if next != items, !next.isEmpty { items = next; p.reloadData() }
    }
    func numberOfPreviewItems(in p: QLPreviewPanel!) -> Int { items.count }
    func previewPanel(_ p: QLPreviewPanel!, previewItemAt i: Int) -> QLPreviewItem! { items.indices.contains(i) ? items[i] as NSURL : nil }
    func previewPanel(_ p: QLPreviewPanel!, handle e: NSEvent!) -> Bool {
        // Arrow keys keep moving through the folder behind the preview.
        guard e.type == .keyDown, let v = w?.pane.focusView else { return false }
        v.keyDown(with: e); return true
    }
}
