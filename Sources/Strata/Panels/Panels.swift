// MIT License - Copyright (c) fintonlabs.com
import AVFoundation
import AppKit
import ImageIO
import Quartz
import StrataCore
import SwiftUI

struct Preview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView { let v = QLPreviewView(frame: .zero, style: .normal)!; v.autostarts = false; v.shouldCloseWithWindow = false; return v }
    func updateNSView(_ v: QLPreviewView, context: Context) { if (v.previewItem as? NSURL) as URL? != url { v.previewItem = url as NSURL } }
    static func dismantleNSView(_ v: QLPreviewView, coordinator: ()) { v.close() }
}

// MARK: Inspector

struct Inspector: View {
    let w: WindowModel
    @State private var facts: [(String, String)] = []
    @State private var sum: String?
    var body: some View {
        let t = w.tab, sel = t.selected
        let f = sel.count == 1 ? sel[0] : sel.isEmpty ? t.url.flatMap { FileItem(url: $0) } : nil
        VStack(alignment: .leading, spacing: 0) {
            WindowDrag().frame(height: 46).background(Theme.side)
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let f { one(f) } else { many(sel) }
                }.padding(16)
            }
        }.background(Theme.bg)
    }
    @ViewBuilder private func one(_ f: FileItem) -> some View {
        let stats = StatsStore.shared.stats[f.path]
        Group {
            if f.isBrowsable { Image(nsImage: Artwork.folder(148, path: f.path, stats: stats)).frame(maxWidth: .infinity) }
            else if f.isRemote || f.cloud == .away {
                Image(nsImage: Artwork.icon(f, size: 96)).resizable().scaledToFit().frame(width: 96, height: 96).frame(maxWidth: .infinity)
                if f.cloud == .away { Button("Download") { Actions.cloud([f], download: true, w) }.buttonStyle(SolidButton()).frame(maxWidth: .infinity) }
            } else { Preview(url: f.url).frame(height: 190) }
        }
        Text(f.name).font(.system(size: 15, weight: .semibold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        if f.isBrowsable {
            if let s = stats {
                StrataStrip(stats: s, height: 10)
                VStack(spacing: 5) { ForEach(s.layers, id: \.kind) { l in
                    HStack(spacing: 7) { Rectangle().fill(Theme.kind(l.kind)).frame(width: 9, height: 9).clipShape(RoundedRectangle(cornerRadius: 2)); Text(l.kind.title); Spacer(); Text(Fmt.bytes(l.bytes)).foregroundStyle(Theme.text2).monospacedDigit() }
                } }.font(.system(size: 12))
            } else { Button(StatsStore.shared.isPending(f.path) ? "Measuring…" : "Measure") { StatsStore.shared.request([f], force: true) }.buttonStyle(SolidButton()) }
        }
        VStack(spacing: 7) {
            row("Kind", Artwork.typeName(f))
            if f.isBrowsable, let s = stats { row("Size", Fmt.bytes(s.bytes)); row("Holds", "\(Fmt.count(s.files, "file")), \(Fmt.count(s.folders, "folder"))") } else if !f.isBrowsable { row("Size", "\(Fmt.bytes(f.size)) (\(f.size.formatted()) bytes)") }
            row("Modified", Fmt.date(f.modified)); if !f.isRemote { row("Created", Fmt.date(f.created)) }
            if let c = f.cloud { row("Cloud", c.title) }
            ForEach(facts, id: \.0) { row($0.0, $0.1) }
            row("Where", Fmt.path(f.url.deletingLastPathComponent().path))
        }
        if !f.isRemote {
        HStack(spacing: 4) {
            ForEach(Interaction.tagNames, id: \.self) { n in
                let on = f.tags.contains(n)
                Button { Actions.setTag(n, [f], w) } label: {
                    Circle().fill(Color(Theme.NS.tag(n)).opacity(on ? 1 : 0.35)).frame(width: 14, height: 14).overlay(Circle().strokeBorder(on ? Theme.text : .clear, lineWidth: 2)).frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).help(on ? "Remove \(n)" : "Tag \(n)").accessibilityLabel("Tag \(n)").accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        }
        if !f.isDirectory, !f.isRemote {
            if let s = sum { Text(s).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text2).textSelection(.enabled) }
            else { Button("SHA-256") { let u = f.url; sum = "Working…"; Task { let r = await Task.detached { (try? Checksum.sha256(u)) ?? "This file couldn’t be read." }.value; if w.tab.selected.first?.url == u { sum = r } } }.buttonStyle(SolidButton()) }
        }
        Color.clear.frame(height: 0).task(id: f) { sum = nil; facts = []; facts = await Self.read(f) }
    }
    @ViewBuilder private func many(_ s: [FileItem]) -> some View {
        Text(Fmt.count(s.count, "item")).font(.system(size: 15, weight: .semibold))
        let st = total(s)
        StrataStrip(stats: st, height: 10)
        row("Together", Fmt.bytes(st.bytes))
        ForEach([Cmd.batchRename, .moveTo, .compress], id: \.self) { c in Button(c.title(w)) { c.run(w) }.buttonStyle(SolidButton()) }
    }
    private func total(_ s: [FileItem]) -> FolderStats {
        var o = FolderStats()
        for f in s { if f.isBrowsable { if let x = StatsStore.shared.stats[f.path] { o.bytes += x.bytes; o.byKind.merge(x.byKind, uniquingKeysWith: +) } } else { o.bytes += f.size; o.byKind[f.kind, default: 0] += f.size } }
        return o
    }
    private func row(_ a: String, _ b: String) -> some View {
        HStack(alignment: .top) { Text(a).foregroundStyle(Theme.text3).frame(width: 78, alignment: .leading); Text(b).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.font(.system(size: 12))
    }
    static func read(_ f: FileItem) async -> [(String, String)] {
        var o: [(String, String)] = []
        if f.isRemote || f.cloud == .away { return o }
        if f.kind == .image, let s = CGImageSourceCreateWithURL(f.url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [String: Any] {
            if let w = p["PixelWidth"] as? Int, let h = p["PixelHeight"] as? Int { o.append(("Pixels", "\(w) × \(h)")) }
            if let t = p["{TIFF}"] as? [String: Any], let m = t["Model"] as? String { o.append(("Camera", m)) }
            if let e = p["{Exif}"] as? [String: Any] {
                if let d = e["DateTimeOriginal"] as? String { o.append(("Taken", d)) }
                if let l = e["LensModel"] as? String { o.append(("Lens", l)) }
            }
        } else if f.kind == .audio || f.kind == .video, let d = try? await AVURLAsset(url: f.url).load(.duration), d.seconds.isFinite {
            o.append(("Length", Duration.seconds(d.seconds).formatted(.time(pattern: d.seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))))
        }
        if let a = try? FileManager.default.attributesOfItem(atPath: f.path) {
            if let p = a[.posixPermissions] as? Int { o.append(("Access", "\(String(p, radix: 8)), \(a[.ownerAccountName] as? String ?? "?")")) }
        }
        return o
    }
}

// MARK: Ask

struct AskPanel: View {
    let w: WindowModel
    @Bindable var a: Assistant
    @Bindable var cfg = AISettings.shared
    @FocusState private var focus: Bool
    var body: some View {
        let t = w.tab, subject = Assistant.subject(t), sel = !t.selection.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Ask AI").font(.system(size: 13, weight: .semibold))
                Spacer()
                Picker("", selection: $cfg.provider) { ForEach(Provider.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize().controlSize(.small)
                IconButton(symbol: "xmark", help: "Close", size: 11) { w.ask = false; w.focusPane() }
            }.padding(.leading, 14).padding(.trailing, 6).frame(height: 46).background(WindowDrag()).background(Theme.side)
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let p = a.problem {
                        Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                        if cfg.ready != nil { Button("Open Settings") { AppDelegate.shared.showSettings() }.buttonStyle(SolidButton()) }
                    } else if a.busy { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading \(Fmt.count(subject.count, "name"))…").foregroundStyle(Theme.text2) } }
                    else if a.plan != nil { plan }
                    else {
                        ForEach(["Sort these into folders", "Give these clearer names", "What looks out of date here?", "Find large videos"], id: \.self) { s in
                            Button { go(s) } label: { Text(s).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).frame(height: 30).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line)).contentShape(Rectangle()) }.buttonStyle(.plain).foregroundStyle(Theme.text2)
                        }
                    }
                }.padding(14)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 8) {
                TextField(sel ? "About \(Fmt.count(subject.count, "selected item"))…" : "About \(t.location.title)…", text: $a.text, axis: .vertical).lineLimit(2...5).textFieldStyle(.plain).focused($focus)
                    .padding(9).background(Theme.surface, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focus ? Theme.accent : Theme.lineStrong))
                    .onSubmit { go(a.text) }
                HStack {
                    Toggle("Read inside text files", isOn: $a.includeContents).toggleStyle(.checkbox).font(.system(size: 12)).foregroundStyle(Theme.text2)
                    Spacer()
                    if a.busy { Button("Stop") { a.stop() }.buttonStyle(SolidButton()) } else { Button("Ask") { go(a.text) }.buttonStyle(SolidButton(primary: true)).disabled(a.text.isEmpty || t.path == nil) }
                }
                Text(cfg.provider.privacy).font(.system(size: 11)).foregroundStyle(Theme.text3).fixedSize(horizontal: false, vertical: true)
            }.padding(12)
        }.background(Theme.bg).onAppear { focus = true }
    }
    private func go(_ s: String) { a.ask(s.trimmingCharacters(in: .whitespacesAndNewlines), tab: w.tab); a.text = "" }

    @ViewBuilder private var plan: some View {
        let p = a.plan!
        Text(a.asked).foregroundStyle(Theme.text3)
        Text(p.reply).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        if !p.filter.isEmpty, p.steps.isEmpty { Label("Showing \(p.filter)", systemImage: "magnifyingglass").foregroundStyle(Theme.text2) }
        if !p.steps.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(p.steps) { s in
                    HStack(alignment: .top, spacing: 8) {
                        Toggle("", isOn: Binding(get: { s.enabled }, set: { a.plan?.steps[p.steps.firstIndex { $0.id == s.id }!].enabled = $0 })).labelsHidden().toggleStyle(.checkbox).disabled(s.problem != nil)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.source?.lastPathComponent ?? s.target).lineLimit(1).truncationMode(.middle)
                            Text(s.problem ?? describe(s)).font(.system(size: 11.5)).foregroundStyle(s.problem != nil ? Theme.warn : s.op == .trash ? Theme.danger : Theme.text3).lineLimit(2)
                        }
                    }.padding(.vertical, 6).opacity(s.problem == nil ? 1 : 0.7)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
            }
            let n = p.steps.filter { $0.enabled && $0.problem == nil }.count
            HStack {
                Button("Apply \(Fmt.count(n, "Change"))") {
                    a.plan = nil
                    let said = "Applied \(Fmt.count(n, "change"))"
                    Actions.background("Applying plan", w, said: said) { p.run(job: FileJob(label: "")) }
                }.buttonStyle(SolidButton(primary: true)).disabled(n == 0)
                Button("Discard") { a.clear() }.buttonStyle(SolidButton())
            }
            Text("⌘Z puts everything back.").font(.system(size: 11.5)).foregroundStyle(Theme.text3)
        } else { Button("Ask Something Else") { a.clear(); focus = true }.buttonStyle(SolidButton()) }
    }
    private func describe(_ s: FilePlan.Step) -> String {
        switch s.op { case .move: return "Move to \(s.target)"; case .rename: return "Rename to \(s.target)"; case .trash: return "Move to Trash"; case .folder: return "New folder" }
    }
}

