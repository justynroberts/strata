// MIT License - Copyright (c) fintonlabs.com
import AppKit
import StrataCore
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Bindable var w: WindowModel
    @State private var width: CGFloat = 1200
    var app: AppState { .shared }
    var body: some View {
        // Files come first: with a side panel open in a small window, the sidebar steps aside.
        let panel: CGFloat = w.ask ? 321 : w.inspector ? 281 : 0
        let side = w.sidebar && width - panel - 213 >= 600
        let room = width - panel - (side ? 213 : 0)
        HStack(spacing: 0) {
            if side { Sidebar(w: w).frame(width: 212); Rectangle().fill(Theme.line).frame(width: 1) }
            VStack(spacing: 0) {
                Toolbar(w: w, side: side, room: room)
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack(spacing: 0) {
                    ForEach(Array(w.panes.prefix(w.split ? 2 : 1).enumerated()), id: \.element.id) { i, p in
                        if i > 0 { Rectangle().fill(Theme.lineStrong).frame(width: 1) }
                        PaneView(w: w, pane: p, index: i).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                if w.tray { TrayBar(w: w) }
                ForEach(app.jobs) { JobRow(run: $0) }
                Footer(w: w, room: room)
            }
            if w.ask { Rectangle().fill(Theme.line).frame(width: 1); AskPanel(w: w, a: w.assistant).frame(width: 320) }
            else if w.inspector { Rectangle().fill(Theme.line).frame(width: 1); Inspector(w: w).frame(width: 280) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg).foregroundStyle(Theme.text).font(.system(size: 13)).tint(Theme.accent)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .ignoresSafeArea()
        .overlay { if let m = w.palette { Palette(w: w, mode: m).ignoresSafeArea() } }
        .sheet(item: $w.sheet, onDismiss: { w.focusPane() }) { s in
            Group {
                switch s {
                case .rename: RenameSheet(w: w)
                case .duplicates: DuplicatesSheet(w: w)
                case .pattern: PatternSheet(w: w)
                case .connect: ConnectSheet(w: w)
                }
            }.background(Theme.surface).foregroundStyle(Theme.text).tint(Theme.accent)
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: Toolbar

struct Toolbar: View {
    @Bindable var w: WindowModel
    let side: Bool, room: CGFloat
    @FocusState private var searching: Bool
    @State private var hoverSearch = false
    var body: some View {
        let t = w.tab
        HStack(spacing: 4) {
            if !side { Color.clear.frame(width: 72) }
            IconButton(symbol: "sidebar.left", help: "Sidebar  ⌥⌘S", on: false) {
                // On, but squeezed out by a panel: the person wants it back, so the panel goes.
                if w.sidebar, !side { w.ask = false; w.inspector = false } else { w.sidebar.toggle() }
            }
            IconButton(symbol: "chevron.left", help: "Back  ⌘[") { Cmd.back.run(w) }.disabled(!t.canGoBack)
            IconButton(symbol: "chevron.right", help: "Forward  ⌘]") { Cmd.forward.run(w) }.disabled(!t.canGoForward)
            IconButton(symbol: "arrow.up", help: "Enclosing folder  ⌘↑") { Cmd.up.run(w) }.disabled(t.path == nil || t.path == "/")
            if room < 720 { IconButton(symbol: "command", help: "Jump or run  ⌘K") { w.palette = .all } }
            else { Button { w.palette = .all } label: {
                HStack(spacing: 6) {
                    Image(systemName: "command").font(.system(size: 11, weight: .medium))
                    Text("Jump or run…").font(.system(size: 12.5))
                    Spacer(minLength: 0)
                    Text("⌘K").font(.system(size: 11)).foregroundStyle(Theme.text3)
                }
                .foregroundStyle(Theme.text2).padding(.horizontal, 9).frame(height: 28).frame(minWidth: 90, maxWidth: 260)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
                .contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal, 6) }
            Spacer(minLength: 4)
            if room < 660 {
                Menu {
                    Picker("View", selection: Binding(get: { t.mode }, set: { t.mode = $0; w.focusPane() })) { ForEach(ViewMode.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol) } }.pickerStyle(.inline)
                } label: { Image(systemName: t.mode.symbol) }.menuStyle(.borderlessButton).fixedSize().help("View").accessibilityLabel("View").disabled(t.path == nil)
            } else { HStack(spacing: 0) {
                ForEach(ViewMode.allCases, id: \.self) { m in
                    IconButton(symbol: m.symbol, help: "\(m.title)  ⌘\(ViewMode.allCases.firstIndex(of: m)! + 1)", on: t.mode == m) { t.mode = m; w.focusPane() }
                }
            }.disabled(t.path == nil) }
            Rectangle().fill(Theme.line).frame(width: 1, height: 20).padding(.horizontal, 4)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.text3)
                TextField("Search", text: Binding(get: { t.query }, set: { t.query = $0 }))
                    .textFieldStyle(.plain).focused($searching)
                    .onSubmit { w.focusPane() }
                    .onExitCommand { t.query = ""; w.focusPane() }
                if t.searching { ProgressView().controlSize(.mini) }
                else if !t.query.isEmpty { Button { t.query = ""; w.focusPane() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.text3) }.buttonStyle(.plain).accessibilityLabel("Clear search") }
            }
            .padding(.horizontal, 8).frame(minWidth: 110, idealWidth: 190, maxWidth: 200).frame(height: 28)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(searching ? Theme.accent : Theme.line))
            .help("Try kind:image, size:>10mb, date:<7d, ext:pdf, tag:red").disabled(t.location == .health)
            IconButton(symbol: "rectangle.split.2x1", help: "Two panes  ⌘\\", on: w.split) { w.split.toggle() }
            IconButton(symbol: "tray", help: "Tray  ⇧⌘B", on: w.tray) { w.tray.toggle() }
            IconButton(symbol: "sparkle.magnifyingglass", help: "Ask AI  ⌘J", on: w.ask) { w.ask.toggle() }
            IconButton(symbol: "sidebar.right", help: "Inspector  ⌘I", on: w.inspector && !w.ask) { if w.ask { w.ask = false; w.inspector = true } else { w.inspector.toggle() } }
        }
        .padding(.horizontal, 8).frame(height: 46)
        .background(WindowDrag()).background(Theme.side)
        .onChange(of: w.searchFocus) { searching = true }
    }
}

