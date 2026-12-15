// MIT License - Copyright (c) fintonlabs.com
import Darwin
import Foundation

public enum ConflictPolicy: Sendable { case keepBoth, replace, skip, merge }

public struct FileOpError: LocalizedError, Sendable {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

/// What an operation did, precisely enough to reverse it. Reversing one produces another,
/// so redo is just the undo of an undo.
public struct UndoRecord: Sendable {
    public enum Step: Sendable, Equatable {
        case moved(from: URL, to: URL)
        case created(URL)
        case trashed(original: URL, inTrash: URL)
    }
    public var label: String
    public var steps: [Step]
    /// Set when some of it failed once already, so a hopeless step is not offered for ever.
    public var retried = false
    public init(label: String, steps: [Step] = []) { self.label = label; self.steps = steps }
}

public struct OpResult: Sendable {
    public var record: UndoRecord
    public var errors: [String] = []
    /// Where things ended up, for selecting afterwards.
    public var produced: [URL] = []
    /// Sources on a server that were dealt with. Local ones can simply be looked for.
    public var finished: [URL] = []
    /// From undo: the steps that could not be reversed this time, oldest first.
    public var failed: [UndoRecord.Step] = []
    public init(record: UndoRecord, errors: [String] = [], produced: [URL] = []) {
        self.record = record; self.errors = errors; self.produced = produced
    }
}

/// Progress plus pause and cancel for one running transfer. Shared between threads.
public final class FileJob: @unchecked Sendable {
    public enum State: Equatable, Sendable { case running, paused, cancelled, finished }
    public struct Snapshot: Equatable, Sendable {
        public var state: State = .running
        public var total: Int64 = 0
        public var done: Int64 = 0
        public var current = ""
        public init() {}
        public var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
    }
    public let id = UUID()
    public let label: String
    private let cond = NSCondition()
    private var snap = Snapshot()

    public init(label: String) { self.label = label }
    public var snapshot: Snapshot { cond.withLock { snap } }
    public var isCancelled: Bool { cond.withLock { snap.state == .cancelled } }

    public func pause() { cond.withLock { if snap.state == .running { snap.state = .paused } } }
    public func resume() { cond.withLock { if snap.state == .paused { snap.state = .running }; cond.broadcast() } }
    public func cancel() { cond.withLock { if snap.state != .finished { snap.state = .cancelled }; cond.broadcast() } }
    func finish() { cond.withLock { if snap.state != .cancelled { snap.state = .finished } } }
    func update(_ f: (inout Snapshot) -> Void) { cond.withLock { f(&snap) } }

    /// Blocks while paused. False once cancelled.
    func checkpoint() -> Bool {
        cond.lock(); defer { cond.unlock() }
        while snap.state == .paused { cond.wait() }
        return snap.state != .cancelled
    }
}

public enum FileOps {
    static var fm: FileManager { FileManager.default }

    /// True for anything at the path, including a broken symlink.
    public static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        var x = stat(), y = stat()
        guard lstat(a.path, &x) == 0, lstat(b.path, &y) == 0 else { return false }
        return x.st_dev == y.st_dev && x.st_ino == y.st_ino
    }

    /// One directory entry, perhaps under another letter case. Two hard links to one file are not that.
    static func sameEntry(_ a: URL, _ b: URL) -> Bool {
        func key(_ u: URL) -> String { u.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() }
        return sameFile(a, b) && key(a) == key(b)
    }

    /// Apps and document bundles are folders on disk, but one thing to the person.
    static func isPackage(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false }

    /// Removes one of our own unfinished copies, even if it holds copies of locked files.
    static func discard(_ u: URL) {
        guard u.lastPathComponent.hasPrefix(".strata-partial-"), exists(u) else { return }
        lchflags(u.path, 0)
        for case let p as String in fm.enumerator(atPath: u.path) ?? .init() { lchflags(u.path + "/" + p, 0) }
        try? fm.removeItem(at: u)
    }

