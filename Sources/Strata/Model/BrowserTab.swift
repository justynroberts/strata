// MIT License - Copyright (c) fintonlabs.com
import AppKit
import Observation
import StrataCore

enum Location: Hashable {
    case folder(String), recents, tag(String), health
    var path: String? { if case let .folder(p) = self { return p }; return nil }
    var title: String {
        switch self {
        case let .folder(p): return Fmt.name(p)
        case .recents: return "Recents"
        case let .tag(t): return t
        case .health: return "Health"
        }
    }
}

enum ViewMode: String, CaseIterable {
    case list, icons, columns, gallery, map
    var title: String { self == .map ? "Space map" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    var symbol: String {
        switch self {
        case .list: return "list.bullet"
        case .icons: return "square.grid.2x2"
        case .columns: return "rectangle.split.3x1"
        case .gallery: return "photo.on.rectangle"
        case .map: return "square.grid.3x3.square"
        }
    }
}

enum SearchScope: String, CaseIterable { case here = "This folder", below = "Subfolders", everywhere = "This Mac", contents = "Inside files" }

@MainActor @Observable
final class BrowserTab: Identifiable {
    nonisolated let id = UUID()
    private(set) var location: Location
    private(set) var back: [Location] = []
    private(set) var forward: [Location] = []

    private(set) var items: [FileItem] = []
    private(set) var shown: [FileItem] = []
    /// Changes whenever `shown` or an expanded folder does; the AppKit views reload on it.
    private(set) var revision = 0
    var selection: Set<String> = []
    var mode: ViewMode { didSet { defaults.set(mode.rawValue, forKey: "mode"); if mode == .map { loadMap() } else if oldValue == .map { dropUnseen() } } }
    var sort: FileSort { didSet { if let d = try? JSONEncoder().encode(sort) { defaults.set(d, forKey: "sort") }; refilter() } }
    var iconSize: Double { didSet { defaults.set(iconSize, forKey: "iconSize") } }

    var query = "" { didSet { if query != oldValue { search() } } }
    var scope: SearchScope = .here { didSet { if scope != oldValue { search() } } }
    private(set) var searching = false
    private var found: [FileItem]?

    private(set) var loading = false
    private(set) var failure: String?
    private(set) var denied = false
    private(set) var git: GitStatus?
    var renaming: String?
    /// The item views should scroll to.
    var reveal: String?

    private(set) var children: [String: [FileItem]] = [:] { didSet { sortedCache = [:] } }
    @ObservationIgnored private var sortedCache: [String: [FileItem]] = [:]
    private(set) var expanded: Set<String> = []

    private(set) var map: DiskNode?
    private(set) var mapProgress: String?
    var mapFocus: [DiskNode] = []

    @ObservationIgnored private var index: [String: FileItem] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var watcher: Watcher?
    @ObservationIgnored private var spot: Spotlight?
    @ObservationIgnored private var mapCancel: FileJob?
    @ObservationIgnored private var lastPlace: [String: String] = [:]

    init(_ l: Location) {
        location = l
        // The map is something you ask for; a new tab should not start measuring a disk.
        let last = ViewMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .list
        mode = last == .map ? .list : last
        sort = defaults.data(forKey: "sort").flatMap { try? JSONDecoder().decode(FileSort.self, from: $0) } ?? FileSort()
        iconSize = defaults.object(forKey: "iconSize") as? Double ?? 96
        load()
    }

    var path: String? { location.path }
    var isRemote: Bool { path.map(Remote.isRemote) ?? false }
    var url: URL? { path.map { URL(fileURLWithPath: $0) } }
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }
    var isSearching: Bool { !query.isEmpty }

    func item(_ path: String) -> FileItem? { index[path] }
    /// In the order they are shown, so "first selected" means what it looks like.
    var selected: [FileItem] {
        if selection.isEmpty { return [] }
        let top = shown.filter { selection.contains($0.path) }
        if top.count == selection.count { return top }
        let known = Set(top.map(\.path))
        return top + selection.subtracting(known).sorted().compactMap { index[$0] ?? FileItem(url: URL(fileURLWithPath: $0)) }
    }

    // MARK: Navigation

