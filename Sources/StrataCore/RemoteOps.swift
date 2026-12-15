// MIT License - Copyright (c) fintonlabs.com
import Darwin
import Foundation

/// The server side of FileOps, which sends anything remote here. A server has no Trash, so what is replaced or
/// deleted there is gone; the app says so before it asks.
enum RemoteOps {
    /// Something to copy from or to: a path here, or on a server.
    private struct End {
        let url: URL, server: SFTP?, path: String
        init(_ u: URL) throws {
            url = u
            if let p = Remote.place(u.path) {
                do { server = try SFTPPool.shared.get(p.host) } catch { throw NoConnection(errorDescription: SFTP.explain(error).localizedDescription) }
                path = p.path
            } else { server = nil; path = u.path }
        }
        private init(_ u: URL, _ s: SFTP?, _ p: String) { url = u; server = s; path = p }
        /// A path as seen from the machine `e` is on.
        init?(_ u: URL, like e: End, _ p: String) { self.init(e.host.map { URL(fileURLWithPath: Remote.path($0, p)) } ?? URL(fileURLWithPath: p), e.server, p) }
        func child(_ n: String) -> End { End(url.appendingPathComponent(n), server, (path == "/" ? "" : path) + "/" + n) }
        func beside(_ n: String) -> End { up.child(n) }
        var up: End { End(url.deletingLastPathComponent(), server, parent) }
        var host: String? { Remote.place(url.path)?.host }
        /// The same place over a new connection, if the old one has gone.
        var live: End? { server == nil || server!.isAlive ? self : try? End(url) }
        var parent: String { (path as NSString).deletingLastPathComponent }
        /// With every link followed, to tell whether two addresses are one folder.
        func real(_ p: String) -> String {
            if let s = server { return (try? s.realpath(p)) ?? p }
            guard let r = Darwin.realpath(p, nil) else { return p }
            defer { Darwin.free(r) }; return String(cString: r)
        }
        func attrs() throws -> SFTP.Attrs? {
            if let s = server { return try s.stat(path) }
            var st = Darwin.stat()
            guard lstat(path, &st) == 0 else { return nil }
            return .init(size: Int64(st.st_size), mode: UInt32(st.st_mode), modified: UInt32(clamping: st.st_mtimespec.tv_sec))
        }
        func names() throws -> [(String, SFTP.Attrs)] {
            if let s = server { return try s.list(path).map { ($0.name, $0.attrs) } }
            return try FileManager.default.contentsOfDirectory(atPath: path).compactMap { n in try child(n).attrs().map { (n, $0) } }
        }
    }

    static func list(_ path: String, showHidden: Bool) throws -> [FileItem] {
        do {
            let p = Remote.place(path)!, s = try SFTPPool.shared.get(p.host)
            let all = try s.list(p.path).filter { showHidden || !$0.name.hasPrefix(".") }
            let links = all.filter(\.attrs.isLink).prefix(2000).map(\.name)
            let seen = Dictionary(zip(links, s.stats(links.map { (p.path == "/" ? "" : p.path) + "/" + $0 })), uniquingKeysWith: { a, _ in a })
            return all.map { e in
                let a = e.attrs.isLink ? (seen[e.name] ?? nil) ?? e.attrs : e.attrs
                return FileItem(remote: URL(fileURLWithPath: path + "/" + e.name, isDirectory: a.isDirectory), name: e.name, isDirectory: a.isDirectory, isSymlink: e.attrs.isLink,
                                size: a.isDirectory ? 0 : a.size, modified: Date(timeIntervalSince1970: TimeInterval(e.attrs.modified)))
            }
        } catch { throw SFTP.explain(error) }
    }

    static func conflicts(_ sources: [URL], in dest: URL) -> [URL] {
        guard let d = try? End(dest), let names = try? Set(d.names().map { key($0.0) }) else { return [] }
        return sources.filter { names.contains(key($0.lastPathComponent)) && $0.deletingLastPathComponent().path != dest.path }
    }
    /// Case is ignored: some servers ignore it, and two files must never be taken for one.
    private static func key(_ s: String) -> String { s.decomposedStringWithCanonicalMapping.lowercased() }
    private static let deepest = 200
    private static func checkDepth(_ n: Int) throws { if n > deepest { throw FileOpError("The folders inside it go too deep.") } }
    /// What was copied, so that a move removes exactly that and nothing that turned up later.
    private struct Copied { let name: String, attrs: SFTP.Attrs; var kids: [Copied] = [] }
    private final class Run { var placed: Set<String>, checked = Set<String>(); init(_ p: Set<String>) { placed = Set(p.map(key)) } }

