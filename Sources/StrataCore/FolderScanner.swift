// MIT License - Copyright (c) fintonlabs.com
import Darwin
import Foundation

public struct FolderStats: Equatable, Sendable {
    public var bytes: Int64 = 0
    public var files = 0
    public var folders = 0
    public var byKind: [FileKind: Int64] = [:]
    public var unreadable = 0
    public init() {}

    mutating func add(_ o: FolderStats) {
        bytes += o.bytes; files += o.files; folders += o.folders; unreadable += o.unreadable
        for (k, v) in o.byKind { byKind[k, default: 0] += v }
    }
    /// Largest share first; the order the strata are drawn in.
    public var layers: [(kind: FileKind, bytes: Int64)] {
        byKind.filter { $0.value > 0 }.map { (kind: $0.key, bytes: $0.value) }
            .sorted { $0.bytes == $1.bytes ? $0.kind.rawValue < $1.kind.rawValue : $0.bytes > $1.bytes }
    }
}

/// One box on the space map.
public final class DiskNode: @unchecked Sendable {
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let kind: FileKind
    public internal(set) var stats: FolderStats
    public internal(set) var children: [DiskNode]
    /// Stands for the many small items that were folded together.
    public let isRemainder: Bool
    public var bytes: Int64 { stats.bytes }

    init(name: String, path: String, isDirectory: Bool, kind: FileKind, stats: FolderStats, children: [DiskNode] = [], isRemainder: Bool = false) {
        self.name = name; self.path = path; self.isDirectory = isDirectory
        self.kind = kind; self.stats = stats; self.children = children; self.isRemainder = isRemainder
    }
}

public enum FolderScanner {
    /// Counting both size and blocks keeps sparse disk images and files that only live in
    /// iCloud from claiming space they do not use.
    static func weight(_ st: stat) -> Int64 {
        (st.st_mode & S_IFMT) == S_IFREG ? min(Int64(st.st_size), Int64(st.st_blocks) * 512) : 0
    }

    static func quickSize(_ url: URL, cancelled: @escaping () -> Bool = { false }) -> Int64 {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return 0 }
        if (st.st_mode & S_IFMT) != S_IFDIR { return weight(st) }
        return scan(url.path, cancelled: cancelled)?.stats.bytes ?? 0
    }

    private struct Frame { var name: String; var path: String; var forced: FileKind?; var stats = FolderStats(); var children: [DiskNode] = [] }

    /// Walks a folder once. Returns nil if cancelled or unreadable. With `tree`, keeps the
    /// biggest `keep` children per folder and folds the rest, so a whole home folder fits in memory.
    public static func scan(_ path: String, tree: Bool = false, keep: Int = 160,
                            cancelled: () -> Bool = { false }, progress: ((Int, Int64) -> Void)? = nil) -> DiskNode? {
        // Never pull iCloud contents down just to measure them.
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        guard let root = strdup(path) else { return nil }
        defer { free(root) }
        var argv: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return nil }
        defer { fts_close(fts) }

        // The Data volume is visible twice from "/"; other disks are not part of this one.
        let skip: Set<String> = path == "/" ? ["/System/Volumes", "/Volumes", "/dev"] : []
        var stack: [Frame] = []
        var seenLinks = Set<UInt64>()
        var count = 0, bytes: Int64 = 0

        while let e = fts_read(fts) {
            count += 1
            if count & 0x3FF == 0 {
                if cancelled() { return nil }
                progress?(count, bytes)
            }
            let info = Int32(e.pointee.fts_info)
            switch info {
            case FTS_D:
                let p = String(cString: e.pointee.fts_path)
                if skip.contains(p) { fts_set(fts, e, FTS_SKIP); continue }
                let name = (p as NSString).lastPathComponent
                let k = FileKind.of(ext: (name as NSString).pathExtension, isDirectory: true)
                // Inside a bundle everything belongs to the bundle.
                stack.append(Frame(name: name, path: p, forced: stack.last?.forced ?? (stack.isEmpty || k == .folder ? nil : k)))
            case FTS_DP:
                guard var f = stack.popLast() else { continue }
                if f.children.count > keep {
                    f.children.sort { $0.bytes > $1.bytes }
                    var rest = FolderStats()
                    let tail = f.children[keep...]
                    for c in tail { rest.add(c.stats) }
                    let n = tail.count
                    f.children.removeSubrange(keep...)
                    if rest.bytes > 0 {
                        f.children.append(DiskNode(name: "\(n) smaller items", path: f.path, isDirectory: false,
                                                   kind: rest.layers.first?.kind ?? .other, stats: rest, isRemainder: true))
                    }
                }
                f.children.sort { $0.bytes > $1.bytes }
                let node = DiskNode(name: f.name, path: f.path, isDirectory: true, kind: f.forced ?? .folder, stats: f.stats, children: f.children)
                if stack.isEmpty { return cancelled() ? nil : node }
                stack[stack.count - 1].stats.add(f.stats)
                stack[stack.count - 1].stats.folders += 1
                if tree { stack[stack.count - 1].children.append(node) }
            case FTS_DNR, FTS_ERR, FTS_NS:
                // A folder that can't be read arrives as FTS_D then FTS_DNR, with no FTS_DP.
                if info == FTS_DNR, let f = stack.last, f.path == String(cString: e.pointee.fts_path) {
                    stack.removeLast()
                    if stack.isEmpty { return nil }
                }
                if !stack.isEmpty { stack[stack.count - 1].stats.unreadable += 1 }
            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                guard !stack.isEmpty, let st = e.pointee.fts_statp else { continue }
                var w = weight(st.pointee)
                if st.pointee.st_nlink > 1, !seenLinks.insert(UInt64(st.pointee.st_ino)).inserted { w = 0 }
                bytes += w
                let i = stack.count - 1
                let name = withUnsafePointer(to: &e.pointee.fts_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.fts_namelen) + 1) { String(cString: $0) }
                }
                let k = stack[i].forced ?? FileKind.of(ext: (name as NSString).pathExtension)
                stack[i].stats.files += 1
                stack[i].stats.bytes += w
                if w > 0 { stack[i].stats.byKind[k, default: 0] += w }
                if tree, w > 0 {
                    var s = FolderStats(); s.bytes = w; s.files = 1; s.byKind = [k: w]
                    stack[i].children.append(DiskNode(name: name, path: stack[i].path == "/" ? "/" + name : stack[i].path + "/" + name,
                                                      isDirectory: false, kind: k, stats: s))
                }
            default: break
            }
        }
        return nil
    }
}
