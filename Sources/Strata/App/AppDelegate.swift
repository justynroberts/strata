// MIT License - Copyright (c) fintonlabs.com
import AppKit
import Quartz
import StrataCore
import SwiftUI

final class BrowserWindow: NSWindow {
    var model: WindowModel!
    override func acceptsPreviewPanelControl(_ p: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ p: QLPreviewPanel!) { p.dataSource = QuickLook.shared; p.delegate = QuickLook.shared }
    override func endPreviewPanelControl(_ p: QLPreviewPanel!) { p.dataSource = nil; p.delegate = nil }
    /// Traffic lights line up with the 46-point toolbar rather than the system title bar.
    func placeLights() {
        for (i, b) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let v = standardWindowButton(b), let s = v.superview else { continue }
            v.setFrameOrigin(NSPoint(x: 14 + CGFloat(i) * 20, y: s.bounds.height - 23 - v.frame.height / 2))
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    static let shared = AppDelegate()
    private var settings: NSWindow?
    private var opened = false

    var current: WindowModel? { ((NSApp.keyWindow as? BrowserWindow) ?? (NSApp.mainWindow as? BrowserWindow) ?? NSApp.orderedWindows.lazy.compactMap { $0 as? BrowserWindow }.first)?.model }

    func applicationWillFinishLaunching(_ n: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = buildMenu()
        // "Show in Finder" arrives as misc/mvis when Strata is the file viewer.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(revealEvent(_:reply:)), forEventClass: AEEventClass(0x6D69_7363), andEventID: AEEventID(0x6D76_6973))
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        if !opened { newWindow(nil) }
        NSApp.activate()
        Updater.shared.start()
        #if DEBUG
        Driver.startIfAsked()
        #endif
    }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows v: Bool) -> Bool { if !v { newWindow(nil) }; return true }
    /// An undo or a trip to the Trash is short, and stopping half way would be worse than waiting.
    private func quitWhenIdle() {
        if AppState.shared.working == 0 { NSApp.reply(toApplicationShouldTerminate: true) }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.quitWhenIdle() } }
    }
    func applicationWillTerminate(_ n: Notification) { SFTPPool.shared.closeAll(); Updater.shared.reopenIfUpdated() }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        current?.saveSession()
        let jobs = AppState.shared.jobs
        guard !jobs.isEmpty else { if AppState.shared.idle { return .terminateNow }; quitWhenIdle(); return .terminateLater }
        let al = NSAlert(); al.messageText = "\(Fmt.count(jobs.count, "job")) still running"; al.informativeText = "Quitting stops it. Files already copied stay where they are."
        al.addButton(withTitle: "Keep Going"); al.addButton(withTitle: "Quit Anyway")
        if al.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        jobs.forEach { $0.job.cancel() }
        // Let each job remove its half-written file before the process goes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.quitWhenIdle() }
        return .terminateLater
    }

    func application(_ a: NSApplication, open urls: [URL]) { for u in urls where u.isFileURL { show(u, reveal: false) } }
    @objc private func revealEvent(_ e: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let d = e.paramDescriptor(forKeyword: keyDirectObject) else { return }
        let list = d.numberOfItems > 0 ? (1...d.numberOfItems).compactMap { d.atIndex($0) } : [d]
        for x in list { if let u = x.fileURLValue { show(u, reveal: true) } }
        NSApp.activate()
    }
    private func show(_ u: URL, reveal: Bool) {
        let f = FileItem(url: u)
        let inside = !reveal && f?.isBrowsable == true
        let l = Location.folder(inside ? u.path : u.deletingLastPathComponent().path)
        if let w = current { w.pane.open(l, select: inside ? nil : u.path); w.window?.makeKeyAndOrderFront(nil) }
        else { let w = newWindow(l); if !inside { w.tab.selection = [u.path]; w.tab.reveal = u.path } }
    }

    @discardableResult func newWindow(_ l: Location?) -> WindowModel {
        opened = true
        let m = WindowModel(l)
        let w = BrowserWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 820), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.model = m; m.window = w
        w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.title = "Strata"
        w.isReleasedWhenClosed = false; w.backgroundColor = Theme.NS.bg; w.minSize = NSSize(width: 900, height: 480)
        w.delegate = self
        let h = NSHostingView(rootView: RootView(w: m)); h.sizingOptions = []
        w.contentView = h
        if AppState.shared.windows.isEmpty { w.center(); if defaults === UserDefaults.standard { w.setFrameAutosaveName("main") } }
        else if let o = current?.window { w.setFrameTopLeftPoint(NSPoint(x: o.frame.minX + 24, y: o.frame.maxY - 24)) }
        AppState.shared.windows.append(m)
        w.makeKeyAndOrderFront(nil)
        w.placeLights()
        DispatchQueue.main.async { w.placeLights(); m.focusPane() }
        return m
    }
    func windowDidResize(_ n: Notification) { (n.object as? BrowserWindow)?.placeLights() }
    func windowDidBecomeKey(_ n: Notification) { (n.object as? BrowserWindow)?.placeLights() }
    func windowDidExitFullScreen(_ n: Notification) { (n.object as? BrowserWindow)?.placeLights() }
    func windowWillClose(_ n: Notification) {
        guard let w = n.object as? BrowserWindow else { return }
        w.model.saveSession(); w.model.assistant.stop()
        AppState.shared.windows.removeAll { $0 === w.model }
    }

    @objc func showSettings() {
        if settings == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "Settings"; w.styleMask = [.titled, .closable]; w.titlebarAppearsTransparent = true; w.backgroundColor = Theme.NS.bg; w.isReleasedWhenClosed = false; w.center(); settings = w
        }
        settings?.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    @objc func showAbout() { current?.about = true }
    @objc func checkUpdates() { Updater.shared.checkNow(current ?? newWindow(nil)) }

    // MARK: Menus

    private func buildMenu() -> NSMenu {
        let bar = NSMenu()
        func sub(_ t: String) -> NSMenu { let i = NSMenuItem(), m = NSMenu(title: t); i.submenu = m; bar.addItem(i); return m }
        let a = sub("Strata")
        a.addItem(withTitle: "About Strata", action: #selector(showAbout), keyEquivalent: "").target = self
        a.addItem(withTitle: "Check for Updates…", action: #selector(checkUpdates), keyEquivalent: "").target = self
        a.addItem(.separator())
        a.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        a.addItem(.separator())
        let s = NSMenuItem(title: "Services", action: nil, keyEquivalent: ""), sm = NSMenu(); s.submenu = sm; NSApp.servicesMenu = sm; a.addItem(s)
        a.addItem(.separator())
        a.addItem(withTitle: "Hide Strata", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        a.addItem(withTitle: "Quit Strata", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for (t, cmds) in Cmd.menus {
            let m = sub(t)
            for c in cmds {
                guard let c else { m.addItem(.separator()); continue }
                let i = NSMenuItem(title: c.info.title, action: #selector(run(_:)), keyEquivalent: c.info.key?.k ?? "")
                i.keyEquivalentModifierMask = c.info.key?.m ?? []
                i.representedObject = c.rawValue; i.target = self
                m.addItem(i)
                // Extra function keys that share a command.
                for (extra, n) in [(Cmd.quickLook, 3), (.newFolder, 7), (.trash, 8)] where extra == c {
                    let x = NSMenuItem(title: c.info.title, action: #selector(run(_:)), keyEquivalent: Cmd.f(n).k)
                    x.keyEquivalentModifierMask = []; x.representedObject = c.rawValue; x.target = self
                    x.isHidden = true; x.allowsKeyEquivalentWhenHidden = true; m.addItem(x)
                }
            }
        }
        let wm = sub("Window")
        wm.addItem(withTitle: "Minimise", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        wm.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = wm
        return bar
    }

    /// While text is being edited, editing shortcuts belong to the text.
    private static let textActions: [Cmd: Selector] = [
        .cut: #selector(NSText.cut(_:)), .copy: #selector(NSText.copy(_:)), .paste: #selector(NSText.paste(_:)), .selectAll: #selector(NSText.selectAll(_:)),
        .undo: Selector(("undo:")), .redo: Selector(("redo:")), .trash: #selector(NSResponder.deleteToBeginningOfLine(_:)), .up: #selector(NSResponder.moveToBeginningOfDocument(_:)),
    ]
    /// There is no key window for a moment while the app comes forward; the front browser stands in.
    private var keyed: NSWindow? { NSApp.keyWindow ?? current?.window }
    private var editor: NSTextView? { keyed?.firstResponder as? NSTextView }

    @objc private func run(_ i: NSMenuItem) {
        guard let c = (i.representedObject as? String).flatMap({ Cmd(rawValue: $0) }) else { return }
        if let t = editor, let s = Self.textActions[c] {
            if c == .undo { t.undoManager?.undo() } else if c == .redo { t.undoManager?.redo() } else { t.perform(s, with: nil) }
            return
        }
        guard let k = keyed as? BrowserWindow else {
            if c == .closeTab { NSApp.keyWindow?.performClose(nil) } else if c == .newWindow || current == nil { newWindow(nil) }
            else if c == .quickLook, let m = current { c.run(m) }
            return
        }
        c.run(k.model)
    }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        guard let c = (i.representedObject as? String).flatMap({ Cmd(rawValue: $0) }) else { return true }
        if editor != nil, Self.textActions[c] != nil { return true }
        guard let w = current else { return c == .newWindow }
        if c == .closeTab, w.pane.tabs.count == 1 { i.title = "Close Window" } else { i.title = c.title(w) }
        i.state = c.isOn(w) ? .on : .off
        // A palette or sheet on top owns the keyboard.
        if w.sheet != nil { return false }
        return c.enabled(w)
    }
}