    /// Cancel can't interrupt a server that has gone quiet, so hang up on it.
    private static func cancellable<T>(_ job: FileJob, _ hosts: Set<String>, _ work: () throws -> T) rethrows -> T {
        let t = DispatchSource.makeTimerSource(queue: .global()); t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { if job.isCancelled { for h in hosts { if let c = SFTPPool.shared.current(h), c.silentFor > 20 { c.close() } } } }
        t.resume(); defer { t.cancel() }
        return try work()
    }

    private static func weigh(_ e: End, _ a: SFTP.Attrs, _ job: FileJob, _ depth: Int = 0) -> Int64 {
        if job.isCancelled || depth > deepest { return 0 }
        if !a.isDirectory { return a.isFile ? a.size : 0 }
        return ((try? e.names()) ?? []).reduce(0) { $0 + weigh(e.child($1.0), $1.1, job, depth + 1) }
    }

    // MARK: Transfer

    static func transfer(_ sources: [URL], to dest: URL, move: Bool, policy: ConflictPolicy, job: FileJob, placed: Set<String> = []) -> OpResult {
        cancellable(job, Set((sources + [dest]).compactMap { Remote.place($0.path)?.host })) {
            var r = OpResult(record: UndoRecord(label: move ? "Move" : "Copy"))
            let run = Run(placed), into: End
            do {
                into = try End(dest)
                // Asked through any link, because a link to a folder is a place to put things.
                let ok = into.server == nil ? FileOps.isFolder(dest) : try into.server!.stat(into.path, follow: true)?.isDirectory == true
                guard ok else { throw FileOpError("“\(dest.lastPathComponent)” is not a folder.") }
            } catch { r.errors.append(SFTP.explain(error).localizedDescription); return r }

            for (i, u) in sources.enumerated() {
                guard job.checkpoint() else { break }
                let had = r.produced.count, wrong = r.errors.count
                job.update { $0.current = u.lastPathComponent }
                do {
                    let src = try End(u)
                    guard let a = try src.attrs() else { throw FileOpError("It is no longer there.") }
                    try refuseSamePlace(src, into, run)
                    if into.server == nil { try fetch(src, a, into: into, move: move, policy: policy, job: job, &r, run) }
                    else { try send(src, a, into: into, move: move, policy: policy, job: job, &r, run) }
                    if r.produced.count > had, r.errors.count == wrong { r.finished.append(u) }
                } catch is CancellationError { break }
                catch {
                    // Stopping on purpose needs no explanation, but anything left in an odd state does.
                    if job.isCancelled, !(error is LeftBehind) { break }
                    r.errors.append("\(u.lastPathComponent): \(SFTP.explain(error).localizedDescription)")
                    if job.isCancelled { break }
                    if into.server?.isAlive == false || error is NoConnection { r.errors += untried(sources.count - i - 1); break }
                }
            }
            return r
        }
    }