    func go(_ l: Location, select: String? = nil) {
        if l == location { if let s = select { selection = [s]; reveal = s }; return }
        back.append(location); forward = []
        move(to: l, select: select)
    }
    func goBack() { if let l = back.popLast() { let from = path; forward.append(location); move(to: l, select: from) } }
    func goForward() { if let l = forward.popLast() { back.append(location); move(to: l, select: nil) } }
    func goUp() {
        guard let p = path, p != "/", Remote.place(p)?.path != "/" else { return }
        go(.folder((p as NSString).deletingLastPathComponent), select: p)
    }
    /// Follows the column view without adding a step to history for every arrow press.
    func slide(to p: String, select: Set<String>) {
        if p != path { remember(); location = .folder(p); reset(); load() }
        selection = select
    }

    private func remember() { if let p = path, let s = selection.first, selection.count == 1 { lastPlace[p] = s } }
    private func move(to l: Location, select: String?) {
        remember()
        location = l
        let wanted = select ?? l.path.flatMap { lastPlace[$0] }
        reset()
        if let w = wanted { selection = [w]; reveal = w }
        if let p = l.path { AppState.shared.visited(p) }
        load()
    }
    private func reset() {
        selection = []; renaming = nil; items = []; shown = []; index = [:]; children = [:]; expanded = []
        failure = nil; denied = false; git = nil; found = nil; map = nil; mapFocus = []; mapCancel?.cancel()
        spot?.stop(); searchGeneration += 1; searching = false
        if !query.isEmpty { query = "" }
        scope = .here
        revision += 1
    }

    // MARK: Loading

    /// After something changed elsewhere. A server that has failed is left alone, or it would ask for the password again each time.
    func reload() { if isRemote, failure != nil { return }; load() }

    /// Runs a saved search: the place first, because going somewhere clears the search field.
    func run(_ s: SavedSearch) {
        go(.folder(s.folder)); scope = SearchScope(rawValue: s.scope) ?? .below; query = s.query
    }

    func load() {
        generation += 1
        let g = generation
        switch location {
        case let .folder(p):
            loading = items.isEmpty
            let hidden = AppState.shared.showHidden, open = expanded
            if isRemote { loadRemote(p, hidden); return }
            if watcher == nil || watchedPath != p { watch(p) }
            Task.detached(priority: .userInitiated) {
                let r = Result { try DirectoryLoader.load(URL(fileURLWithPath: p), showHidden: hidden) }
                var kids: [String: [FileItem]] = [:]
                for e in open { kids[e] = try? DirectoryLoader.load(URL(fileURLWithPath: e), showHidden: hidden) }
                let loaded = kids
                await MainActor.run { if g == self.generation { self.apply(r, loaded) } }
                let status = GitStatus.load(URL(fileURLWithPath: p))
                await MainActor.run { if g == self.generation, self.git != status { self.git = status; self.revision += 1 } }
            }
            if mode == .map { loadMap() }
        case .recents:
            let since = Date().addingTimeInterval(-14 * 86400) as NSDate
            ask(NSPredicate(format: "kMDItemLastUsedDate > %@ && kMDItemContentTypeTree != 'public.folder'", since), sort: "kMDItemLastUsedDate", limit: 300, g)
        case let .tag(t):
            ask(NSPredicate(format: "kMDItemUserTags == %@", t), sort: nil, limit: 2000, g)
        case .health:
            watcher = nil; loading = false
        }
    }

    @ObservationIgnored private var fetching: String?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var ticket = 0
    /// One request at a time for each folder, or every refresh would add another one waiting on a slow server.
    private func loadRemote(_ p: String, _ hidden: Bool) {
        watcher = nil
        if fetching == p { again = true; return }
        fetching = p; again = false; ticket += 1
        let mine = ticket
        Task {
            let r = await onOwnThread { Result { try DirectoryLoader.load(URL(fileURLWithPath: p), showHidden: hidden) } }
            // By number, not by path: an older answer for this same folder may still be on its way.
            guard ticket == mine else { return }
            fetching = nil
            guard path == p else { return }
            apply(r, [:])
            if again, failure == nil { load() }
        }
    }

    private func ask(_ p: NSPredicate, sort: String?, limit: Int, _ g: Int) {
        watcher = nil
        loading = true
        spot = Spotlight(p, scope: location == .recents ? NSHomeDirectory() : nil, limit: limit, sort: sort) { [weak self] paths, late in
            Task.detached {
                let f = paths.filter { !$0.contains("/Library/") }.compactMap { FileItem(url: URL(fileURLWithPath: $0)) }
                await MainActor.run {
                    guard let self, g == self.generation else { return }
                    self.apply(late ? .failure(FileOpError("Spotlight didn’t answer. It may still be indexing this Mac.")) : .success(f), [:])
                }
            }
        }
    }

