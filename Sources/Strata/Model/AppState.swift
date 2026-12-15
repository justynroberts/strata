// MIT License - Copyright (c) fintonlabs.com
import AppKit
import Observation
import StrataCore

let defaults: UserDefaults = {
    #if DEBUG
    if let s = ProcessInfo.processInfo.environment["STRATA_DEFAULTS"] { return UserDefaults(suiteName: s)! }
    #endif
    return .standard
}()

struct Volume: Identifiable, Equatable {
    let path: String, name: String
    let total: Int64, free: Int64
    let ejectable: Bool, local: Bool
    var id: String { path }
}

struct Favourite: Codable, Identifiable, Equatable {
    var path: String
    var name: String
    var id: String { path }
}

/// A search worth keeping: what to look for, and where.
struct SavedSearch: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String, query: String, scope: String, folder: String
}

@MainActor @Observable
final class RunningJob: Identifiable {
    let job: FileJob
    let detail: String
    var snap = FileJob.Snapshot()
    nonisolated var id: UUID { job.id }
    init(_ j: FileJob, detail: String) { job = j; self.detail = detail }
}

@MainActor @Observable
final class AppState {
    static let shared = AppState()

    var favourites: [Favourite] { didSet { save(favourites, "favourites") } }
    var searches: [SavedSearch] { didSet { save(searches, "searches") } }
    /// Key files chosen for servers, by host. Only the path is kept.
    var serverKeys: [String: String] { didSet { defaults.set(serverKeys, forKey: "serverKeys"); SFTPPool.shared.use(keys: serverKeys) } }
    /// Folders on servers, as Remote paths. Passwords are in ServerSecrets.
    var servers: [String] { didSet { defaults.set(servers, forKey: "servers") } }
    var volumes: [Volume] = []
    var tray: [URL] = []
    var jobs: [RunningJob] = []
    var undoStack: [UndoRecord] = []
    var redoStack: [UndoRecord] = []
    var undoing = false
    /// Undo, Trash and Delete in progress. They have no progress row, but quitting must still wait for them.
    var working = 0
    var idle: Bool { jobs.isEmpty && working == 0 }
    /// Visit counts with the last visit, for ranking jump targets.
    var visits: [String: [Double]] { didSet { save(visits, "visits") } }
    var cutPaths: Set<String> = []
    var cutChange = -1

    var showHidden: Bool { didSet { defaults.set(showHidden, forKey: "showHidden") } }
    var foldersFirst: Bool { didSet { defaults.set(foldersFirst, forKey: "foldersFirst") } }
    var folderSizes: Bool { didSet { defaults.set(folderSizes, forKey: "folderSizes") } }
    var returnOpens: Bool { didSet { defaults.set(returnOpens, forKey: "returnOpens") } }
    var keyBar: Bool { didSet { defaults.set(keyBar, forKey: "keyBar") } }
    var terminal: String { didSet { defaults.set(terminal, forKey: "terminal") } }
    var editor: String { didSet { defaults.set(editor, forKey: "editor") } }

    @ObservationIgnored var windows: [WindowModel] = []
    @ObservationIgnored private var timer: Timer?