    static func isRealDirectory(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    static func canonical(_ url: URL) -> String {
        // Resolve the parent only: a symlink is itself, not what it points at.
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        return (parent == "/" ? "" : parent) + "/" + url.lastPathComponent
    }

    /// Is `child` the same as, or somewhere inside, `parent`?
    public static func isInside(_ child: URL, _ parent: URL) -> Bool {
        let c = child.resolvingSymlinksInPath().path, p = parent.resolvingSymlinksInPath().path
        return c == p || c.hasPrefix(p == "/" ? "/" : p + "/")
    }

    public static func device(_ url: URL) -> dev_t? {
        var st = stat()
        return stat(url.path, &st) == 0 ? st.st_dev : nil
    }

    static func split(_ name: String) -> (base: String, ext: String) {
        let ns = name as NSString
        let ext = ns.pathExtension
        // "archive.tar.gz" should stay recognisable.
        if ["gz", "bz2", "xz", "zst"].contains(ext.lowercased()), ns.deletingPathExtension.lowercased().hasSuffix(".tar") {
            return ((ns.deletingPathExtension as NSString).deletingPathExtension, "tar." + ext)
        }
        // A "." followed by a space or a long tail is part of a title, not an extension.
        if ext.isEmpty || ext.contains(" ") || ext.count > 12 || ns.deletingPathExtension.isEmpty { return (name, "") }
        return (ns.deletingPathExtension, ext)
    }

    /// A free name next to the wanted one: "a 2.txt", or "a copy.txt" when duplicating.
    public static func uniqueURL(_ wanted: URL, copy: Bool = false) -> URL {
        if !exists(wanted) { return wanted }
        let dir = wanted.deletingLastPathComponent()
        let (base, ext) = split(wanted.lastPathComponent)
        let tail = ext.isEmpty ? "" : "." + ext
        var n = copy ? 1 : 2
        while true {
            let suffix = copy ? (n == 1 ? " copy" : " copy \(n)") : " \(n)"
            let u = dir.appendingPathComponent(base + suffix + tail)
            if !exists(u) { return u }
            n += 1
        }
    }

    /// Names already taken in the destination. Items already living there are not conflicts.
    public static func conflicts(_ sources: [URL], in dest: URL) -> [URL] {
        if Remote.isRemote(dest) { return RemoteOps.conflicts(sources, in: dest) }
        return sources.filter {
            let t = dest.appendingPathComponent($0.lastPathComponent)
            return exists(t) && !sameFile($0, t)
        }
    }

    // MARK: Transfer

    public static func transfer(_ sources: [URL], to dest: URL, move: Bool, policy: ConflictPolicy, job: FileJob) -> OpResult {
        // Only here, once everything is done: a finished job can't be cancelled.
        defer { job.finish() }
        if Remote.isRemote(dest) { return RemoteOps.transfer(sources, to: dest, move: move, policy: policy, job: job) }
        let far = sources.filter(Remote.isRemote)
        guard !far.isEmpty else { return transferHere(sources, to: dest, move: move, policy: policy, job: job) }
        // The tray can hold both kinds.
        var r = transferHere(sources.filter { !Remote.isRemote($0) }, to: dest, move: move, policy: policy, job: job)
        let more = RemoteOps.transfer(far, to: dest, move: move, policy: policy, job: job, placed: Set(r.produced.map(\.path)))
        r.record.steps += more.record.steps; r.errors += more.errors; r.produced += more.produced; r.finished = more.finished
        return r
    }
    /// Downloads to open and read. See RemoteOps.
    public static func copiesToRead(_ urls: [URL], in dir: URL, job: FileJob) -> OpResult { RemoteOps.copiesToRead(urls, in: dir, job: job) }
    private static func transferHere(_ sources: [URL], to dest: URL, move: Bool, policy: ConflictPolicy, job: FileJob) -> OpResult {
        var result = OpResult(record: UndoRecord(label: move ? "Move" : "Copy"))
        guard isFolder(dest) else {
            result.errors.append("“\(dest.lastPathComponent)” is not a folder.")
            return result
        }
        // Renames on one volume are instant, so only real copying counts towards progress.
        let destDev = device(dest)
        let slow = sources.filter { !move || lstatDev($0) != destDev }
        let total = slow.reduce(Int64(0)) { $0 + FolderScanner.quickSize($1, cancelled: { job.isCancelled }) }
        job.update { $0.total = total }

        var placed = Set<String>()
        for src in sources {
            guard job.checkpoint() else { break }
            job.update { $0.current = src.lastPathComponent }
            do {
                try transferOne(src, into: dest, move: move, policy: policy, job: job, result: &result, placed: &placed)
            } catch is CancellationError {
                break
            } catch {
                result.errors.append("\(src.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return result
    }

    static func isFolder(_ u: URL) -> Bool {
        var d: ObjCBool = false
        return fm.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue
    }

    private static func lstatDev(_ u: URL) -> dev_t? {
        var st = stat()
        return lstat(u.path, &st) == 0 ? st.st_dev : nil
    }

    private static func transferOne(_ src: URL, into dest: URL, move: Bool, policy: ConflictPolicy,
                                    job: FileJob, result: inout OpResult, placed: inout Set<String>) throws {
        guard exists(src) else { throw FileOpError("It is no longer there.") }
        if isRealDirectory(src), isInside(dest, src) {
            throw FileOpError("A folder can’t be put inside itself.")
        }
        var target = dest.appendingPathComponent(src.lastPathComponent)
        var displaced: URL?

        if exists(target) {
            if sameFile(src, target) {
                if move { return }
                target = uniqueURL(target, copy: true)
            } else {
                // Something this same operation just put there is never what the person agreed to replace.
                switch placed.contains(target.path.lowercased()) ? .keepBoth : policy {
                case .skip: return
                case .keepBoth: target = uniqueURL(target)
                case .merge where isRealDirectory(src) && isRealDirectory(target) && !isPackage(src) && !isPackage(target):
                    try merge(src, into: target, move: move, job: job, result: &result, placed: &placed)
                    return
                case .replace, .merge:
                    // Replacing /a/b with /a/b/b would throw away the very thing being moved.
                    if isInside(src, target) {
                        throw FileOpError("It is inside the item it would replace.")
                    }
                    displaced = target
                }
            }
        }

        placed.insert(target.path.lowercased())
        if move, lstatDev(src) == device(dest) {
            if let d = displaced { try result.record.steps.append(trashStep(d)) }
            try fm.moveItem(at: src, to: target)
            result.record.steps.append(.moved(from: src, to: target))
        } else {
            // Copy under a temporary name first: a failed or cancelled copy must never
            // leave half a file under the real name, or cost the file it was replacing.
            let temp = dest.appendingPathComponent(".strata-partial-\(UUID().uuidString)")
            do {
                try copy(src, to: temp, job: job)
                if let d = displaced { try result.record.steps.append(trashStep(d)) }
                try fm.moveItem(at: temp, to: target)
            } catch {
                discard(temp)
                throw error
            }
            if move {
                do {
                    try fm.removeItem(at: src)
                    result.record.steps.append(.moved(from: src, to: target))
                } catch {
                    result.produced.append(target)
                    // A folder may be half removed by now, which makes the copy the only whole one. Undo must not touch it.
                    if isRealDirectory(src) { throw FileOpError("Copied in full, but some of the original could not be removed. Keep the copy. \(error.localizedDescription)") }
                    result.record.steps.append(.created(target))
                    throw FileOpError("Copied, but the original could not be removed. \(error.localizedDescription)")
                }
            } else {
                result.record.steps.append(.created(target))
            }
        }
        result.produced.append(target)
    }

    private static func merge(_ src: URL, into target: URL, move: Bool, job: FileJob, result: inout OpResult, placed: inout Set<String>) throws {
        let children = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil)
        let before = result.errors.count
        for child in children {
            guard job.checkpoint() else { throw CancellationError() }
            do {
                try transferOne(child, into: target, move: move, policy: .merge, job: job, result: &result, placed: &placed)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.errors.append("\(child.lastPathComponent): \(error.localizedDescription)")
            }
        }
        result.produced.append(target)
        // The emptied source goes to the Trash rather than being deleted, so undo can bring it back.
        if move, result.errors.count == before, ((try? fm.contentsOfDirectory(atPath: src.path)) ?? ["x"]).isEmpty {
            try result.record.steps.append(trashStep(src))
        }
    }

    private static func trashStep(_ url: URL) throws -> UndoRecord.Step {
        var out: NSURL?
        try fm.trashItem(at: url, resultingItemURL: &out)
        guard let t = out as URL? else { throw FileOpError("The Trash did not say where it put “\(url.lastPathComponent)”.") }
        return .trashed(original: url, inTrash: t)
    }

    /// copyfile(3): clones on APFS, keeps metadata, reports progress and can be stopped mid-file.
    static func copy(_ src: URL, to dst: URL, job: FileJob) throws {
        final class Ctx { let job: FileJob; let base: Int64; var finished: Int64 = 0
            init(_ j: FileJob) { job = j; base = j.snapshot.done } }
        let ctx = Ctx(job)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }

        let callback: copyfile_callback_t = { what, stage, state, srcPath, _, raw in
            let ctx = Unmanaged<Ctx>.fromOpaque(raw!).takeUnretainedValue()
            guard ctx.job.checkpoint() else { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                ctx.job.update { $0.done = ctx.base + ctx.finished + Int64(copied) }
            } else if what == COPYFILE_RECURSE_FILE, let srcPath {
                var st = stat()
                guard lstat(srcPath, &st) == 0 else { return COPYFILE_CONTINUE }
                if stage == COPYFILE_START {
                    ctx.job.update { $0.current = (String(cString: srcPath) as NSString).lastPathComponent }
                } else if stage == COPYFILE_FINISH {
                    ctx.finished += FolderScanner.weight(st)
                    ctx.job.update { $0.done = ctx.base + ctx.finished }
                }
            }
            // An unreadable file stops the copy: a silently incomplete folder is worse than an error.
            return stage == COPYFILE_ERR ? COPYFILE_QUIT : COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(ctx).toOpaque())

        var flags = copyfile_flags_t(COPYFILE_CLONE) | copyfile_flags_t(COPYFILE_NOFOLLOW_SRC)
        if isRealDirectory(src) { flags |= copyfile_flags_t(COPYFILE_RECURSIVE) }
        errno = 0
        let rc = withExtendedLifetime(ctx) { copyfile(src.path, dst.path, state, flags) }
        let code = errno
        if job.isCancelled { throw CancellationError() }
        if rc != 0 { throw FileOpError(String(cString: strerror(code == 0 ? EIO : code))) }
        job.update { $0.done = max($0.done, ctx.base + FolderScanner.quickSize(src)) }
    }

    // MARK: Single-step operations

    public static func trash(_ urls: [URL]) -> OpResult {
        var r = OpResult(record: UndoRecord(label: "Move to Trash"))
        for u in urls {
            if Remote.isRemote(u) { r.errors.append("\(u.lastPathComponent): A server has no Trash."); continue }
            do { try r.record.steps.append(trashStep(u)) }
            catch { r.errors.append("\(u.lastPathComponent): \(error.localizedDescription)") }
        }
        return r
    }

    /// Permanent. The UI must have asked first.
    public static func delete(_ urls: [URL]) -> [String] {
        RemoteOps.delete(urls.filter(Remote.isRemote)) + urls.filter { !Remote.isRemote($0) }.compactMap { u in
            do { try fm.removeItem(at: u); return nil }
            catch { return "\(u.lastPathComponent): \(error.localizedDescription)" }
        }
    }

    public static func validate(name: String) throws {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw FileOpError("A name can’t be empty.") }
        if name == "." || name == ".." { throw FileOpError("“\(name)” is reserved by the system.") }
        if name.contains("/") || name.contains("\0") { throw FileOpError("A name can’t contain “/”.") }
        if name.utf8.count > 255 { throw FileOpError("That name is too long.") }
    }

    public static func rename(_ url: URL, to name: String) throws -> OpResult {
        try validate(name: name)
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        if Remote.isRemote(url) { try RemoteOps.rename(url, target); return OpResult(record: UndoRecord(label: "Rename", steps: [.moved(from: url, to: target)]), produced: [target]) }
        // Same file under a different case is a legitimate rename on a case-insensitive disk.
        if exists(target), !sameEntry(url, target) { throw FileOpError("“\(name)” already exists here.") }
        guard Darwin.rename(url.path, target.path) == 0 else { throw FileOpError(String(cString: strerror(errno))) }
        return OpResult(record: UndoRecord(label: "Rename", steps: [.moved(from: url, to: target)]), produced: [target])
    }

    public static func newFolder(in dir: URL, name: String = "New Folder") throws -> OpResult {
        try validate(name: name)
        if Remote.isRemote(dir) { return OpResult(record: UndoRecord(label: "New Folder"), produced: [try RemoteOps.make(dir, name, data: nil)]) }
        let u = uniqueURL(dir.appendingPathComponent(name))
        try fm.createDirectory(at: u, withIntermediateDirectories: false)
        return OpResult(record: UndoRecord(label: "New Folder", steps: [.created(u)]), produced: [u])
    }

    public static func newFile(in dir: URL, name: String, data: Data = Data()) throws -> OpResult {
        try validate(name: name)
        if Remote.isRemote(dir) { return OpResult(record: UndoRecord(label: "New File"), produced: [try RemoteOps.make(dir, name, data: data)]) }
        let u = uniqueURL(dir.appendingPathComponent(name))
        try data.write(to: u, options: .withoutOverwriting)
        return OpResult(record: UndoRecord(label: "New File", steps: [.created(u)]), produced: [u])
    }

    public static func symlink(_ urls: [URL], in dir: URL) -> OpResult {
        var r = OpResult(record: UndoRecord(label: "Make Link"))
        for u in urls {
            let (base, ext) = split(u.lastPathComponent)
            let t = uniqueURL(dir.appendingPathComponent(base + " link" + (ext.isEmpty ? "" : "." + ext)))
            do {
                try fm.createSymbolicLink(at: t, withDestinationURL: u)
                r.record.steps.append(.created(t)); r.produced.append(t)
            } catch { r.errors.append("\(u.lastPathComponent): \(error.localizedDescription)") }
        }
        return r
    }

    /// Reverses a record, newest step first. What could be reversed is returned as the redo.
    public static func undo(_ record: UndoRecord) -> OpResult {
        var r = OpResult(record: UndoRecord(label: record.label)), offline: [String: Error] = [:]
        for step in record.steps.reversed() {
            do {
                switch step {
                case let .moved(from, to) where Remote.isRemote(to):
                    // One failed sign-in is enough; don't ask again for every file.
                    let host = Remote.place(to.path)!.host
                    if let e = offline[host] { throw e }
                    do { try RemoteOps.rename(to, from, parents: true) } catch let e as NoConnection { offline[host] = e; throw e }
                    r.record.steps.append(.moved(from: to, to: from)); r.produced.append(from)
                case let .moved(from, to):
                    guard exists(to) else { throw FileOpError("“\(to.lastPathComponent)” has moved since.") }
                    if exists(from), !sameFile(from, to) { throw FileOpError("“\(from.lastPathComponent)” is taken again.") }
                    try fm.createDirectory(at: from.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: to, to: from)
                    r.record.steps.append(.moved(from: to, to: from)); r.produced.append(from)
                case let .created(u):
                    guard exists(u) else { throw FileOpError("“\(u.lastPathComponent)” is already gone.") }
                    try r.record.steps.append(trashStep(u))
                case let .trashed(original, inTrash):
                    guard exists(inTrash) else { throw FileOpError("“\(original.lastPathComponent)” is no longer in the Trash.") }
                    if exists(original) { throw FileOpError("“\(original.lastPathComponent)” is taken again.") }
                    try fm.moveItem(at: inTrash, to: original)
                    r.record.steps.append(.created(original)); r.produced.append(original)
                }
            } catch {
                if !(error is NoConnection) || r.errors.last != error.localizedDescription { r.errors.append(error.localizedDescription) }
                // Half way through undoing a batch rename the file has a hidden name. Give it a visible one again.
                if case let .moved(_, hidden) = step, hidden.lastPathComponent.hasPrefix(".strata-rename-"),
                   let k = r.record.steps.lastIndex(where: { if case let .moved(_, t) = $0 { return t == hidden }; return false }),
                   case let .moved(shown, _) = r.record.steps[k] {
                    let back = uniqueURL(shown)
                    if Darwin.rename(hidden.path, back.path) == 0 {
                        r.record.steps.remove(at: k)
                        if back == shown { r.failed.insert(contentsOf: [step, .moved(from: hidden, to: shown)], at: 0) }
                        else { r.errors.append("It is now called “\(back.lastPathComponent)”.") }
                        continue
                    }
                }
                r.failed.insert(step, at: 0)
            }
        }
        return r
    }
}