    @ObservationIgnored private var watchedPath = ""
    private func watch(_ p: String) {
        watchedPath = p
        watcher = Watcher(p) { [weak self] changed in
            MainActor.assumeIsolated {
                guard let self, self.path == p else { return }
                var mine = false
                for c in changed {
                    if c == p || self.expanded.contains(c) { mine = true }
                    // Something deeper moved: the direct child above it needs measuring again.
                    if c.count > p.count, c.hasPrefix(p == "/" ? "/" : p + "/") {
                        let rest = c.dropFirst(p == "/" ? 1 : p.count + 1)
                        StatsStore.shared.invalidate((p == "/" ? "" : p) + "/" + (rest.split(separator: "/").first ?? ""))
                    }
                }
                if mine { self.load() } else { self.remeasureSoon() }
            }
        }
    }
    @ObservationIgnored private var remeasure: DispatchWorkItem?
    private func remeasureSoon() {
        guard remeasure == nil else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.remeasure = nil; self?.measure() } }
        remeasure = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: w)
    }
    func measure(force: Bool = false) {
        guard let p = path, !isRemote, force || (AppState.shared.folderSizes && StatsStore.measurable(parent: p)) else { return }
        if let v = AppState.shared.volumes.filter({ p.hasPrefix($0.path) }).max(by: { $0.path.count < $1.path.count }), !v.local, !force { return }
        StatsStore.shared.request(items + children.values.flatMap { $0 })
    }

    private func apply(_ r: Result<[FileItem], Error>, _ kids: [String: [FileItem]]) {
        loading = false
        switch r {
        case let .success(list):
            failure = nil; denied = false
            if list == items, kids == children, revision > 0, !list.isEmpty { return }
            items = list
            children = kids
            expanded = expanded.intersection(kids.keys)
            index = Dictionary((list + kids.values.flatMap { $0 }).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            refilter()
            if found != nil { search() }
            measure()
        case let .failure(e):
            items = []; shown = []; selection = []; revision += 1
            let code = (e as NSError).code
            // EPERM is macOS privacy, which Full Disk Access fixes. EACCES is ordinary permissions, which it does not.
            let posix = ((e as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code
            denied = code == NSFileReadNoPermissionError && posix != Int(EACCES)
            failure = code == NSFileReadNoSuchFileError || code == NSFileNoSuchFileError ? "This folder isn’t there any more."
                : denied ? "macOS is keeping this folder private." : code == NSFileReadNoPermissionError ? "You don’t have permission to open this folder." : e.localizedDescription
        }
    }

    func refilter() {
        let app = AppState.shared, stats = StatsStore.shared.stats
        var list = found ?? items
        if found == nil, !query.isEmpty { let q = SearchQuery(query); list = list.filter(q.matches) }
        let keep = location == .recents && found == nil
        shown = keep ? list : sort.sort(list, foldersFirst: app.foldersFirst) { stats[$0]?.bytes }
        sortedCache = [:]
        dropUnseen()
        revision += 1
    }
    /// Nothing stays selected once it is out of sight, or Trash would act on something the person can't see.
    private func dropUnseen() {
        guard !loading, !selection.isEmpty else { return }
        // The map shows every level at once.
        if mode == .map, !isSearching {
            let there = selection.filter { index[$0] != nil || FileOps.exists(URL(fileURLWithPath: $0)) }
            if there != selection { selection = there }
            return
        }
        var seen = Set<String>()
        func visit(_ l: [FileItem]) { for f in l { seen.insert(f.path); if !isSearching, expanded.contains(f.path), let k = children[f.path] { visit(k) } } }
        visit(shown)
        let left = selection.intersection(seen)
        if left != selection { selection = left }
    }
    func sortedChildren(_ p: String) -> [FileItem] {
        // Asked for once per row, so it is sorted once per change.
        if let hit = sortedCache[p] { return hit }
        let stats = StatsStore.shared.stats
        let list = sort.sort(children[p] ?? [], foldersFirst: AppState.shared.foldersFirst) { stats[$0]?.bytes }
        sortedCache[p] = list
        return list
    }

    func expand(_ p: String) {
        // Opening a triangle waits for the folder, which a server may take seconds to send.
        if Remote.isRemote(p) { return }
        guard children[p] == nil || !expanded.contains(p) else { return }
        let kids = (try? DirectoryLoader.load(URL(fileURLWithPath: p), showHidden: AppState.shared.showHidden)) ?? []
        children[p] = kids; expanded.insert(p)
        for k in kids { index[k.path] = k }
        measure()
    }
    func collapse(_ p: String) {
        for e in expanded where e == p || e.hasPrefix(p + "/") { expanded.remove(e); children[e] = nil }
        dropUnseen()
    }

    // MARK: Search

    private func search() {
        searchGeneration += 1
        let g = searchGeneration
        spot?.stop()
        let q = SearchQuery(query)
        guard !q.isEmpty, scope != .here, let p = path, !isRemote else {
            searching = false
            if found != nil { found = nil }
            refilter()
            return
        }
        searching = true
        let finish: @MainActor ([FileItem]) -> Void = { [weak self] list in
            guard let self, g == self.searchGeneration else { return }
            self.searching = false
            self.found = list
            for f in list { self.index[f.path] = f }
            self.refilter()
        }
        let hidden = AppState.shared.showHidden
        // Wait for a pause in typing before walking a disk.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, g == self.searchGeneration else { return }
            if self.scope == .below {
                let stop = FileJob(label: ""); self.mapCancel?.cancel(); self.mapCancel = stop
                Task.detached(priority: .userInitiated) {
                    var out: [FileItem] = []
                    let en = FileManager.default.enumerator(at: URL(fileURLWithPath: p), includingPropertiesForKeys: [.nameKey],
                                                            options: hidden ? [.skipsPackageDescendants] : [.skipsHiddenFiles, .skipsPackageDescendants])
                    while let u = en?.nextObject() as? URL, out.count < 5000, !stop.isCancelled {
                        if q.matches(name: u.lastPathComponent), let f = FileItem(url: u), q.matches(f) { out.append(f) }
                    }
                    let list = out
                    await finish(list)
                }
            } else {
                var parts: [NSPredicate] = []
                for w in q.words {
                    parts.append(self.scope == .contents ? NSPredicate(format: "kMDItemTextContent CONTAINS[cd] %@", w)
                                                         : NSPredicate(format: "kMDItemFSName CONTAINS[cd] %@", w))
                }
                // Asked of Spotlight too: it returns only so many, and filtering those afterwards could leave none.
                if let e = q.endings {
                    let any = e.map { NSPredicate(format: "kMDItemFSName ENDSWITH[c] %@", "." + $0) }
                    parts.append(any.count == 1 ? any[0] : NSCompoundPredicate(orPredicateWithSubpredicates: any))
                }
                if parts.isEmpty { parts = [NSPredicate(format: "kMDItemFSName LIKE '*'")] }
                let wordless = { var c = q; if self.scope == .contents { c.words = [] }; return c }()
                self.spot = Spotlight(NSCompoundPredicate(andPredicateWithSubpredicates: parts), scope: self.scope == .contents ? p : nil) { paths, _ in
                    Task.detached {
                        let list = paths.compactMap { FileItem(url: URL(fileURLWithPath: $0)) }.filter(wordless.matches)
                        await finish(list)
                    }
                }
            }
        }
    }

    // MARK: Space map

    func loadMap(force: Bool = false) {
        guard let p = path, !isRemote, force || map?.path != p else { return }
        mapCancel?.cancel()
        let job = FileJob(label: ""); mapCancel = job
        map = nil; mapFocus = []; mapProgress = "Measuring…"
        Task.detached(priority: .userInitiated) {
            let node = FolderScanner.scan(p, tree: true, cancelled: { job.isCancelled }) { n, b in
                guard n % 16384 == 0 else { return }
                DispatchQueue.main.async { if !job.isCancelled { self.mapProgress = "\(n.formatted()) items, \(Fmt.bytes(b))" } }
            }
            await MainActor.run {
                guard !job.isCancelled else { return }
                self.mapProgress = node == nil ? "This folder couldn’t be measured." : nil
                self.map = node
                if let n = node {
                    self.mapFocus = [n]
                    StatsStore.shared.set(p, n.stats)
                    for c in n.children where c.isDirectory { StatsStore.shared.set(c.path, c.stats) }
                }
            }
        }
    }
}