    private init() {
        defaults.register(defaults: ["foldersFirst": true, "folderSizes": true, "keyBar": true])
        showHidden = defaults.bool(forKey: "showHidden")
        foldersFirst = defaults.bool(forKey: "foldersFirst")
        folderSizes = defaults.bool(forKey: "folderSizes")
        returnOpens = defaults.bool(forKey: "returnOpens")
        keyBar = defaults.bool(forKey: "keyBar")
        terminal = defaults.string(forKey: "terminal") ?? ""
        editor = defaults.string(forKey: "editor") ?? ""
        func read<T: Decodable>(_ k: String, _: T.Type) -> T? { defaults.data(forKey: k).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
        visits = read("visits", [String: [Double]].self) ?? [:]
        searches = read("searches", [SavedSearch].self) ?? []
        let keys = defaults.dictionary(forKey: "serverKeys") as? [String: String] ?? [:]
        serverKeys = keys; SFTPPool.shared.use(keys: keys)
        servers = (defaults.stringArray(forKey: "servers") ?? []).filter(Remote.isRemote)
        let h = NSHomeDirectory()
        favourites = read("favourites", [Favourite].self) ?? [h, h + "/Desktop", h + "/Documents", h + "/Downloads", "/Applications"]
            .map { Favourite(path: $0, name: Fmt.name($0)) }
        refreshVolumes()
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { AppState.shared.refreshVolumes() } }
        }
    }

    private func save<T: Encodable>(_ v: T, _ k: String) { defaults.set(try? JSONEncoder().encode(v), forKey: k) }

    func refreshVolumes() {
        // A dead network share can stall for a long time, so never ask on the main thread.
        Task.detached {
            let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                             .volumeAvailableCapacityKey, .volumeIsEjectableKey, .volumeIsLocalKey, .volumeIsRemovableKey, .volumeIsInternalKey]
            let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? []
            let v: [Volume] = urls.compactMap { u in
                guard let r = try? u.resourceValues(forKeys: keys) else { return nil }
                let important = r.volumeAvailableCapacityForImportantUsage ?? 0
                return Volume(path: u.path, name: r.volumeName ?? u.lastPathComponent, total: Int64(r.volumeTotalCapacity ?? 0),
                              free: important > 0 ? important : Int64(r.volumeAvailableCapacity ?? 0),
                              ejectable: u.path != "/" && ((r.volumeIsEjectable ?? false) || (r.volumeIsRemovable ?? false) || !(r.volumeIsInternal ?? true) || !(r.volumeIsLocal ?? true)),
                              local: r.volumeIsLocal ?? true)
            }
            await MainActor.run { if AppState.shared.volumes != v { AppState.shared.volumes = v } }
        }
    }

    func visited(_ path: String) {
        visits[path] = [(visits[path]?.first ?? 0) + 1, Date().timeIntervalSince1970]
        if visits.count > 300, let old = visits.min(by: { $0.value[1] < $1.value[1] }) { visits[old.key] = nil }
    }
    func rank(_ path: String) -> Double {
        guard let v = visits[path], v.count == 2 else { return 0 }
        let days = (Date().timeIntervalSince1970 - v[1]) / 86400
        return log2(v[0] + 1) * 6 / (1 + days / 7)
    }
    var recentFolders: [String] { visits.keys.sorted { (visits[$0]?.last ?? 0) > (visits[$1]?.last ?? 0) } }

    func toggleFavourite(_ path: String) {
        if favourites.contains(where: { $0.path == path }) { favourites.removeAll { $0.path == path } }
        else { favourites.append(Favourite(path: path, name: Fmt.name(path))) }
    }

    func push(_ r: UndoRecord) {
        guard !r.steps.isEmpty else { return }
        undoStack.append(r); redoStack = []
        if undoStack.count > 60 { undoStack.removeFirst() }
    }

    func start(_ j: RunningJob) {
        jobs.append(j)
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { _ in
                MainActor.assumeIsolated {
                    for j in AppState.shared.jobs { let s = j.job.snapshot; if s != j.snap { j.snap = s } }
                }
            }
        }
    }
    func finish(_ j: RunningJob) {
        jobs.removeAll { $0.id == j.id }
        if jobs.isEmpty { timer?.invalidate(); timer = nil }
        refreshVolumes()
    }

    func addToTray(_ urls: [URL]) {
        for u in urls where !tray.contains(where: { $0.path == u.path }) { tray.append(u) }
    }
}

/// Folder measurements, filled in from the background and shared by every view.
@MainActor @Observable
final class StatsStore {
    static let shared = StatsStore()
    private(set) var stats: [String: FolderStats] = [:]
    /// Bumped at most four times a second, however many folders finish.
    private(set) var revision = 0
    @ObservationIgnored private var modified: [String: Date] = [:]
    @ObservationIgnored private var pending: [String: Operation] = [:]
    @ObservationIgnored private var scheduled = false
    @ObservationIgnored private let queue: OperationQueue = {
        let q = OperationQueue(); q.maxConcurrentOperationCount = 3; q.qualityOfService = .utility; return q
    }()

    /// Measuring these unasked would raise a privacy prompt per folder, or crawl the whole disk.
    static func measurable(parent: String) -> Bool {
        if Remote.isRemote(parent) { return false }
        let h = NSHomeDirectory()
        if [h, "/", "/Users", "/System", "/Volumes", "/private", "/Library"].contains(parent) { return false }
        return !parent.hasPrefix(h + "/Library") && !parent.hasPrefix("/System/")
    }

    func request(_ items: [FileItem], force: Bool = false) {
        for f in items where f.isBrowsable && !f.isSymlink && pending[f.path] == nil {
            if !force, modified[f.path] == f.modified, stats[f.path] != nil { continue }
            let path = f.path, stamp = f.modified
            let op = BlockOperation()
            op.addExecutionBlock { [unowned op] in
                let n = FolderScanner.scan(path, cancelled: { op.isCancelled })
                let cancelled = op.isCancelled
                DispatchQueue.main.async {
                    self.pending[path] = nil
                    guard !cancelled else { return }
                    self.modified[path] = stamp
                    if self.stats[path] != n?.stats { self.stats[path] = n?.stats; self.bump() }
                }
            }
            pending[path] = op
            queue.addOperation(op)
        }
    }

    func set(_ path: String, _ s: FolderStats) { if stats[path] != s { stats[path] = s; bump() } }
    func isPending(_ path: String) -> Bool { pending[path] != nil }

    /// A change deep inside does not touch the folder's own date, so events have to say so.
    func invalidate(_ path: String) { modified[path] = nil }

    func cancelOutside(_ parents: Set<String>) {
        for (p, op) in pending where !parents.contains((p as NSString).deletingLastPathComponent) { op.cancel() }
    }

    private func bump() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.scheduled = false; self.revision += 1 }
    }
}