/// Empty toolbar space drags the window and double-click zooms, as a title bar would.
struct WindowDrag: NSViewRepresentable {
    final class V: NSView {
        override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: e) } }
    }
    func makeNSView(context: Context) -> V { V() }
    func updateNSView(_ v: V, context: Context) {}
}

// MARK: Sidebar

struct Sidebar: View {
    let w: WindowModel
    var app: AppState { .shared }
    @State private var over: String?
    var body: some View {
        VStack(spacing: 0) {
            WindowDrag().frame(height: 46)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    heading("Favourites")
                    ForEach(Array(app.favourites.enumerated()), id: \.element.id) { i, f in
                        row(f.name, Self.symbol(f.path), .folder(f.path), drop: f.path)
                            .contextMenu {
                                Button("Open in New Tab") { w.pane.open(.folder(f.path)) }
                                Button("Open in Other Pane") { if !w.split { w.split = true }; w.otherPane?.tab.go(.folder(f.path)) }
                                Divider()
                                Button("Move Up") { app.favourites.swapAt(i, i - 1) }.disabled(i == 0)
                                Button("Move Down") { app.favourites.swapAt(i, i + 1) }.disabled(i == app.favourites.count - 1)
                                Divider()
                                Button("Remove from Favourites") { app.toggleFavourite(f.path) }
                            }
                    }
                    addHere
                    if !app.searches.isEmpty { heading("Searches") }
                    ForEach(app.searches) { s in
                        SideRow(title: s.name, symbol: "magnifyingglass", on: w.tab.query == s.query && w.tab.path == s.folder && w.tab.scope.rawValue == s.scope, over: false) {
                            if NSEvent.modifierFlags.contains(.command) { w.pane.open(.folder(s.folder)) }
                            w.tab.run(s); w.focusPane()
                        }
                        .help("\(s.query), in \(s.scope == SearchScope.everywhere.rawValue ? "this Mac" : Fmt.path(s.folder))")
                        .contextMenu {
                            Button("Open in New Tab") { w.pane.open(.folder(s.folder)); w.tab.run(s) }
                            Button("Rename…") { Actions.ask(w, "Rename this search", s.name, "Rename") { n in if let i = app.searches.firstIndex(where: { $0.id == s.id }) { app.searches[i].name = n } } }
                            Divider()
                            Button("Remove Search") { app.searches.removeAll { $0.id == s.id } }
                        }
                    }
                    if !app.servers.isEmpty { heading("Servers") }
                    ForEach(app.servers, id: \.self) { s in
                        row(Remote.place(s)?.host ?? s, "server.rack", .folder(s), drop: s).help(Fmt.path(s))
                            .contextMenu {
                                Button("Open in New Tab") { w.pane.open(.folder(s)) }
                                Button("Disconnect") { disconnect(s) }
                                Divider()
                                Button("Forget Saved Key and Password") { forget(s); w.say("Forgot how to sign in to \(Remote.place(s)?.host ?? "it")") }
                                Button("Remove Server") { disconnect(s); forget(s); app.servers.removeAll { $0 == s } }
                            }
                    }
                    heading("This Mac")
                    if let c = Self.iCloud { row("iCloud Drive", "icloud", .folder(c), drop: c) }
                    row("Recents", "clock", .recents)
                    row("Health", "waveform.path.ecg", .health)
                    row("Trash", "trash", .folder(NSHomeDirectory() + "/.Trash"), trash: true)
                        .contextMenu { Button("Empty Trash…") { Cmd.emptyTrash.run(w) } }
                    heading("Disks")
                    ForEach(app.volumes) { v in VolumeRow(v: v, w: w, on: w.tab.location == .folder(v.path)) }
                    heading("Tags")
                    HStack(spacing: 3) {
                        ForEach(Interaction.tagNames, id: \.self) { t in
                            Button { w.tab.go(.tag(t)) } label: {
                                Circle().fill(Color(Theme.NS.tag(t))).frame(width: 11, height: 11).frame(width: 22, height: 22)
                                    .background(w.tab.location == .tag(t) ? Theme.selectIdle : .clear, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                            }.buttonStyle(.plain).help("Tagged \(t)").accessibilityLabel("Tagged \(t)")
                        }
                    }.padding(.horizontal, 3)
                }.padding(.horizontal, 8).padding(.bottom, 12)
            }.scrollIndicators(.never)
        }.background(Theme.side)
    }
    /// Nil when iCloud Drive is off on this Mac.
    static let iCloud: String? = {
        let p = NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs"
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }()
    /// The key file itself stays where it is.
    private func forget(_ s: String) {
        guard let h = Remote.place(s)?.host else { return }
        app.serverKeys[h] = nil; ServerSecrets.forget(h)
    }
    /// Anything still copying would be cut off, so that has to finish or be stopped first.
    private func disconnect(_ s: String) {
        guard let h = Remote.place(s)?.host else { return }
        guard app.idle else { w.say("Wait for the copying to finish first"); return }
        for x in app.windows { for p in x.panes { for t in p.tabs where t.path.flatMap(Remote.place)?.host == h { t.go(.folder(NSHomeDirectory())) } } }
        Task.detached { SFTPPool.shared.close(h) }
    }
    static func symbol(_ p: String) -> String {
        if Remote.isRemote(p) { return "server.rack" }
        let h = NSHomeDirectory()
        switch p {
        case h: return "house"; case h + "/Desktop": return "menubar.dock.rectangle"; case h + "/Documents": return "doc.text"
        case h + "/Downloads": return "arrow.down.circle"; case h + "/Pictures": return "photo"; case h + "/Movies": return "film"
        case h + "/Music": return "music.note"; case "/Applications": return "square.grid.2x2"
        default: return "folder"
        }
    }
    private func heading(_ s: String) -> some View { Text(s).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.text3).padding(.leading, 8).padding(.top, 12).padding(.bottom, 3) }
    private var addHere: some View {
        let p = w.tab.path, can = p != nil && !app.favourites.contains { $0.path == p }
        return Group {
            if can {
                Button { app.toggleFavourite(p!) } label: {
                    Label("Add \(Fmt.name(p!))", systemImage: "plus").font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading).frame(height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Keep this folder in the sidebar")
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            for u in urls where u.hasDirectoryPath && !app.favourites.contains(where: { $0.path == u.path }) { app.toggleFavourite(u.path) }
            return true
        }
    }
    private func row(_ title: String, _ symbol: String, _ l: Location, drop: String? = nil, trash: Bool = false) -> some View {
        SideRow(title: title, symbol: symbol, on: w.tab.location == l, over: over == title) {
            if NSEvent.modifierFlags.contains(.command) { w.pane.open(l) } else { w.tab.go(l) }
            w.focusPane()
        }
        .onDrop(of: drop != nil || trash ? [.fileURL] : [], isTargeted: Binding(get: { over == title }, set: { over = $0 ? title : over == title ? nil : over })) { _ in
            let urls = Actions.urls(NSPasteboard(name: .drag))
            if trash { guard Interaction.dragging else { return false }; Actions.trash(urls.compactMap { FileItem(url: $0) }, w) }
            else if let d = drop {
                let dest = URL(fileURLWithPath: d)
                Actions.transfer(urls, to: dest, move: Interaction.moves(urls, to: dest), w)
            }
            return true
        }
    }
}

struct SideRow: View {
    let title: String, symbol: String, on: Bool, over: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 13)).frame(width: 18).foregroundStyle(on ? Theme.accent : Theme.text2)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 27)
            .background(on ? Theme.selectIdle : hover ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(over ? Theme.accent : .clear, lineWidth: 2)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

struct VolumeRow: View {
    let v: Volume, w: WindowModel, on: Bool
    @State private var hover = false
    var body: some View {
        let used = v.total > 0 ? 1 - Double(v.free) / Double(v.total) : 0
        HStack(spacing: 0) {
            Button { w.tab.go(.folder(v.path)); w.focusPane() } label: {
                HStack(spacing: 8) {
                    Image(systemName: v.local ? (v.ejectable ? "externaldrive" : "internaldrive") : "network").font(.system(size: 13)).frame(width: 18).foregroundStyle(on ? Theme.accent : Theme.text2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(v.name).lineLimit(1)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Theme.raised)
                                Rectangle().fill(used > 0.92 ? Theme.danger : used > 0.85 ? Theme.warn : Theme.text3).frame(width: g.size.width * used)
                            }
                        }.frame(height: 3)
                        Text("\(Fmt.bytes(v.free)) free").font(.system(size: 11)).foregroundStyle(Theme.text3)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if v.ejectable {
                IconButton(symbol: "eject", help: "Eject \(v.name)", size: 11) {
                    let u = URL(fileURLWithPath: v.path)
                    for x in AppState.shared.windows { for p in x.panes { for t in p.tabs where t.path?.hasPrefix(v.path) == true { t.go(.folder(NSHomeDirectory())) } } }
                    Task.detached {
                        do { try NSWorkspace.shared.unmountAndEjectDevice(at: u); await w.say("Ejected \(v.name). Safe to unplug.") }
                        catch { let m = error.localizedDescription; await Actions.alert(w, "\(v.name) is still in use", m) }
                    }
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(on ? Theme.selectIdle : hover ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 5)).onHover { hover = $0 }
    }
}

// MARK: Pane

struct PaneView: View {
    let w: WindowModel
    @Bindable var pane: Pane
    let index: Int
    var active: Bool { w.active == index || !w.split }
    var body: some View {
        let t = pane.tab
        VStack(spacing: 0) {
            if pane.tabs.count > 1 { TabStrip(w: w, pane: pane) }
            PathBar(w: w, tab: t, active: active).simultaneousGesture(TapGesture().onEnded { w.activate(index) })
            if t.isSearching { scopes(t) }
            content(t).frame(maxWidth: .infinity, maxHeight: .infinity)
            if t.location != .health { StatusLine(tab: t) }
        }
        .background(Theme.bg)
        .overlay(alignment: .top) { if w.split { Rectangle().fill(active ? Theme.accent : .clear).frame(height: 2) } }
    }
    private func scopes(_ t: BrowserTab) -> some View {
        HStack(spacing: 2) {
            ForEach(t.isRemote ? [.here] : SearchScope.allCases, id: \.self) { s in
                Button(s.rawValue) { t.scope = s }.buttonStyle(.plain).font(.system(size: 12, weight: t.scope == s ? .medium : .regular))
                    .foregroundStyle(t.scope == s ? Theme.text : Theme.text3).padding(.horizontal, 8).frame(height: 26)
                    .overlay(alignment: .bottom) { if t.scope == s { Rectangle().fill(Theme.accent).frame(height: 2) } }
            }
            Spacer()
            if Cmd.saveSearch.enabled(w), w.tab === t { IconButton(symbol: "bookmark", help: "Save this search  ⌘S", size: 12) { Cmd.saveSearch.run(w) } }
        }.padding(.horizontal, 6).overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
    @ViewBuilder private func content(_ t: BrowserTab) -> some View {
        if t.location == .health { HealthView(w: w) }
        else if let f = t.failure { problem(t, f) }
        else if t.loading && t.isRemote && t.items.isEmpty { VStack(spacing: 10) { ProgressView().controlSize(.small); Text("Connecting to \(t.path.flatMap(Remote.place)?.host ?? "")…").foregroundStyle(Theme.text2) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
        else if t.mode == .map && !t.isRemote && t.path != nil && !t.isSearching { MapPane(w: w, t: t) }
        else if t.shown.isEmpty && !t.loading && (t.mode != .columns || t.isRemote) { empty(t) }
        else {
            switch t.path == nil || t.isRemote ? (t.mode == .icons ? .icons : .list) : t.mode {
            case .icons: IconGrid(window: w, tab: t, items: t.shown, selection: t.selection, revision: t.revision, size: t.iconSize, active: active).id(t.id)
            case .columns where !t.isSearching: ColumnsView(w: w, t: t, active: active).id(t.id)
            case .gallery: GalleryView(w: w, t: t, active: active).id(t.id)
            default: FileTable(window: w, tab: t, items: t.shown, selection: t.selection, revision: t.revision, active: active).id(t.id)
            }
        }
    }
    private func empty(_ t: BrowserTab) -> some View {
        EmptyFolder(w: w, tab: t, text: t.searching ? "Searching…" : t.isSearching ? "Nothing matches “\(t.query)”" : t.path == nil ? "Nothing here yet" : "This folder is empty")
    }
    private func problem(_ t: BrowserTab, _ f: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: t.denied ? "lock" : "exclamationmark.triangle").font(.system(size: 26)).foregroundStyle(Theme.text3)
            Text(f).font(.system(size: 14, weight: .medium))
            if t.denied {
                Text("Allow Strata under Full Disk Access, then come back.").foregroundStyle(Theme.text2)
                Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }.buttonStyle(SolidButton(primary: true))
            } else {
                HStack { Button("Try Again") { t.load() }.buttonStyle(SolidButton()); Button("Go Home") { t.go(.folder(NSHomeDirectory())) }.buttonStyle(SolidButton()) }
            }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Still a drop target and still has a context menu: an empty folder is where things get put.
struct EmptyFolder: NSViewRepresentable {
    let w: WindowModel, tab: BrowserTab, text: String
    final class V: NSView {
        var act: Interaction!
        var text = "" { didSet { needsDisplay = true; setAccessibilityLabel(text) } }
        private var over = false { didSet { needsDisplay = true } }
        override var acceptsFirstResponder: Bool { true }
        override func draw(_ r: NSRect) {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Theme.NS.text3]
            let z = (text as NSString).size(withAttributes: a)
            (text as NSString).draw(at: NSPoint(x: bounds.midX - z.width / 2, y: bounds.midY), withAttributes: a)
            if over { Theme.NS.accent.setStroke(); let p = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2)); p.lineWidth = 2; p.stroke() }
        }
        override func keyDown(with e: NSEvent) { if !act.key(e) { super.keyDown(with: e) } }
        override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self); act.activate() }
        override func menu(for e: NSEvent) -> NSMenu? { act.menu(clicked: nil) }
        override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { draggingUpdated(s) }
        override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
            let o = act.tab.path.map { Interaction.operation(s, to: $0) } ?? []; over = !o.isEmpty; return o
        }
        override func draggingExited(_ s: NSDraggingInfo?) { over = false }
        override func performDragOperation(_ s: NSDraggingInfo) -> Bool { over = false; return act.tab.path.map { Interaction.drop(s, on: $0, act.window) } ?? false }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.registerForDraggedTypes(Interaction.dragTypes); return v }
    func updateNSView(_ v: V, context: Context) {
        v.act = Interaction(w, tab: tab); v.text = text
        w.adopt(v, tab)
    }
}