// MARK: Palette

struct Palette: View {
    let w: WindowModel
    let mode: PaletteMode
    @State private var q = ""
    @State private var at = 0
    @State private var rows: [Entry] = []
    @FocusState private var focus: Bool
    struct Entry: Identifiable { let id: String; let title: String; let detail: String; let symbol: String; let key: String; let run: @MainActor () -> Void }
    @State private var looking = false
    @State private var eager = false
    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.35).onTapGesture { close() }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if mode == .all { Image(systemName: "command").foregroundStyle(Theme.text3) } else { Text(prompt).foregroundStyle(Theme.text3).fixedSize() }
                    TextField(mode == .all ? "Folder, file or command" : "Folder name, or a path like ~/work", text: $q).textFieldStyle(.plain).font(.system(size: 15)).focused($focus)
                        .onKeyPress(.downArrow) { at = min(rows.count - 1, at + 1); return .handled }
                        .onKeyPress(.upArrow) { at = max(0, at - 1); return .handled }
                        .onKeyPress(.tab) { complete(); return .handled }
                        .onSubmit { if looking { eager = true } else { pick(at) } }.onExitCommand { close() }
                }.padding(.horizontal, 14).frame(height: 46)
                Rectangle().fill(Theme.line).frame(height: 1)
                ScrollViewReader { r in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { i, e in
                                HStack(spacing: 10) {
                                    Image(systemName: e.symbol).frame(width: 20).foregroundStyle(i == at ? Theme.accent : Theme.text2)
                                    Text(e.title).lineLimit(1); Text(e.detail).foregroundStyle(Theme.text3).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0); Text(e.key).foregroundStyle(Theme.text3).font(.system(size: 12))
                                }.padding(.horizontal, 14).frame(height: 32).background(i == at ? Theme.select : .clear).contentShape(Rectangle()).onTapGesture { pick(i) }.id(e.id)
                                    .accessibilityElement(children: .combine).accessibilityAddTraits(i == at ? [.isButton, .isSelected] : .isButton)
                            }
                            if rows.isEmpty { Text(looking ? "Looking…" : "Nothing matches").foregroundStyle(Theme.text3).frame(height: 44) }
                        }.padding(.vertical, 4)
                    }.frame(maxHeight: 360).fixedSize(horizontal: false, vertical: true)
                    .onChange(of: at) { if rows.indices.contains(at) { r.scrollTo(rows[at].id) } }
                }
            }
            .frame(width: 580).background(Theme.surface, in: RoundedRectangle(cornerRadius: 10)).clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.lineStrong)).shadow(color: .black.opacity(0.3), radius: 8, y: 2).padding(.top, 90)
        }
        .onAppear { focus = true; build() }.onChange(of: q) { at = 0; looking = false; eager = false; build() }
    }
    private var prompt: String {
        switch mode { case .all: return "Jump or run"; case .go: return "Go to"; case let .send(m): return "\(m ? "Move" : "Copy") \(Fmt.count(w.tab.selection.count, "item")) to" }
    }
    private func close() { w.palette = nil; w.focusPane() }
    private func pick(_ i: Int) { guard rows.indices.contains(i) else { return }; let r = rows[i].run; w.palette = nil; w.focusPane(); r() }
    private func complete() { if rows.indices.contains(at), rows[at].id.hasPrefix("/") { q = Fmt.path(rows[at].id) + "/" } }

    private func folder(_ p: String) -> Entry {
        let sel = w.tab.selected.map(\.url)
        return Entry(id: p, title: Fmt.name(p), detail: Fmt.path((p as NSString).deletingLastPathComponent), symbol: Sidebar.symbol(p), key: "") {
            if case let .send(m) = mode { Actions.transfer(sel, to: URL(fileURLWithPath: p), move: m, w); AppState.shared.visited(p) } else { w.tab.go(.folder(p)) }
        }
    }
    private func build() {
        let app = AppState.shared, t = w.tab
        // A typed path lists what is really there.
        if q.hasPrefix("/") || q.hasPrefix("~") {
            let full = (q as NSString).expandingTildeInPath, ends = q.hasSuffix("/") || q == "~"
            let dir = ends ? full : (full as NSString).deletingLastPathComponent, part = ends ? "" : (full as NSString).lastPathComponent.lowercased()
            // The old rows answer an older question. Left in place, Return would send files to one of them.
            let asked = q
            rows = []; looking = true
            Task {
              // Off the main thread: the path may be on a server that has gone away.
              let found = await Task.detached { () -> [String] in
            var isDir: ObjCBool = false
            var out = FileManager.default.fileExists(atPath: full, isDirectory: &isDir) && isDir.boolValue ? [full] : []
            let kids = (try? DirectoryLoader.load(URL(fileURLWithPath: dir), showHidden: part.hasPrefix("."))) ?? []
            out += kids.filter { $0.isBrowsable && $0.name.lowercased().hasPrefix(part) }.map(\.path).filter { $0 != full }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                return Array(out.prefix(60))
              }.value
              guard asked == q else { return }
              looking = false; rows = found.map(folder)
              // Return was pressed early: go only if what was typed really exists.
              if eager, rows.first?.id == (full == "/" || !full.hasSuffix("/") ? full : String(full.dropLast())) { pick(0) }
              eager = false
            }
            return
        }
        var seen = Set<String>(), scored: [(Double, Entry)] = []
        func add(_ p: String, _ bonus: Double) {
            guard seen.insert(p).inserted else { return }
            if q.isEmpty { scored.append((app.rank(p) + bonus, folder(p))) }
            else if let s = Fuzzy.score(q, Fmt.name(p)) { scored.append((Double(s) + app.rank(p) + bonus, folder(p))) }
        }
        let sending: Bool = { if case .send = mode { return true }; return false }()
        if let o = w.otherFolder { add(o, sending ? 60 : 4) }
        for f in app.favourites { add(f.path, 12) }
        for f in t.items where f.isBrowsable && !(sending && t.selection.contains(f.path)) { add(f.path, q.isEmpty ? -5 : 10) }
        for p in app.recentFolders.prefix(200) where FileManager.default.fileExists(atPath: p) { add(p, 0) }
        if mode == .all {
            for c in Cmd.allCases where c != .palette && c.enabled(w) {
                let e = Entry(id: c.rawValue, title: c.title(w), detail: "", symbol: c.info.symbol, key: c.shortcut) { c.run(w) }
                if q.isEmpty { if [.ask, .health, .terminal, .newFolder].contains(c) { scored.append((1, e)) } } else if let s = Fuzzy.score(q, e.title) { scored.append((Double(s) + 6, e)) }
            }
            if !q.isEmpty { for f in t.items where !f.isBrowsable {
                if let s = Fuzzy.score(q, f.name) { scored.append((Double(s), Entry(id: f.path, title: f.name, detail: "in this folder", symbol: "doc", key: "") { t.selection = [f.path]; t.reveal = f.path })) }
            } }
        }
        rows = scored.sorted { $0.0 > $1.0 }.prefix(40).map(\.1)
    }
}

