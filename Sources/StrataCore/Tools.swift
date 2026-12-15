// MIT License - Copyright (c) fintonlabs.com
import CryptoKit
import Foundation

public enum Shell {
    /// Runs a tool by absolute path with separate arguments. No shell, so names need no quoting.
    public static func run(_ tool: String, _ args: [String], cwd: URL? = nil) throws -> (status: Int32, out: Data, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.currentDirectoryURL = cwd
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        try p.run()
        // Drain both at once or a chatty tool fills one pipe and hangs.
        var errData = Data()
        let g = DispatchGroup()
        DispatchQueue.global().async(group: g) { errData = err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        g.wait()
        p.waitUntilExit()
        return (p.terminationStatus, data, String(decoding: errData, as: UTF8.self))
    }
}

public enum Archive {
    public static func canExtract(_ name: String) -> Bool {
        let n = name.lowercased()
        return [".zip", ".tar", ".tgz", ".tar.gz", ".tar.bz2", ".tbz", ".tar.xz", ".txz", ".7z", ".rar", ".jar", ".tar.zst"].contains { n.hasSuffix($0) }
    }

    public static func zip(_ items: [URL], in dir: URL) throws -> OpResult {
        guard let first = items.first else { throw FileOpError("Nothing to compress.") }
        let name = items.count == 1 ? FileOps.split(first.lastPathComponent).base : "Archive"
        let target = FileOps.uniqueURL(dir.appendingPathComponent(name + ".zip"))
        let temp = dir.appendingPathComponent(".strata-partial-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: temp) }
        // ditto, as Finder uses, because tar drops tags and resource forks from a zip.
        var args = ["-c", "-k", "--sequesterRsrc"]
        let stage = dir.appendingPathComponent(".strata-partial-\(UUID().uuidString)")
        defer { FileOps.discard(stage) }
        if items.count == 1 { args += ["--keepParent", first.path] }
        else {
            // Several items are gathered first (free on APFS). Two with one name both get in.
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
            for u in items { try FileOps.copy(u, to: FileOps.uniqueURL(stage.appendingPathComponent(u.lastPathComponent)), job: FileJob(label: "")) }
            args.append(stage.path)
        }
        let r = try Shell.run("/usr/bin/ditto", args + [temp.path])
        guard r.status == 0 else { throw FileOpError(r.err.isEmpty ? "Compressing failed." : r.err) }
        try FileManager.default.moveItem(at: temp, to: target)
        return OpResult(record: UndoRecord(label: "Compress", steps: [.created(target)]), produced: [target])
    }

    /// Always unpacks into a fresh folder, then lifts a lone top-level item out of it.
    public static func extract(_ archive: URL, in dir: URL) throws -> OpResult {
        let fm = FileManager.default
        let temp = dir.appendingPathComponent(".strata-partial-\(UUID().uuidString)")
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        // ditto puts tags and resource forks back. Downloads go through tar, which passes the quarantine flag on to what it unpacks.
        let own = archive.pathExtension.lowercased() == "zip" && getxattr(archive.path, "com.apple.quarantine", nil, 0, 0, 0) < 0
        // ditto does not notice damage. Reading the whole archive through tar checks every file in it.
        if own {
            let t = try Shell.run("/usr/bin/tar", ["-cf", "/dev/null", "@" + archive.path])
            guard t.status == 0 else { throw FileOpError("This archive is damaged or can’t be read. \(t.err)") }
        }
        var r = try Shell.run(own ? "/usr/bin/ditto" : "/usr/bin/tar", own ? ["-x", "-k", archive.path, temp.path] : ["-xf", archive.path, "-C", temp.path])
        if own, r.status != 0 {
            try fm.removeItem(at: temp); try fm.createDirectory(at: temp, withIntermediateDirectories: false)
            r = try Shell.run("/usr/bin/tar", ["-xf", archive.path, "-C", temp.path])
        }
        guard r.status == 0 else { throw FileOpError(r.err.isEmpty ? "This archive couldn’t be opened." : r.err) }
        let inside = try fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil).filter { $0.lastPathComponent != "__MACOSX" }
        let target: URL
        if inside.count == 1 {
            target = FileOps.uniqueURL(dir.appendingPathComponent(inside[0].lastPathComponent))
            try fm.moveItem(at: inside[0], to: target)
        } else {
            target = FileOps.uniqueURL(dir.appendingPathComponent(FileOps.split(archive.lastPathComponent).base))
            try fm.moveItem(at: temp, to: target)
        }
        return OpResult(record: UndoRecord(label: "Extract", steps: [.created(target)]), produced: [target])
    }
}

public enum Checksum {
    public static func sha256(_ url: URL, limit: Int? = nil, cancelled: () -> Bool = { false }) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var sha = SHA256()
        var left = limit ?? .max
        while left > 0 {
            if cancelled() { throw CancellationError() }
            let more: Bool = try autoreleasepool {
                guard let d = try h.read(upToCount: min(left, 1 << 20)), !d.isEmpty else { return false }
                sha.update(data: d); left -= d.count
                return true
            }
            if !more { break }
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public struct DuplicateGroup: Identifiable, Sendable {
    public let id: String
    public let size: Int64
    public let files: [URL]
    public var wasted: Int64 { size * Int64(files.count - 1) }
}

public enum Duplicates {
    /// Size, then the first 64 KB, then everything: most files are ruled out without reading them.
    public static func find(in root: URL, minSize: Int64 = 4096, cancelled: () -> Bool = { false },
                            progress: ((String) -> Void)? = nil) -> [DuplicateGroup] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .fileAllocatedSizeKey, .isSymbolicLinkKey]
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var bySize: [Int64: [URL]] = [:]
        var n = 0
        for case let u as URL in en {
            if cancelled() { return [] }
            n += 1
            if n % 2000 == 0 { progress?("Looked at \(n) files") }
            guard let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true, v.isSymbolicLink != true,
                  let s = v.fileSize, Int64(s) >= minSize, (v.fileAllocatedSize ?? 1) > 0 else { continue }
            bySize[Int64(s), default: []].append(u)
        }
        func split(_ urls: [URL], limit: Int?) -> [[URL]] {
            var g: [String: [URL]] = [:]
            for u in urls {
                if cancelled() { return [] }
                if let h = try? Checksum.sha256(u, limit: limit, cancelled: cancelled) { g[h, default: []].append(u) }
            }
            return g.values.filter { $0.count > 1 }
        }
        var out: [DuplicateGroup] = []
        for (size, urls) in bySize where urls.count > 1 {
            if cancelled() { return [] }
            // Hard links are one file with two names; deleting one frees nothing.
            var inodes = Set<UInt64>()
            let distinct = urls.filter {
                var st = stat()
                return lstat($0.path, &st) == 0 && inodes.insert(UInt64(st.st_ino)).inserted
            }
            guard distinct.count > 1 else { continue }
            progress?("Comparing \(urls[0].lastPathComponent)")
            for partial in split(distinct, limit: 65536) {
                for full in size <= 65536 ? [partial] : split(partial, limit: nil) {
                    let files = full.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                    out.append(DuplicateGroup(id: files[0].path, size: size, files: files))
                }
            }
        }
        return out.sorted { $0.wasted > $1.wasted }
    }
}

public struct GitStatus: Equatable, Sendable {
    public enum State: Int, Comparable, Sendable {
        case untracked = 1, staged, modified, conflict
        public static func < (a: State, b: State) -> Bool { a.rawValue < b.rawValue }
        public var title: String {
            switch self { case .untracked: return "New"; case .staged: return "Staged"; case .modified: return "Modified"; case .conflict: return "Conflict" }
        }
    }
    public var root: String
    public var branch = ""
    public var ahead = 0
    public var behind = 0
    /// Absolute path to state. Folders carry the strongest state of anything inside.
    public var states: [String: State] = [:]
    public var changes = 0