struct TabStrip: View {
    let w: WindowModel
    @Bindable var pane: Pane
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(pane.tabs.enumerated()), id: \.element.id) { i, t in
                HStack(spacing: 6) {
                    Text(t.location.title).font(.system(size: 12)).lineLimit(1).foregroundStyle(i == pane.current ? Theme.text : Theme.text3)
                    Button { pane.close(i) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 16, height: 16).contentShape(Rectangle()) }
                        .buttonStyle(.plain).foregroundStyle(Theme.text3).accessibilityLabel("Close \(t.location.title)")
                }
                .padding(.leading, 10).padding(.trailing, 4).frame(maxWidth: 170).frame(height: 28)
                .background(i == pane.current ? Theme.bg : Theme.side)
                .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 1) }
                .contentShape(Rectangle()).onTapGesture { pane.current = i; if let x = w.panes.firstIndex(where: { $0 === pane }) { w.activate(x) }; w.focusPane() }
                .accessibilityAddTraits(i == pane.current ? [.isButton, .isSelected] : .isButton)
            }
            IconButton(symbol: "plus", help: "New tab  ⌘T", size: 11) { pane.open(pane.tab.location) }
            Spacer(minLength: 0)
        }.background(Theme.side).overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

struct PathBar: View {
    let w: WindowModel, tab: BrowserTab, active: Bool
    var crumbs: [(String, String)] {
        guard let p = tab.path else { return [] }
        if let r = Remote.place(p) {
            var out = [(r.host, Remote.path(r.host, "/"))], cur = ""
            for c in r.path.split(separator: "/") { cur += "/" + c; out.append((String(c), Remote.path(r.host, cur))) }
            return out
        }
        let h = NSHomeDirectory()
        var out: [(String, String)] = [], cur = ""
        let rest: Substring
        if p == h || p.hasPrefix(h + "/") { out.append(("Home", h)); cur = h; rest = p.dropFirst(h.count) } else { out.append(("Macintosh HD", "/")); rest = p[...] }
        for c in rest.split(separator: "/") { cur += "/" + c; out.append((String(c), cur)) }
        return out
    }
    var body: some View {
        let c = crumbs
        HStack(spacing: 1) {
            if c.isEmpty { Text(tab.location.title).font(.system(size: 12.5, weight: .medium)).padding(.horizontal, 6) }
            // Long paths lose their middle, never the folder you are in.
            ForEach(Array((c.count > 5 ? Array(c.prefix(1)) + Array(c.suffix(3)) : c).enumerated()), id: \.element.1) { i, x in
                if i > 0 { Text(c.count > 5 && i == 1 ? "› … ›" : "›").foregroundStyle(Theme.text3).font(.system(size: 12)).fixedSize() }
                Crumb(title: x.0, last: x.1 == tab.path, active: active) { tab.go(.folder(x.1)); w.focusPane() }
                    .layoutPriority(x.1 == tab.path ? 2 : Double(i) * 0.1)
                    .dropDestination(for: URL.self) { urls, _ in
                        let d = URL(fileURLWithPath: x.1)
                        Actions.transfer(urls, to: d, move: Interaction.moves(urls, to: d), w); return true
                    }
            }
            Spacer(minLength: 4)
            if let g = tab.git {
                ViewThatFits(in: .horizontal) { git(g, words: true); git(g, words: false); Color.clear.frame(width: 0, height: 1) }
                    .help("\(g.branch), \(Fmt.count(g.changes, "change"))")
            }
            if tab.path != nil, !tab.isRemote { IconButton(symbol: "terminal", help: "Open in \(Actions.terminal.name)  ⌥⌘T", size: 12) { if let p = tab.path { Actions.openTerminal(URL(fileURLWithPath: p), w) } } }
        }
        .padding(.horizontal, 6).frame(height: 32)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .contentShape(Rectangle())
    }
}
extension PathBar {
    func git(_ g: GitStatus, words: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 10))
            if words { Text(g.branch) }
            if g.ahead > 0 { Text("↑\(g.ahead)") }; if g.behind > 0 { Text("↓\(g.behind)") }
            if g.changes > 0 { Text(words ? "\(g.changes) changed" : "\(g.changes)").foregroundStyle(Theme.warn) }
        }.font(.system(size: 11.5)).foregroundStyle(Theme.text3).padding(.trailing, 4).lineLimit(1).fixedSize()
    }
}
struct Crumb: View {
    let title: String, last: Bool, active: Bool
    let go: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: go) {
            Text(title).font(.system(size: 12.5, weight: last ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(last ? (active ? Theme.text : Theme.text2) : Theme.text3).padding(.horizontal, 5).frame(height: 22)
                .background(hover ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

struct StatusLine: View {
    let tab: BrowserTab
    var body: some View {
        let sel = tab.selected, stats = StatsStore.shared
        let here = tab.path.flatMap { stats.stats[$0] } ?? sum(stats)
        HStack(spacing: 10) {
            if tab.failure != nil { EmptyView() } else if sel.isEmpty { Text(tab.loading ? "Loading…" : Fmt.count(tab.shown.count, "item")) }
            else {
                let b = sel.reduce(Int64(0)) { $0 + ($1.isBrowsable ? stats.stats[$1.path]?.bytes ?? 0 : $1.size) }
                Text("\(sel.count.formatted()) of \(tab.shown.count.formatted()) selected, \(Fmt.bytes(b))").foregroundStyle(Theme.text)
            }
            Spacer(minLength: 0)
            if tab.mode == .icons, tab.path != nil {
                Slider(value: Binding(get: { tab.iconSize }, set: { tab.iconSize = $0 }), in: 48...256).controlSize(.mini).frame(width: 90).accessibilityLabel("Icon size")
            }
            if let h = here, h.bytes > 0 {
                StrataStrip(stats: h, height: 6).frame(width: 120).help(h.layers.map { "\($0.kind.title) \(Fmt.bytes($0.bytes))" }.joined(separator: "\n"))
                Text(Fmt.bytes(h.bytes))
            }
        }
        .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text2).lineLimit(1)
        .padding(.horizontal, 10).frame(height: 24)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
    private func sum(_ s: StatsStore) -> FolderStats? {
        guard tab.path != nil, !tab.isSearching else { return nil }
        // Only once every folder has been measured; a partial total would read as the real one.
        var out = FolderStats(), by: [FileKind: Int64] = [:]
        for f in tab.items {
            if f.isBrowsable { if f.isSymlink { continue }; guard let x = s.stats[f.path] else { return nil }; out.bytes += x.bytes; by.merge(x.byKind, uniquingKeysWith: +) }
            else { out.bytes += f.size; by[f.kind, default: 0] += f.size }
        }
        out.byKind = by
        return out
    }
}

// MARK: Columns, gallery, map

struct ColumnsView: View {
    let w: WindowModel, t: BrowserTab, active: Bool
    @State private var cache: [String: [FileItem]] = [:]
    @State private var root = ""
    var chain: [String] {
        guard let p = t.path else { return [] }
        let h = NSHomeDirectory()
        var start = root
        if start.isEmpty || !(p == start || p.hasPrefix(start == "/" ? "/" : start + "/")) { start = p == h || p.hasPrefix(h + "/") ? h : "/" }
        var out: [String] = [], cur = p
        while true { out.insert(cur, at: 0); if cur == start || cur == "/" { break }; cur = (cur as NSString).deletingLastPathComponent }
        if t.selection.count == 1, let f = t.selected.first, f.isBrowsable { out.append(f.path) }
        return out
    }
    var body: some View {
        let c = chain
        ScrollViewReader { r in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(c.enumerated()), id: \.element) { i, dir in
                        let list = dir == t.path ? t.shown : cache[dir] ?? []
                        let next = i + 1 < c.count ? Set([c[i + 1]]) : dir == t.path ? t.selection : []
                        FileTable(window: w, tab: t, role: .column(dir), items: list, selection: dir == t.path ? t.selection : next,
                                  revision: dir == t.path ? t.revision : list.count &+ dir.hashValue, active: active && dir == t.path)
                            .frame(width: 220)
                            .task(id: "\(dir)\(t.revision)") { if dir != t.path { await fetch(dir) } }
                        Rectangle().fill(Theme.line).frame(width: 1)
                    }
                    if t.selection.count == 1, let f = t.selected.first, !f.isBrowsable {
                        VStack(spacing: 10) {
                            Preview(url: f.url).frame(width: 260, height: 240)
                            Text(f.name).font(.system(size: 13, weight: .medium)).multilineTextAlignment(.center)
                            Text("\(Artwork.typeName(f)), \(Fmt.bytes(f.size))").foregroundStyle(Theme.text2).font(.system(size: 12))
                        }.padding(16).frame(width: 290).frame(maxHeight: .infinity, alignment: .top).id("preview")
                    }
                }
            }
            .defaultScrollAnchor(.trailing)
            .onChange(of: c) { DispatchQueue.main.async { r.scrollTo(c.last, anchor: .trailing) } }
            .onAppear { root = c.first ?? "" }
        }
    }
    private func fetch(_ d: String) async {
        let hidden = AppState.shared.showHidden, sort = t.sort, ff = AppState.shared.foldersFirst
        let l = await Task.detached { sort.sort((try? DirectoryLoader.load(URL(fileURLWithPath: d), showHidden: hidden)) ?? [], foldersFirst: ff) }.value
        if cache[d] != l { cache[d] = l }
    }
}

struct GalleryView: View {
    let w: WindowModel, t: BrowserTab, active: Bool
    var body: some View {
        VStack(spacing: 0) {
            if let f = t.selected.first ?? t.shown.first(where: { !$0.isBrowsable }) ?? t.shown.first {
                if f.isBrowsable {
                    Image(nsImage: Artwork.folder(256, path: f.path, stats: StatsStore.shared.stats[f.path])).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { Preview(url: f.url).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity) }
                Text(f.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle).padding(.horizontal, 12).padding(.bottom, 8)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            IconGrid(window: w, tab: t, items: t.shown, selection: t.selection, revision: t.revision, size: 72, active: active, strip: true).frame(height: 118)
        }
    }
}

struct MapPane: View {
    let w: WindowModel, t: BrowserTab
    @State private var hover: DiskNode?
    var body: some View {
        VStack(spacing: 0) {
            if let root = t.mapFocus.last {
                HStack(spacing: 2) {
                    ForEach(Array(t.mapFocus.enumerated()), id: \.offset) { i, n in
                        if i > 0 { Text("›").foregroundStyle(Theme.text3) }
                        Button(n.name) { t.mapFocus = Array(t.mapFocus.prefix(i + 1)) }.buttonStyle(.plain).foregroundStyle(i == t.mapFocus.count - 1 ? Theme.text : Theme.text3).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if let h = hover { Text(h.name).lineLimit(1).truncationMode(.middle); Text("\(Fmt.bytes(h.bytes)), \(pct(h.bytes, root.bytes))").foregroundStyle(Theme.text2) }
                    else { Text("\(Fmt.bytes(root.bytes)) in \(Fmt.count(root.stats.files, "file"))").foregroundStyle(Theme.text2) }
                }.font(.system(size: 12).monospacedDigit()).padding(.horizontal, 10).frame(height: 26)
                SpaceMap(window: w, tab: t, root: root, selection: t.selection, hover: $hover).padding(.horizontal, 6)
                Legend(stats: root.stats).padding(.horizontal, 10).padding(.vertical, 7)
                if root.stats.unreadable > 0 {
                    Text("\(Fmt.count(root.stats.unreadable, "place")) couldn’t be read, so the real total is higher.").font(.system(size: 11.5)).foregroundStyle(Theme.text3).padding(.bottom, 6)
                }
            } else {
                Spacer()
                if t.map == nil, let m = t.mapProgress { HStack(spacing: 8) { if !m.hasPrefix("This") { ProgressView().controlSize(.small) }; Text(m).monospacedDigit().foregroundStyle(Theme.text2) } }
                Spacer()
            }
        }.frame(maxWidth: .infinity)
    }
    private func pct(_ a: Int64, _ b: Int64) -> String { (Double(a) / Double(max(1, b))).formatted(.percent.precision(.fractionLength(a * 10 < b ? 1 : 0))) }
}

struct Legend: View {
    let stats: FolderStats
    var body: some View {
        HStack(spacing: 12) {
            ForEach(stats.layers.prefix(6), id: \.kind) { l in
                HStack(spacing: 5) {
                    Rectangle().fill(Theme.kind(l.kind)).frame(width: 9, height: 9).clipShape(RoundedRectangle(cornerRadius: 2))
                    Text(l.kind.title).foregroundStyle(Theme.text2); Text(Fmt.bytes(l.bytes)).foregroundStyle(Theme.text3)
                }.fixedSize()
            }
            Spacer(minLength: 0)
        }.font(.system(size: 11.5).monospacedDigit()).clipped()
    }
}

// MARK: Bottom

struct Footer: View {
    @Bindable var w: WindowModel
    let room: CGFloat
    var body: some View {
        HStack(spacing: 2) {
            if let n = w.notice {
                Text(n.text).lineLimit(1).truncationMode(.middle).padding(.leading, 8)
                if n.undo { Button("Undo") { w.notice = nil; Cmd.undo.run(w) }.buttonStyle(.plain).foregroundStyle(Theme.accent).padding(.horizontal, 6) }
                Spacer(minLength: 0)
            } else if AppState.shared.keyBar, w.tab.location != .health {
                ViewThatFits(in: .horizontal) { keys(full: true); keys(full: false) }
                Spacer(minLength: 0)
            } else { Spacer(minLength: 0) }
            if let r = Updater.shared.ready {
                Button(Updater.shared.installing ? "Installing…" : "Update to \(r.version)") { Updater.shared.offer(w) }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent).padding(.horizontal, 8).fixedSize().disabled(Updater.shared.installing)
            }
            Button { w.about.toggle() } label: {
                Group { if room < 660 { Image(systemName: "info.circle") } else { Label("Made by FintonLabs", systemImage: "info.circle") } }.font(.system(size: 11.5)).foregroundStyle(Theme.text3).padding(.horizontal, 8).frame(height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).fixedSize().accessibilityLabel("About this app").keyboardShortcut("/", modifiers: [.command, .shift])
            .popover(isPresented: $w.about, arrowEdge: .top) { AboutPanel(close: { w.about = false }) }
        }
        .font(.system(size: 12)).frame(height: 30).padding(.horizontal, 4).background(Theme.side)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
    private func keys(full: Bool) -> some View {
        HStack(spacing: full ? 2 : 0) {
            ForEach([(Cmd.rename, "Rename"), (.quickLook, "Look"), (.edit, "Edit"), (.copyAcross, full ? nil : "Copy"), (.moveAcross, full ? nil : "Move"), (.newFolder, full ? "New folder" : "Folder"), (.trash, "Trash")] as [(Cmd, String?)], id: \.0) { c, t in
                KeyButton(key: Self.key(c), title: t ?? c.title(w)) { c.run(w) }.disabled(!c.enabled(w)).help(c.title(w))
            }
        }.fixedSize()
    }
    static func key(_ c: Cmd) -> String {
        switch c { case .quickLook: return "F3"; case .newFolder: return "F7"; case .trash: return "F8"; default: return c.shortcut }
    }
}
struct KeyButton: View {
    let key: String, title: String
    let go: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var on
    var body: some View {
        Button(action: go) {
            HStack(spacing: 5) { Text(key).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.accent); Text(title).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle) }
                .padding(.horizontal, 8).frame(height: 24).background(hover && on ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
        }.buttonStyle(.plain).opacity(on ? 1 : 0.55).onHover { hover = $0 }
    }
}

struct AboutPanel: View {
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40).accessibilityHidden(true)
                Text("Strata").font(.system(size: 15, weight: .semibold)); Spacer(); IconButton(symbol: "xmark", help: "Close", size: 11, action: close) }
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")").foregroundStyle(Theme.text2)
            Link("Made by FintonLabs", destination: URL(string: "https://fintonlabs.com")!).foregroundStyle(Theme.accent)
        }.font(.system(size: 13)).padding(14).frame(width: 240).background(Theme.surface).onExitCommand(perform: close)
    }
}