// MARK: Sheets

struct Field<C: View>: View {
    let label: String
    @ViewBuilder let content: C
    var body: some View { VStack(alignment: .leading, spacing: 4) { Text(label).font(.system(size: 12)).foregroundStyle(Theme.text2); content } }
}

struct RenameSheet: View {
    let w: WindowModel
    @State private var r = BatchRename()
    @State private var items: [FileItem] = []
    var body: some View {
        let changes = r.preview(items), bad = changes.contains { $0.problem != nil } || r.patternError != nil, n = changes.filter(\.changed).count
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename \(Fmt.count(items.count, "item"))").font(.system(size: 16, weight: .semibold))
            HStack(alignment: .top, spacing: 12) {
                Field(label: "Find") { TextField("", text: $r.find) }
                Field(label: "Replace with") { TextField("", text: $r.replace) }
            }
            HStack { Toggle("Pattern (regex)", isOn: $r.regex); Toggle("Match case", isOn: $r.caseSensitive); if let e = r.patternError { Text(e).foregroundStyle(Theme.danger) } }
            HStack(alignment: .top, spacing: 12) {
                Field(label: "Add before") { TextField("", text: $r.prefix) }
                Field(label: "Add after") { TextField("", text: $r.suffix) }
                Field(label: "Letters") { Picker("", selection: $r.letterCase) { ForEach(BatchRename.Case.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden() }
                Field(label: "Numbers") { Picker("", selection: $r.number) { ForEach(BatchRename.Number.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden() }
                if r.number != .none { Field(label: "From") { TextField("", value: $r.start, format: .number).frame(width: 46) }; Field(label: "Digits") { Stepper("\(r.digits)", value: $r.digits, in: 1...6) } }
            }
            List(changes) { c in
                HStack { Text(c.url.lastPathComponent).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(Theme.text3)
                    Text(c.newName).foregroundStyle(c.problem != nil ? Theme.danger : c.changed ? Theme.text : Theme.text3).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    if let p = c.problem { Text(p).font(.system(size: 11.5)).foregroundStyle(Theme.danger).fixedSize() } }.listRowSeparatorTint(Theme.line).listRowBackground(Theme.bg)
            }.scrollContentBackground(.hidden).background(Theme.bg).frame(height: 260).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line))
            HStack { Spacer()
                Button("Cancel") { w.sheet = nil }.buttonStyle(SolidButton()).keyboardShortcut(.cancelAction)
                Button("Rename \(n)") { w.sheet = nil; Actions.attempt(w) { Actions.finish(try BatchRename.apply(changes), w, said: "Renamed \(Fmt.count(n, "item"))") } }.buttonStyle(SolidButton(primary: true)).keyboardShortcut(.defaultAction).disabled(bad || n == 0)
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width: 720).onAppear { items = w.tab.selected }
    }
}

struct PatternSheet: View {
    let w: WindowModel
    @State private var p = "*."
    private var hits: [FileItem] { w.tab.shown.filter { f in p.split(separator: ",").contains { fnmatch($0.trimmingCharacters(in: .whitespaces), f.name, FNM_CASEFOLD) == 0 } } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Select by pattern").font(.system(size: 16, weight: .semibold))
            Field(label: "Names matching") { TextField("*.png, IMG_*", text: $p) }.textFieldStyle(.roundedBorder)
            HStack { Text(Fmt.count(hits.count, "match", "matches")).foregroundStyle(Theme.text2); Spacer()
                Button("Cancel") { w.sheet = nil }.buttonStyle(SolidButton()).keyboardShortcut(.cancelAction)
                Button("Add to Selection") { w.tab.selection.formUnion(hits.map(\.path)); w.sheet = nil }.buttonStyle(SolidButton()).disabled(hits.isEmpty)
                Button("Select") { w.tab.selection = Set(hits.map(\.path)); w.sheet = nil }.buttonStyle(SolidButton(primary: true)).keyboardShortcut(.defaultAction).disabled(hits.isEmpty) }
        }.padding(20).frame(width: 440)
    }
}

struct ConnectSheet: View {
    let w: WindowModel
    @State private var s = defaults.string(forKey: "server") ?? ""
    @State private var hosts: [String] = []
    /// Chosen in this sheet. Otherwise it is whatever was chosen for this server before.
    @State private var picked: String??
    @State private var fixed = 0
    private var key: String? { picked ?? place.flatMap { AppState.shared.serverKeys[$0.host] } }
    @State private var busy = false
    @State private var problem: String?
    private var url: URL? { URL(string: s).flatMap { ["smb", "afp", "nfs", "ftp", "http", "https", "vnc"].contains($0.scheme ?? "") && $0.host?.isEmpty == false ? $0 : nil } }
    private var place: Remote.Place? { url == nil && (!s.contains("://") || s.lowercased().hasPrefix("sftp://") || s.lowercased().hasPrefix("ssh://")) ? Remote.parse(s) : nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect to a server").font(.system(size: 16, weight: .semibold))
            Field(label: "Address, such as sftp://me@example.com or smb://nas.local/media") { TextField("", text: $s).onSubmit(go) }.textFieldStyle(.roundedBorder).disabled(busy)
            if !hosts.isEmpty {
                HStack(spacing: 8) {
                    Text("From your ssh settings").foregroundStyle(Theme.text2)
                    Picker("", selection: Binding(get: { hosts.contains(s) ? s : "" }, set: { if !$0.isEmpty { s = $0 } })) { Text("Choose…").tag(""); ForEach(hosts, id: \.self) { Text($0).tag($0) } }.labelsHidden().fixedSize().disabled(busy)
                }
            }
            if url == nil {
                HStack(spacing: 8) {
                    Text("Key").foregroundStyle(Theme.text2)
                    Text(key.map(Fmt.path) ?? "Automatic").lineLimit(1).truncationMode(.middle).help(key ?? "The keys in ~/.ssh, and any your ssh settings name")
                    Spacer()
                    if key != nil { Button("Use Automatic") { picked = .some(nil); problem = nil }.buttonStyle(.plain).foregroundStyle(Theme.text2) }
                    Button("Choose Key…", action: choose).buttonStyle(SolidButton())
                }.disabled(busy)
                if let k = key, fixed >= 0, Remote.keyIsOpen(k) {
                    HStack(spacing: 8) {
                        Text("Other accounts on this Mac can read this key, so ssh will refuse it.").foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Make It Private") { if chmod(k, 0o600) != 0 { problem = "The key’s permissions can’t be changed." }; fixed += 1 }.buttonStyle(SolidButton())
                    }
                }
            }
            if let p = problem { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warn).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if busy { ProgressView().controlSize(.small); Text("Connecting…").foregroundStyle(Theme.text2) }
                Spacer()
                Button("Cancel") { if busy, let h = place?.host { Task.detached { SFTPPool.shared.close(h) } }; w.sheet = nil }.buttonStyle(SolidButton()).keyboardShortcut(.cancelAction)
                Button("Connect", action: go).buttonStyle(SolidButton(primary: true)).keyboardShortcut(.defaultAction).disabled(busy || (url == nil && place == nil))
            }
        }.padding(20).frame(width: 460)
        .task { hosts = await Task.detached { Remote.sshHosts((try? String(contentsOfFile: NSHomeDirectory() + "/.ssh/config", encoding: .utf8)) ?? "") }.value }
    }
    private func go() {
        guard !busy else { return }
        if let u = url { defaults.set(s, forKey: "server"); NSWorkspace.shared.open(u); w.sheet = nil; return }
        guard let p = place else { return }
        if let k = key, let x = Remote.keyProblem(k) { problem = x; return }
        let typed = s, before = AppState.shared.serverKeys[p.host], chosen = key
        if before != chosen, !AppState.shared.idle { problem = "Wait for the copying to finish before changing the key."; return }
        busy = true; problem = nil
        AppState.shared.serverKeys[p.host] = chosen
        Task {
            // Already connected another way: start again, so the key is really tried. Not under a running copy.
            if before != chosen { await onOwnThread { SFTPPool.shared.close(p.host) } }
            let r = await onOwnThread { Result { try SFTPPool.shared.get(p.host).home } }
            busy = false
            switch r {
            case let .success(home):
                // Cancelled while it was connecting: stay put.
                guard w.sheet == .connect else { return }
                defaults.set(typed, forKey: "server")
                let path = Remote.path(p.host, p.path.isEmpty ? home : p.path)
                if !AppState.shared.servers.contains(where: { Remote.place($0)?.host == p.host }) { AppState.shared.servers.append(path) }
                w.sheet = nil; w.tab.go(.folder(path)); w.focusPane()
            case let .failure(e): problem = e.localizedDescription; AppState.shared.serverKeys[p.host] = before
            }
        }
    }
    private func choose() {
        let o = NSOpenPanel(), ssh = NSHomeDirectory() + "/.ssh"
        o.message = "Choose the private key for this server"; o.prompt = "Choose"; o.showsHiddenFiles = true; o.allowsMultipleSelection = false
        if FileManager.default.fileExists(atPath: ssh) { o.directoryURL = URL(fileURLWithPath: ssh) }
        guard o.runModal() == .OK, let p = o.url?.path else { return }
        problem = Remote.keyProblem(p)
        if problem == nil { picked = p }
    }
}