    /// Something is not where it was or is still where it should not be. Said even after a cancel.
    private struct LeftBehind: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }
    private static func untried(_ n: Int) -> [String] { n > 0 ? ["\(n) more \(n == 1 ? "was" : "were") not tried."] : [] }

    /// One folder can be reached two ways: a server by two names, a shared disk, or this Mac through its own ssh. Moving a
    /// file onto itself would then delete it. Paths can't tell, so leave a mark in one and look for it in the other.
    private static func refuseSamePlace(_ src: End, _ dest: End, _ run: Run) throws {
        try refuseSame(src.up, dest, run)
        let to = dest.real(dest.path), from = src.real(src.parent), me = (from == "/" ? "" : from) + "/" + src.url.lastPathComponent
        if (to + "/").hasPrefix(me + "/"), let s = End(dest.url, like: src, to) { try refuseSame(s, dest, run) }
    }
    private static func refuseSame(_ a: End, _ b: End, _ run: Run) throws {
        // Plainly one folder: the ordinary rules for duplicating cover it.
        let pair = a.url.path + "\n" + a.path + "\n" + b.url.path
        if a.url.path == b.url.path || run.checked.contains(pair) { return }
        let name = ".strata-partial-\(UUID().uuidString)", mark = b.child(name)
        func denied(_ e: Error) -> Bool { (e as? SFTP.Status)?.code == 3 || [.EACCES, .EPERM].contains((e as? POSIXError)?.code) }
        var file = false
        do { if let s = b.server { try s.makeDirectory(mark.path) } else if mkdir(mark.path, 0o700) != 0 { throw POSIXError(.init(rawValue: errno) ?? .EIO) } }
        catch where denied(error) {
            // Some systems allow new files but not new folders. Only where neither may be added is there nothing to protect.
            do {
                if let s = b.server { _ = try s.write(mark.path, mode: 0o600) { nil } }
                else { let fd = open(mark.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600); if fd < 0 { throw POSIXError(.init(rawValue: errno) ?? .EIO) }; close(fd) }
                file = true
            } catch where denied(error) { return }
        }
        defer {
            if let s = b.server { if file { try? s.removeFile(mark.path) } else { try? s.removeDirectory(mark.path) } }
            else if file { unlink(mark.path) } else { rmdir(mark.path) }
        }
        if try a.child(name).attrs() != nil { throw FileOpError("That is the same folder, reached another way.") }
        // Only now: a refusal has to be repeated for every file from that folder.
        run.checked.insert(pair)
    }

    /// Server to Mac. Everything arrives in a hidden folder first, then FileOps puts it in place under its own rules.
    private static func fetch(_ src: End, _ a: SFTP.Attrs, into dest: End, move: Bool, policy: ConflictPolicy, job: FileJob, _ r: inout OpResult, _ run: Run) throws {
        let name = src.url.lastPathComponent, target = dest.child(name)
        let rule = run.placed.contains(key(target.url.path)) ? .keepBoth : policy
        if rule == .skip, FileOps.exists(target.url) { return }
        if a.isDirectory, rule != .keepBoth, let t = try target.attrs(), t.isDirectory { try refuseSame(src, target, run) }
        let total = weigh(src, a, job); job.update { $0.total += total }
        let stage = dest.url.appendingPathComponent(".strata-partial-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { FileOps.discard(stage) }
        let copied = try copy(src, a, to: End(stage).child(name), job)
        if job.isCancelled { throw CancellationError() }
        let put = FileOps.transfer([stage.appendingPathComponent(name)], to: dest.url, move: true, policy: rule, job: FileJob(label: ""))
        run.placed.formUnion(put.produced.map { key($0.path) })
        r.produced += put.produced
        for s in put.record.steps {
            switch s {
            case let .moved(_, to): if !move { r.record.steps.append(.created(to)) }
            case let .trashed(o, t): if o.path.hasPrefix(stage.path + "/") { rmdir(t.path) } else if !move { r.record.steps.append(s) }
            case .created: if !move { r.record.steps.append(s) }
            }
        }
        if let e = put.errors.first { throw FileOpError(e) }
        if move, !put.produced.isEmpty { try removeOriginal(src, copied, &r) }
    }

    /// Mac to server, or server to server.
    private static func send(_ src: End, _ a: SFTP.Attrs, into dest: End, move: Bool, policy: ConflictPolicy, job: FileJob, _ r: inout OpResult, _ run: Run, _ depth: Int = 0) throws {
        try checkDepth(depth)
        let server = dest.server!, name = src.url.lastPathComponent
        // By name, not by connection: a new connection to the same server is still the same server.
        let same = src.host == dest.host
        if same, a.isDirectory, (dest.path + "/").hasPrefix(src.path + "/") { throw FileOpError("A folder can’t be put inside itself.") }
        var target = dest.child(name), displaced: End?
        if let there = try target.attrs() {
            if same, src.url.path == target.url.path {
                if move { return }
                target = try free(dest, name, copy: true)
            } else {
                let rule = run.placed.contains(key(target.url.path)) ? .keepBoth : policy
                if a.isDirectory, there.isDirectory, rule == .merge || rule == .replace { try refuseSame(src, target, run) }
                switch rule {
                case .skip: return
                case .keepBoth: target = try free(dest, name)
                case .merge where a.isDirectory && there.isDirectory && !FileOps.isPackage(src.url):
                    let before = r.errors.count
                    for (n, x) in try src.names() {
                        guard job.checkpoint() else { throw CancellationError() }
                        do { try send(src.child(n), x, into: target, move: move, policy: .merge, job: job, &r, run, depth + 1) }
                        catch is CancellationError { throw CancellationError() }
                        catch {
                            r.errors.append("\(n): \(SFTP.explain(error).localizedDescription)")
                            if !server.isAlive { return }
                        }
                    }
                    r.produced.append(target.url)
                    if move, r.errors.count == before, try src.names().isEmpty { try removeOriginal(src, Copied(name: name, attrs: a), &r) }
                    return
                case .replace, .merge:
                    if same, (src.path + "/").hasPrefix(target.path + "/") { throw FileOpError("It is inside the item it would replace.") }
                    displaced = target
                }
            }
        }
        run.placed.insert(key(target.url.path))

        if move, same {
            let moved: Bool
            do { try place(src, at: target, over: displaced, server); moved = true }
            // Another disk on the server: copying is the only way.
            catch let s as SFTP.Status where s.code == 4 { moved = false }
            if moved {
                r.produced.append(target.url)
                if displaced == nil { r.record.steps.append(.moved(from: src.url, to: target.url)) }
                return
            }
        }
        let total = weigh(src, a, job); job.update { $0.total += total }
        let temp = dest.child(".strata-partial-\(UUID().uuidString)"), copied: Copied
        do {
            copied = try copy(src, a, to: temp, job)
            if job.isCancelled { throw CancellationError() }
            try place(temp, at: target, over: displaced, server)
        } catch {
            // After a cancel, don't connect again just to tidy up: that could ask for a password.
            if server.isAlive || !job.isCancelled, let l = temp.live, let t = try? l.attrs() { try? remove(l, t) }
            throw error
        }
        r.produced.append(target.url)
        if move { try removeOriginal(src, copied, &r) }
    }

    /// The old file steps aside under a hidden name and is only deleted once the new one is in its place.
    private static func place(_ from: End, at target: End, over old: End?, _ s: SFTP) throws {
        guard let old else { return try s.rename(from.path, target.path) }
        let aside = old.beside(".strata-replaced-\(UUID().uuidString)"), hidden = "It is still on the server, hidden as “\(aside.url.lastPathComponent)”."
        do { try s.rename(old.path, aside.path); try s.rename(from.path, target.path) }
        catch {
            // The connection may have gone at any point in this, so look at what is really there before deciding.
            let why = SFTP.explain(error).localizedDescription
            guard let o = old.live, let h = aside.live else { throw LeftBehind("\(why) The old “\(old.url.lastPathComponent)” may have been moved aside. \(hidden)") }
            do {
                if try h.attrs() != nil {
                    if try o.attrs() != nil { throw FileOpError("The new one is in place.") }
                    try h.server!.rename(h.path, o.path)
                }
            } catch let e { throw LeftBehind("\(why) The old “\(old.url.lastPathComponent)” was moved aside. \(hidden) \(SFTP.explain(e).localizedDescription)") }
            throw error
        }
        do { if let a = try aside.attrs() { try remove(aside, a) } }
        catch { throw LeftBehind("Replaced, but the old one couldn’t be deleted. \(hidden)") }
    }
    private static func free(_ dir: End, _ name: String, copy: Bool = false) throws -> End {
        let taken = Set(try dir.names().map { key($0.0) }), (base, ext) = FileOps.split(name), tail = ext.isEmpty ? "" : "." + ext
        if !copy, !taken.contains(key(name)) { return dir.child(name) }
        var n = copy ? 1 : 2
        while true {
            let c = base + (copy ? (n == 1 ? " copy" : " copy \(n)") : " \(n)") + tail
            if !taken.contains(key(c)) { return dir.child(c) }
            n += 1
        }
    }
    private static func removeOriginal(_ src: End, _ c: Copied, _ r: inout OpResult) throws {
        if src.server == nil {
            // The Trash, not oblivion: the only other copy is on somebody else's disk.
            let t = FileOps.trash([src.url]); r.record.steps += t.record.steps
            if let e = t.errors.first { throw LeftBehind("Copied, but the original could not be removed. \(e)") }
            return
        }
        do { try removeCopied(src, c) } catch { throw LeftBehind("Copied, but not all of the original was removed. \(SFTP.explain(error).localizedDescription)") }
    }
    /// Only what was copied, and only if it is still what was copied.
    private static func removeCopied(_ e: End, _ c: Copied) throws {
        let s = e.server!
        guard let now = try e.attrs() else { return }
        guard now.type == c.attrs.type, now.isDirectory || (now.size == c.attrs.size && now.modified == c.attrs.modified) else {
            throw FileOpError("“\(e.url.lastPathComponent)” changed while it was being copied, so it was left on the server.")
        }
        guard now.isDirectory else { return try s.removeFile(e.path) }
        var first: Error?
        for k in c.kids { do { try removeCopied(e.child(k.name), k) } catch { first = first ?? error; if !s.isAlive { break } } }
        if let f = first { throw f }
        do { try s.removeDirectory(e.path) } catch let x as SFTP.Status where x.code == 4 { throw FileOpError("Something was added to “\(e.url.lastPathComponent)” during the copy, so that was left on the server.") }
    }

    private static func remove(_ e: End, _ a: SFTP.Attrs, _ depth: Int = 0) throws {
        try checkDepth(depth)
        let s = e.server!
        // A link is removed, never what it points at.
        guard a.isDirectory else { return try s.removeFile(e.path) }
        for (n, x) in try e.names() {
            let c = e.child(n)
            // A listing may describe what a link points to. Ask about the thing itself before going in.
            try remove(c, x.isDirectory ? try c.attrs() ?? x : x, depth + 1)
        }
        try s.removeDirectory(e.path)
    }

    private static func copy(_ src: End, _ a: SFTP.Attrs, to dst: End, _ job: FileJob, _ depth: Int = 0) throws -> Copied {
        guard job.checkpoint() else { throw CancellationError() }
        try checkDepth(depth)
        job.update { $0.current = src.url.lastPathComponent }
        var copied = Copied(name: src.url.lastPathComponent, attrs: a)
        if a.isLink {
            let to = try src.server?.readLink(src.path) ?? FileManager.default.destinationOfSymbolicLink(atPath: src.path)
            if let s = dst.server { try s.makeLink(dst.path, to: to) } else { try FileManager.default.createSymbolicLink(atPath: dst.path, withDestinationPath: to) }
            return copied
        }
        if a.isDirectory {
            if let s = dst.server { try s.makeDirectory(dst.path) } else { try FileManager.default.createDirectory(atPath: dst.path, withIntermediateDirectories: false) }
            // Unfinished copies are ours. Taking them along could copy a folder into itself for ever.
            for (n, x) in try src.names() where !n.hasPrefix(".strata-partial-") {
                do { copied.kids.append(try copy(src.child(n), x, to: dst.child(n), job, depth + 1)) }
                // Say which one, since a folder copy stops at the first thing that can't be read.
                catch let f as FileOpError { throw f } catch is CancellationError { throw CancellationError() }
                catch { throw FileOpError("“\(n)”: \(SFTP.explain(error).localizedDescription)") }
            }
            try finish(dst, a); return copied
        }
        guard a.isFile else { throw FileOpError("“\(src.url.lastPathComponent)” isn’t a file or a folder.") }

        func tick(_ n: Int) throws {
            job.update { $0.done += Int64(n) }
            guard job.checkpoint() else { throw CancellationError() }
        }
        if let out = dst.server {
            let sent: Int64
            if let from = src.server {
                // Through this Mac, by way of a file: reading and writing one connection in step would stall it.
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(".strata-partial-\(UUID().uuidString)")
                defer { FileOps.discard(temp) }
                try save(from, src.path, a.size, temp.path) { _ in guard job.checkpoint() else { throw CancellationError() } }
                sent = try upload(temp.path, out, dst.path, a.mode, tick)
            } else { sent = try upload(src.path, out, dst.path, a.mode, tick) }
            guard try out.stat(dst.path)?.size == sent else { throw FileOpError("“\(src.url.lastPathComponent)” didn’t arrive whole.") }
        } else { try save(src.server!, src.path, a.size, dst.path, tick) }
        try finish(dst, a)
        return copied
    }
    private static func save(_ s: SFTP, _ from: String, _ size: Int64, _ to: String, _ tick: (Int) throws -> Void) throws {
        let fd = open(to, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw FileOpError(String(cString: strerror(errno))) }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var count: Int64 = 0
        try s.read(from) { try h.write(contentsOf: $0); count += Int64($0.count); try tick($0.count) }
        try h.close()
        // Short is only right if the file itself got shorter meanwhile.
        if count < size, count != (try s.stat(from, follow: true)?.size) { throw FileOpError("“\((from as NSString).lastPathComponent)” didn’t arrive whole.") }
    }
    private static func upload(_ from: String, _ s: SFTP, _ to: String, _ mode: UInt32, _ tick: (Int) throws -> Void) throws -> Int64 {
        let h = try FileHandle(forReadingFrom: URL(fileURLWithPath: from)); defer { try? h.close() }
        return try s.write(to, mode: mode) { try autoreleasepool { guard let d = try h.read(upToCount: 1 << 18), !d.isEmpty else { return nil }; try tick(d.count); return d } }
    }
    /// Dates and permissions matter less than the contents, so a server that won't set them is not an error.
    private static func finish(_ e: End, _ a: SFTP.Attrs) throws {
        if let s = e.server { try? s.set(e.path, mode: a.mode, modified: a.modified); return }
        chmod(e.path, mode_t(a.mode & 0o777) | (a.isDirectory ? 0o700 : 0o600))
        var t = [timeval(tv_sec: Int(a.modified), tv_usec: 0), timeval(tv_sec: Int(a.modified), tv_usec: 0)]; utimes(e.path, &t)
    }

    /// Copies to read here. A link gives the contents of what it points to on the server: the link itself would point
    /// at something on this Mac, chosen by the server.
    static func copiesToRead(_ urls: [URL], in dir: URL, job: FileJob) -> OpResult {
        defer { job.finish() }
        return cancellable(job, Set(urls.compactMap { Remote.place($0.path)?.host })) {
            var r = OpResult(record: UndoRecord(label: ""))
            for (i, u) in urls.enumerated() where job.checkpoint() {
                do {
                    let e = try End(u), box = dir.appendingPathComponent("\(i)"), to = box.appendingPathComponent(u.lastPathComponent)
                    guard let s = e.server, let a = try s.stat(e.path, follow: true) else { throw FileOpError("It isn’t on the server any more.") }
                    guard a.isFile else { throw FileOpError("It isn’t a file that can be opened.") }
                    job.update { $0.total += a.size }
                    try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
                    try save(s, e.path, a.size, to.path) { n in job.update { $0.done += Int64(n) }; guard job.checkpoint() else { throw CancellationError() } }
                    // Marked as a download, so macOS checks anything that could run. Locked, because changes would go nowhere.
                    let q = "0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));Strata;"
                    setxattr(to.path, "com.apple.quarantine", q, q.utf8.count, 0, XATTR_NOFOLLOW); lchmod(to.path, 0o400)
                    r.produced.append(to)
                } catch is CancellationError { break }
                catch {
                    if job.isCancelled { break }
                    r.errors.append("\(u.lastPathComponent): \(SFTP.explain(error).localizedDescription)")
                    if error is NoConnection { r.errors += untried(urls.count - i - 1); break }
                }
            }
            return r
        }
    }

    // MARK: Single steps

    static func delete(_ urls: [URL]) -> [String] {
        var out: [String] = []
        for (i, u) in urls.enumerated() {
            do { let e = try End(u); guard let a = try e.attrs() else { throw FileOpError("It is no longer there.") }; try remove(e, a) }
            catch {
                out.append("\(u.lastPathComponent): \(SFTP.explain(error).localizedDescription)")
                if error is NoConnection { return out + untried(urls.count - i - 1) }
            }
        }
        return out
    }
    /// `parents` is for undo, which may be putting something back into a folder that a merge removed.
    static func rename(_ from: URL, _ to: URL, parents: Bool = false) throws {
        do {
            let a = try End(from), b = try End(to)
            guard a.host == b.host, let s = b.server else { throw FileOpError("Those are on different servers.") }
            if try b.attrs() != nil { throw FileOpError("“\(to.lastPathComponent)” already exists here.") }
            if parents { try ensure(b.up) }
            try s.rename(a.path, b.path)
        } catch { throw SFTP.explain(error) }
    }
    private static func ensure(_ e: End) throws {
        if e.path == "/" { return }
        if try e.attrs() != nil { return }
        try ensure(e.up); try e.server!.makeDirectory(e.path)
    }
    static func make(_ dir: URL, _ name: String, data: Data?) throws -> URL {
        do {
            let t = try free(End(dir), name)
            if var d = data {
                let temp = t.beside(".strata-partial-\(UUID().uuidString)")
                do { _ = try t.server!.write(temp.path, mode: 0o644) { defer { d = Data() }; return d.isEmpty ? nil : d }; try t.server!.rename(temp.path, t.path) }
                catch { try? t.server!.removeFile(temp.path); throw error }
            } else { try t.server!.makeDirectory(t.path) }
            return t.url
        } catch { throw SFTP.explain(error) }
    }
}