struct JobRow: View {
    let run: RunningJob
    var body: some View {
        let s = run.snap
        HStack(spacing: 10) {
            Text(run.job.label).lineLimit(1); Text(run.detail).foregroundStyle(Theme.text3).lineLimit(1)
            if s.total > 0 {
                GeometryReader { g in ZStack(alignment: .leading) { Rectangle().fill(Theme.raised); Rectangle().fill(Theme.accent).frame(width: g.size.width * s.fraction) } }
                    .frame(height: 4).clipShape(RoundedRectangle(cornerRadius: 2)).accessibilityLabel("\(Int(s.fraction * 100)) percent")
                Text("\(Fmt.bytes(s.done)) of \(Fmt.bytes(s.total))").monospacedDigit().foregroundStyle(Theme.text2).fixedSize()
                IconButton(symbol: s.state == .paused ? "play.fill" : "pause.fill", help: s.state == .paused ? "Resume" : "Pause", size: 11) { s.state == .paused ? run.job.resume() : run.job.pause() }
                IconButton(symbol: "xmark", help: "Stop", size: 11) { run.job.cancel() }
            } else { ProgressView().controlSize(.small); Spacer() }
        }.font(.system(size: 12)).padding(.horizontal, 12).frame(height: 32).background(Theme.surface).overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

struct TrayBar: View {
    let w: WindowModel
    @State private var over = false
    var app: AppState { .shared }
    var body: some View {
        HStack(spacing: 8) {
            if app.tray.isEmpty {
                Text("Drop files here, or press ⌘B, to gather them from different folders. Then send them all to one place.").foregroundStyle(Theme.text3).lineLimit(2)
                Spacer()
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(app.tray, id: \.path) { u in
                            HStack(spacing: 5) {
                                Image(nsImage: FileItem(url: u).map { Artwork.icon($0, size: 16) } ?? NSImage()).resizable().frame(width: 16, height: 16)
                                Text(u.lastPathComponent).lineLimit(1).frame(maxWidth: 130)
                                Button { app.tray.removeAll { $0.path == u.path } } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 18).contentShape(Rectangle()) }.buttonStyle(.plain).foregroundStyle(Theme.text3).accessibilityLabel("Remove \(u.lastPathComponent)")
                            }.padding(.leading, 7).padding(.trailing, 3).frame(height: 26).background(Theme.raised, in: RoundedRectangle(cornerRadius: 5)).help(Fmt.path(u.path)).onDrag { NSItemProvider(object: u as NSURL) }
                        }
                    }
                }.scrollIndicators(.never)
                Button("Copy Here") { send(false) }.buttonStyle(SolidButton()).disabled(w.tab.path == nil)
                Button("Move Here") { send(true) }.buttonStyle(SolidButton(primary: true)).disabled(w.tab.path == nil)
                Button("Clear") { app.tray = [] }.buttonStyle(.plain).foregroundStyle(Theme.text2)
            }
        }
        .font(.system(size: 12)).padding(.horizontal, 12).frame(height: 46).background(Theme.surface)
        .overlay(alignment: .top) { Rectangle().fill(over ? Theme.accent : Theme.line).frame(height: over ? 2 : 1) }
        .dropDestination(for: URL.self) { u, _ in app.addToTray(u); return true } isTargeted: { over = $0 }
    }
    private func send(_ move: Bool) {
        guard let d = w.tab.url else { return }
        let gone = app.tray.filter { !Remote.isRemote($0) && !FileOps.exists($0) }
        if !gone.isEmpty { app.tray.removeAll { u in gone.contains(u) }; w.say("\(Fmt.count(gone.count, "item")) had already moved and left the tray") }
        Actions.transfer(app.tray, to: d, move: move, w) { r in
            app.tray.removeAll { !move || (Remote.isRemote($0) ? r.finished.contains($0) : !FileOps.exists($0)) }
        }
    }
}