struct DuplicatesSheet: View {
    let w: WindowModel
    @State private var groups: [DuplicateGroup]?
    @State private var status = "Starting…"
    @State private var drop: Set<String> = []
    @State private var job = FileJob(label: "")
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Duplicates in \(w.tab.location.title)").font(.system(size: 16, weight: .semibold))
            if let g = groups {
                if g.isEmpty { Text("No duplicates over 4 KB.").foregroundStyle(Theme.text2).frame(maxWidth: .infinity, maxHeight: .infinity) }
                else {
                    Text("\(Fmt.bytes(g.reduce(0) { $0 + $1.wasted })) could be freed. Tick the copies to remove; one of each always stays.").foregroundStyle(Theme.text2)
                    List(g) { x in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(x.files[0].lastPathComponent)  \(Fmt.bytes(x.size)) each").fontWeight(.medium)
                            ForEach(x.files, id: \.path) { f in
                                // The last unticked copy can't be ticked.
                                let last = !drop.contains(f.path) && x.files.filter { !drop.contains($0.path) }.count == 1
                                Toggle(isOn: Binding(get: { drop.contains(f.path) }, set: { if $0 { drop.insert(f.path) } else { drop.remove(f.path) } })) { Text(Fmt.path(f.path)).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.text2) }.toggleStyle(.checkbox).disabled(last)
                            }
                        }.padding(.vertical, 4).listRowBackground(Theme.bg).listRowSeparatorTint(Theme.line)
                    }.scrollContentBackground(.hidden).background(Theme.bg).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line))
                }
            } else { HStack { ProgressView().controlSize(.small); Text(status).foregroundStyle(Theme.text2).lineLimit(1) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
            HStack {
                if groups?.isEmpty == false { Button("Keep Newest of Each") { drop = Set(groups!.flatMap { g in let s = g.files.sorted { date($0) > date($1) }; return s.dropFirst().map(\.path) }) }.buttonStyle(SolidButton()) }
                Spacer(); Button("Close") { w.sheet = nil }.buttonStyle(SolidButton()).keyboardShortcut(.cancelAction)
                Button("Move \(drop.count) to Trash") { let f = drop.compactMap { FileItem(url: URL(fileURLWithPath: $0)) }; w.sheet = nil; Actions.trash(f, w) }.buttonStyle(SolidButton(primary: true)).disabled(drop.isEmpty)
            }
        }.padding(20).frame(width: 720, height: 520)
        .task { guard let u = w.tab.url else { return }; let j = job
            groups = await Task.detached { Duplicates.find(in: u, cancelled: { j.isCancelled }) { s in DispatchQueue.main.async { status = s } } }.value }
        .onDisappear { job.cancel() }
    }
    private func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
}