    static let tool: String? = {
        // /usr/bin/git is a stub that pops up an installer on a Mac without the developer tools.
        ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git",
         "/Applications/Xcode.app/Contents/Developer/usr/bin/git"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    public static func root(of dir: URL) -> String? {
        var u = dir
        while u.path != "/" {
            if FileManager.default.fileExists(atPath: u.appendingPathComponent(".git").path) { return u.path }
            u.deleteLastPathComponent()
        }
        return nil
    }

    public static func load(_ dir: URL) -> GitStatus? {
        guard let tool, let root = root(of: dir) else { return nil }
        // Browsing must never run something a repository asked for: fsmonitor is a command hook.
        guard let r = try? Shell.run(tool, ["-c", "core.fsmonitor=false", "--no-optional-locks", "-C", root,
                                            "status", "--porcelain=v1", "-b", "-z", "--ignore-submodules"]), r.status == 0 else { return nil }
        return parse(r.out, root: root)
    }

    static func parse(_ data: Data, root: String) -> GitStatus {
        var g = GitStatus(root: root)
        let parts = data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        var i = 0
        while i < parts.count {
            let p = parts[i]; i += 1
            if p.hasPrefix("## ") {
                var s = String(p.dropFirst(3))
                if let r = s.range(of: " [") {
                    for bit in s[r.upperBound...].dropLast().components(separatedBy: ", ") {
                        if bit.hasPrefix("ahead ") { g.ahead = Int(bit.dropFirst(6)) ?? 0 }
                        if bit.hasPrefix("behind ") { g.behind = Int(bit.dropFirst(7)) ?? 0 }
                    }
                    s = String(s[..<r.lowerBound])
                }
                for lead in ["No commits yet on ", "Initial commit on "] where s.hasPrefix(lead) { s = String(s.dropFirst(lead.count)) }
                g.branch = s.components(separatedBy: "...")[0]
                if g.branch.hasPrefix("HEAD ") { g.branch = "detached" }
                continue
            }
            guard p.count > 3 else { continue }
            let x = p[p.startIndex], y = p[p.index(after: p.startIndex)]
            if x == "R" || x == "C" { i += 1 } // the old name follows as its own field
            let state: State
            if x == "?" { state = .untracked }
            else if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") { state = .conflict }
            else if y != " " { state = .modified }
            else { state = .staged }
            g.changes += 1
            var path = root + "/" + p.dropFirst(3)
            if path.hasSuffix("/") { path.removeLast() }
            while path.count > root.count {
                if let old = g.states[path], old >= state { break }
                g.states[path] = state
                path = (path as NSString).deletingLastPathComponent
            }
        }
        return g
    }
}
