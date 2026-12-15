// MIT License - Copyright (c) fintonlabs.com
import AppKit
import Observation
import StrataCore

@MainActor @Observable
final class Pane: Identifiable {
    nonisolated let id = UUID()
    var tabs: [BrowserTab]
    var current = 0
    var tab: BrowserTab { tabs[min(current, tabs.count - 1)] }
    /// The AppKit view that should take the keyboard when this pane becomes active.
    @ObservationIgnored weak var focusView: NSView?
    init(_ l: [Location], current: Int = 0) { tabs = (l.isEmpty ? [.folder(NSHomeDirectory())] : l).map(BrowserTab.init); self.current = min(current, tabs.count - 1) }

    func open(_ l: Location, select: String? = nil) {
        let t = BrowserTab(l)
        if let s = select { t.selection = [s]; t.reveal = s }
        tabs.insert(t, at: current + 1); current += 1
    }
    func close(_ i: Int) {
        guard tabs.count > 1, tabs.indices.contains(i) else { return }
        tabs.remove(at: i)
        if current > i || current >= tabs.count { current = max(0, current - 1) }
    }
}

enum PaletteMode: Equatable { case all, go, send(move: Bool) }
enum Sheet: Identifiable, Equatable { case rename, duplicates, pattern, connect; var id: Self { self } }

@MainActor @Observable
final class WindowModel {
    var panes: [Pane]
    var active = 0
    var split: Bool { didSet { defaults.set(split, forKey: "split"); if !split { panes.swapAt(0, active); active = 0 } } }
    var sidebar: Bool { didSet { defaults.set(sidebar, forKey: "sidebar") } }
    var inspector: Bool { didSet { defaults.set(inspector, forKey: "inspector") } }
    var ask = false
    var tray = false
    var about = false
    var palette: PaletteMode?
    var sheet: Sheet?
    var notice: (text: String, undo: Bool)?
    var searchFocus = 0
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored let assistant = Assistant()
    @ObservationIgnored private var noticeTimer: DispatchWorkItem?

    var pane: Pane { panes[min(active, panes.count - 1)] }
    var tab: BrowserTab { pane.tab }
    var otherPane: Pane? { split ? panes[1 - active] : nil }
    var otherFolder: String? { otherPane?.tab.path }

    init(_ start: Location? = nil) {
        split = defaults.object(forKey: "split") as? Bool ?? true
        sidebar = defaults.object(forKey: "sidebar") as? Bool ?? true
        inspector = defaults.object(forKey: "inspector") as? Bool ?? false
        func saved(_ k: String) -> [Location] {
            (defaults.stringArray(forKey: k) ?? []).filter {
                // Asking about a server that has gone away can hang, so those tabs open and say so themselves.
                $0.hasPrefix("/Volumes/") || FileManager.default.fileExists(atPath: $0)
            }.map(Location.folder)
        }
        let h = NSHomeDirectory()
        if let s = start { panes = [Pane([s]), Pane([.folder(h)])] }
        else {
            let l = saved("leftTabs"), r = saved("rightTabs")
            panes = [Pane(l, current: defaults.integer(forKey: "leftCurrent")),
                     Pane(r.isEmpty ? [.folder(h + "/Downloads")] : r, current: defaults.integer(forKey: "rightCurrent"))]
        }
    }

    func saveSession() {
        for (p, k) in zip(panes, ["left", "right"]) {
            defaults.set(p.tabs.compactMap(\.path), forKey: k + "Tabs"); defaults.set(p.current, forKey: k + "Current")
        }
    }

    func activate(_ i: Int) { if active != i, panes.indices.contains(i) { active = i } }
    func focusPane() { if let v = pane.focusView, let w = window { w.makeFirstResponder(v) } }
    /// Called by a file view when it appears. Takes the keyboard only if nothing else has it.
    func adopt(_ v: NSView, _ t: BrowserTab) {
        guard let i = panes.firstIndex(where: { $0.tab === t }) else { return }
        panes[i].focusView = v
        guard i == active || !split, palette == nil, sheet == nil else { return }
        DispatchQueue.main.async { [weak v] in
            guard let v, let w = v.window, w.firstResponder === w else { return }
            w.makeFirstResponder(v)
        }
    }
    func switchPane() { guard split else { return }; active = 1 - active; focusPane() }

    func say(_ t: String, undo: Bool = false) {
        notice = (t, undo)
        noticeTimer?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.notice = nil } }
        noticeTimer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: w)
    }
}