// MARK: Health

struct HealthView: View {
    let w: WindowModel
    @State private var disk: DiskHealth?
    @State private var battery: BatteryHealth?
    @State private var v: Vitals?
    @State private var history: [Double] = []
    @State private var reclaim: [Reclaimable]?
    @State private var scanning = false
    private let reader = VitalsReader()
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let d = disk { diskSection(d) }
                section("Processor and memory") {
                    if let v {
                        Spark(values: history).frame(height: 44)
                        line("Processor", "\(Int(v.cpu * 100))%", v.cpu)
                        line("Memory", "\(Fmt.memory(v.memoryUsed)) of \(Fmt.memory(v.memoryTotal))", Double(v.memoryUsed) / Double(max(1, v.memoryTotal)))
                        if v.swapUsed > 0 { fact("Swap", Fmt.memory(v.swapUsed)) }
                        fact("Heat", heat.0, heat.1)
                        fact("Awake for", Duration.seconds(v.uptime).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 2)))
                    } else { ProgressView().controlSize(.small) }
                }
                if let b = battery { section("Battery") {
                    line("Charge", "\(b.percent)%\(b.charging ? ", charging" : b.plugged ? ", plugged in" : "")", Double(b.percent) / 100, good: true)
                    if let c = b.capacityPercent { fact("Capacity left", "\(c)% of new", c < 80 ? Theme.warn : nil) }
                    if let c = b.cycles { fact("Cycles", c.formatted()) }
                } }
                if let v { section("Busiest right now") {
                    ForEach(v.procs.prefix(6)) { p in
                        HStack { Text(p.name).lineLimit(1); Spacer(); Text("\(p.cpu.formatted(.number.precision(.fractionLength(0))))%").frame(width: 56, alignment: .trailing); Text(Fmt.memory(p.memory)).frame(width: 80, alignment: .trailing) }.foregroundStyle(Theme.text2).font(.system(size: 12.5).monospacedDigit())
                    }
                } }
                section("Space you could get back") {
                    if let r = reclaim {
                        if r.isEmpty { Text("Nothing large in the usual places.").foregroundStyle(Theme.text2) }
                        let top = Double(r.first?.bytes ?? 1)
                        ForEach(r) { x in
                            Button { w.tab.go(.folder(x.path)) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack { Text(x.title); Text(x.note).foregroundStyle(Theme.text3).lineLimit(1); Spacer(); Text(Fmt.bytes(x.bytes)).foregroundStyle(Theme.text2).monospacedDigit(); Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Theme.text3) }
                                    GeometryReader { g in Rectangle().fill(Theme.accent.opacity(0.7)).frame(width: max(2, g.size.width * Double(x.bytes) / top)) }.frame(height: 3)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).help("Open \(Fmt.path(x.path))")
                        }
                    } else if scanning { HStack { ProgressView().controlSize(.small); Text("Measuring…").foregroundStyle(Theme.text2) } }
                    else { Button("Look for Space") { scanning = true; Task { reclaim = await Task.detached(priority: .userInitiated) { Reclaimable.scan() }.value; scanning = false } }.buttonStyle(SolidButton()) }
                }
            }.padding(20).frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity)
        }
        .task {
            let r = reader
            async let d = Task.detached { DiskHealth.load() }.value
            async let b = Task.detached { BatteryHealth.load() }.value
            _ = await Task.detached { r.read() }.value
            (disk, battery) = await (d, b)
            while !Task.isCancelled {
                let x = await Task.detached { r.read() }.value
                if v != x { v = x; history = (history + [x.cpu]).suffix(90) }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
    @ViewBuilder private func diskSection(_ d: DiskHealth) -> some View {
        let used = d.total > 0 ? 1 - Double(d.free) / Double(d.total) : 0
        section("Startup disk") {
            HStack(spacing: 8) {
                Image(systemName: d.verdict == .good ? "checkmark.circle.fill" : d.verdict == .watch ? "exclamationmark.triangle.fill" : "xmark.octagon.fill").foregroundStyle(d.verdict == .good ? Theme.good : d.verdict == .watch ? Theme.warn : Theme.danger)
                Text(summary(d)).fontWeight(.medium)
            }
            line("Used", "\(Fmt.bytes(d.total - d.free)) of \(Fmt.bytes(d.total)), \(Fmt.bytes(d.free)) free", used)
            if let x = d.wearPercent { line("Wear", "\(x)% of rated life used", Double(x) / 100) }
            if let x = d.celsius { fact("Temperature", "\(x) °C", x >= 70 ? Theme.warn : nil) }
            if let x = d.bytesWritten { fact("Written so far", Fmt.bytes(Int64(x))) }
            if let x = d.mediaErrors { fact("Media errors", x.formatted(), x > 0 ? Theme.danger : nil) }
            if let x = d.smart { fact("SMART", x) }
            if let x = d.encrypted { fact("FileVault", x ? "On" : "Off", x ? nil : Theme.warn) }
            Button("Show What’s Using It") { w.tab.go(.folder(NSHomeDirectory())); w.tab.mode = .map }.buttonStyle(SolidButton())
        }
    }
    private func summary(_ d: DiskHealth) -> String {
        switch d.verdict {
        case .good: return "Healthy"
        case .watch: return d.total > 0 && Double(d.free) / Double(d.total) < 0.08 ? "Healthy, but nearly full" : "Working, worth keeping an eye on"
        case .bad: return "Back up now and plan to replace this disk"
        }
    }
    private var heat: (String, Color?) {
        switch ProcessInfo.processInfo.thermalState { case .nominal: return ("Normal", nil); case .fair: return ("Warm", nil); case .serious: return ("Hot, slowing down", Theme.warn); case .critical: return ("Too hot", Theme.danger); @unknown default: return ("Unknown", nil) }
    }
    private func section<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View { VStack(alignment: .leading, spacing: 10) { Text(t).font(.system(size: 15, weight: .semibold)); c() } }
    private func fact(_ a: String, _ b: String, _ c: Color? = nil) -> some View { HStack { Text(a).foregroundStyle(Theme.text2); Spacer(); Text(b).foregroundStyle(c ?? Theme.text).monospacedDigit() } }
    private func line(_ a: String, _ b: String, _ f: Double, good: Bool = false) -> some View {
        VStack(spacing: 5) { fact(a, b); GeometryReader { g in ZStack(alignment: .leading) { Rectangle().fill(Theme.raised); Rectangle().fill(good ? (f < 0.15 ? Theme.danger : Theme.good) : f > 0.92 ? Theme.danger : f > 0.8 ? Theme.warn : Theme.accent).frame(width: g.size.width * min(1, max(0, f))) } }.frame(height: 5).clipShape(RoundedRectangle(cornerRadius: 2)) }
    }
}
struct Spark: View {
    let values: [Double]
    var body: some View {
        Canvas { c, s in
            let step = s.width / 89, off = s.width - CGFloat(max(0, values.count - 1)) * step
            var p = Path()
            for (i, v) in values.enumerated() { let q = CGPoint(x: off + CGFloat(i) * step, y: s.height - 1 - CGFloat(v) * (s.height - 3)); i == 0 ? p.move(to: q) : p.addLine(to: q) }
            c.stroke(p, with: .color(Theme.accent), lineWidth: 1.5)
        }.overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }.accessibilityLabel("Processor use over the last three minutes")
    }
}

// MARK: Settings

struct SettingsView: View {
    @Bindable var app = AppState.shared
    @Bindable var ai = AISettings.shared
    @State private var key = ""
    @State private var viewer = FileViewer.isDefault
    var body: some View {
        Form {
            Section("Files") {
                Toggle("Measure folders automatically", isOn: $app.folderSizes)
                Toggle("Folders before files", isOn: $app.foldersFirst)
                Toggle("Return opens instead of renaming", isOn: $app.returnOpens)
                Toggle("Show the function key bar", isOn: $app.keyBar)
                Toggle("Check for updates automatically", isOn: Binding(get: { Updater.shared.auto }, set: { Updater.shared.auto = $0 }))
            }
            Section("Other apps") {
                Picker("Terminal", selection: Binding(get: { Actions.terminal.id }, set: { app.terminal = $0 })) { ForEach(Actions.installedTerminals, id: \.id) { Text($0.name).tag($0.id) } }
                LabeledContent("Text editor") { Button(app.editor.isEmpty ? "TextEdit" : NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.editor).map { $0.deletingPathExtension().lastPathComponent } ?? "TextEdit") {
                    let p = NSOpenPanel(); p.directoryURL = URL(fileURLWithPath: "/Applications"); p.allowedContentTypes = [.application]
                    if p.runModal() == .OK, let u = p.url, let id = Bundle(url: u)?.bundleIdentifier { app.editor = id } } }
                Toggle("Open folders from other apps in Strata", isOn: $viewer).onChange(of: viewer) { FileViewer.set(viewer) }
                Text("“Show in Finder” will come here instead. Apps that are already open may need restarting.").font(.system(size: 11.5)).foregroundStyle(Theme.text3)
            }
            Section("AI") {
                Picker("Use", selection: $ai.provider) { ForEach(Provider.allCases) { Text($0.rawValue).tag($0) } }
                switch ai.provider {
                case .claude:
                    HStack { SecureField("API key", text: $key, prompt: Text(ai.hasKey ? "Saved in your Keychain" : "sk-ant-…")); Button(key.isEmpty && ai.hasKey ? "Remove" : "Save") { ai.setKey(key); key = ""; Task { await ai.fetchModels() } }.disabled(key.isEmpty && !ai.hasKey) }
                    model($ai.claudeModel)
                case .ollama: TextField("Address", text: $ai.ollamaHost); model($ai.ollamaModel)
                case .mac: Text(AI.macProblem ?? "Ready to use.").foregroundStyle(Theme.text2)
                }
                Text(ai.provider.privacy).font(.system(size: 11.5)).foregroundStyle(Theme.text3)
            }
        }.formStyle(.grouped).scrollContentBackground(.hidden).background(Theme.bg).frame(width: 500, height: 560).tint(Theme.accent).preferredColorScheme(.dark)
        .task(id: ai.provider) { if ai.provider == .ollama || (ai.provider == .claude && ai.hasKey) { await ai.fetchModels() } else { ai.models = []; ai.modelError = nil } }
    }
    @ViewBuilder private func model(_ b: Binding<String>) -> some View {
        HStack { TextField("Model", text: b); Menu("Choose") { ForEach(ai.models, id: \.self) { m in Button(m) { b.wrappedValue = m } } }.fixedSize().disabled(ai.models.isEmpty) }
        if let e = ai.modelError { Text(e).font(.system(size: 11.5)).foregroundStyle(Theme.warn) }
    }
}

/// The system-wide setting other apps follow for "Show in Finder".
enum FileViewer {
    static let key = "NSFileViewer" as CFString
    static var id: String { Bundle.main.bundleIdentifier ?? "com.fintonlabs.strata" }
    static var isDefault: Bool { CFPreferencesCopyValue(key, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String == id }
    static func set(_ on: Bool) {
        CFPreferencesSetValue(key, on ? id as CFString : nil, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        NSWorkspace.shared.setDefaultApplication(at: on ? Bundle.main.bundleURL : finder, toOpen: .folder) { _ in }
    }
}
