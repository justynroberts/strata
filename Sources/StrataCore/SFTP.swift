// MIT License - Copyright (c) fintonlabs.com
import Darwin
import Foundation

/// Folders on a server are given paths under "/sftp:", which can't exist on a Mac. The rest of the app can treat
/// them as paths, and anything that forgets to ask whether one is remote finds nothing instead of a local file.
public enum Remote {
    static let root = "/sftp:/"
    public struct Place: Equatable, Sendable { public var host: String, path: String }

    public static func isRemote(_ path: String) -> Bool { path.hasPrefix(root) }
    public static func isRemote(_ u: URL) -> Bool { isRemote(u.path) }
    public static func place(_ path: String) -> Place? {
        guard isRemote(path) else { return nil }
        let rest = path.dropFirst(root.count)
        guard let s = rest.firstIndex(of: "/") else { return rest.isEmpty ? nil : Place(host: String(rest), path: "/") }
        return Place(host: String(rest[..<s]), path: String(rest[s...]))
    }
    public static func path(_ host: String, _ p: String) -> String { root + host + (p == "/" ? "" : p) }
    /// "me@host:/srv/www", as scp writes it.
    public static func spoken(_ path: String) -> String { place(path).map { "\($0.host):\($0.path)" } ?? path }

    /// "sftp://me@host:2222/srv", "me@host" or a name from ~/.ssh/config. An empty path means the home folder.
    public static func parse(_ address: String) -> Place? {
        var s = address.trimmingCharacters(in: .whitespaces), path = ""
        for p in ["sftp://", "ssh://"] where s.lowercased().hasPrefix(p) { s = String(s.dropFirst(p.count)) }
        if let i = s.firstIndex(of: "/") { path = String(s[i...]); s = String(s[..<i]) }
        if s.hasSuffix(":") { s.removeLast() }
        guard let t = target(s) else { return nil }
        _ = t
        return Place(host: s, path: path)
    }
    /// Split for ssh. Strict, because a host starting with "-" would be read as an option.
    static func target(_ host: String) -> (name: String, port: Int?)? {
        guard !host.isEmpty, !host.hasPrefix("-"), host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-@:+".contains($0)) }) else { return nil }
        let bits = host.split(separator: ":", omittingEmptySubsequences: false)
        guard bits.count <= 2, !bits[0].isEmpty, !bits[0].hasSuffix("@"), !bits[0].hasPrefix("@"), !bits[0].contains("@-") else { return nil }
        if bits.count == 2 { guard let p = Int(bits[1]), (1...65535).contains(p) else { return nil }; return (String(bits[0]), p) }
        return (String(bits[0]), nil)
    }
    /// What is wrong with a file chosen as a key, or nil. Only the start is read, and the key is never copied.
    public static func keyProblem(_ path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path), let d = try? h.read(upToCount: 64) else { return "The key “\((path as NSString).lastPathComponent)” can’t be read. Choose it again." }
        let s = String(decoding: d, as: UTF8.self)
        if path.contains("%") || path.contains("${") || path.contains("\"") { return "ssh can’t use a key with %, ${ or a quote mark in its path." }
        if s.hasPrefix("PuTTY-User-Key-File") { return "That is a PuTTY key. Export it from PuTTYgen as an OpenSSH key first." }
        if s.hasPrefix("ssh-") || s.hasPrefix("ecdsa-") || s.hasPrefix("sk-") { return "That is the public half. Choose the file without .pub." }
        return s.hasPrefix("-----BEGIN") && s.contains("PRIVATE KEY") ? nil : "That isn’t a private key."
    }
    /// ssh refuses a key that other people on the Mac could read. Keys that were downloaded usually are.
    public static func keyIsOpen(_ path: String) -> Bool { var st = Darwin.stat(); return lstat((path as NSString).resolvingSymlinksInPath, &st) == 0 && st.st_mode & 0o077 != 0 }

    /// Names offered when connecting. Patterns are rules, not places.
    public static func sshHosts(_ config: String) -> [String] {
        var out: [String] = []
        for line in config.split(whereSeparator: \.isNewline) {
            let w = line.split(whereSeparator: { " \t=".contains($0) }).map(String.init)
            guard w.count > 1, w[0].lowercased() == "host" else { continue }
            for h in w.dropFirst() where target(h) != nil && !out.contains(h) { out.append(h) }
        }
        return out
    }
}

/// One connection: version 3 of the SFTP protocol, spoken over the Mac's own ssh. Keys, the agent, known hosts and
/// ~/.ssh/config all work because ssh does that part. Any thread may ask; answers are matched by number.
public final class SFTP: @unchecked Sendable {
    public struct Attrs: Equatable, Sendable {
        public var size: Int64 = 0, mode: UInt32 = 0, modified: UInt32 = 0
        var type: mode_t { mode_t(mode & 0xFFFF) & S_IFMT }
        public var isDirectory: Bool { type == S_IFDIR }
        public var isLink: Bool { type == S_IFLNK }
        var isFile: Bool { type == S_IFREG }
    }
    public struct Entry: Sendable { public var name: String, attrs: Attrs }
    struct Status: Error { var code: UInt32, text: String }

    private final class Waiter { let sem = DispatchSemaphore(value: 0); var type: UInt8 = 0; var data = Data(); var slow = false }
    private let process = Process(), toServer = Pipe(), fromServer = Pipe(), errors = Pipe()
    private let lock = NSLock(), writing = NSLock()
    private var waiting: [UInt32: Waiter] = [:], next: UInt32 = 1, dead = false, said = Data(), garbled = false, stalled = false, stopped = false
    private var heard = DispatchTime.now().uptimeNanoseconds, patience = 300.0, watchdog: DispatchSourceTimer?
    /// Names exactly as the server spells them. macOS rewrites accented letters in paths, and Linux would then not know the file.
    private var spelled: [String: Data?] = [:]
    public private(set) var home = "/"
    private let questions: Questions?

    static func ssh(_ host: String, key: String? = nil) throws -> [String] {
        guard let t = Remote.target(host) else { throw FileOpError("“\(host)” isn’t a server address.") }
        if let k = key, let p = Remote.keyProblem(k) { throw FileOpError(p) }
        var extra: [String] = []
        #if DEBUG
        // The UI check brings its own keys and known hosts, to stay out of ~/.ssh.
        if let f = ProcessInfo.processInfo.environment["STRATA_SSH_CONFIG"] { extra = ["-F", f] }
        #endif
        var a = ["/usr/bin/ssh"] + extra
        a += ["-e", "none", "-oConnectTimeout=20", "-oServerAliveInterval=15", "-oServerAliveCountMax=3", "-oRequestTTY=no", "-oRemoteCommand=none",
              "-oClearAllForwardings=yes", "-oForwardAgent=no", "-oForwardX11=no", "-oPermitLocalCommand=no",
              // So that ssh says how it signed in.
              "-oLogLevel=VERBOSE"]
        if let p = t.port { a += ["-p", "\(p)"] }
        // Only the chosen key: servers hang up after a few wrong ones.
        if let k = key { a += ["-oIdentityFile=\"\(k)\"", "-oIdentitiesOnly=yes"] }
        return a + ["-s", "--", t.name, "sftp"]
    }

    /// `askpass` is a program ssh runs to ask for a password or about an unknown server.
    convenience init(host: String, key: String? = nil, askpass: String?, vault: Vault?) throws {
        let command = try Self.ssh(host, key: key)
        var env = ProcessInfo.processInfo.environment, q: Questions?
        if let a = askpass, let v = vault {
            let made = try Questions(host: host, vault: v, settings: { Self.settings(command) })
            env["SSH_ASKPASS"] = a; env["SSH_ASKPASS_REQUIRE"] = "force"; env["STRATA_ASKPASS"] = made.path; env["STRATA_ASKPASS_HOST"] = host
            q = made
        }
        try self.init(command: command, environment: env, questions: q)
    }
    /// Asks ssh what it would do for this server.
    static func settings(_ command: [String], depth: Int = 0) -> Questions.Settings {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: command[0]); p.arguments = Array(command.dropFirst().dropLast(4)) + ["-G", "--", command[command.count - 2]]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return settings(text: "") }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
        var s = settings(text: p.terminationStatus == 0 ? text : "")
        // Each server on the way has settings of its own, and they aren't in this answer.
        for h in s.hops where s.runsNothing {
            let t = h.hasPrefix("ssh://") ? String(h.dropFirst(6)) : h
            guard depth < 4, let to = Remote.target(t) else { s.runsNothing = false; break }
            s.runsNothing = settings(Array(command.dropLast(2)) + [to.name, "sftp"], depth: depth + 1).runsNothing
        }
        return s
    }
    static func settings(text: String) -> Questions.Settings {
        var strict = false, known = false, quiet = !text.isEmpty, hops: [String] = []
        for l in text.split(whereSeparator: \.isNewline) {
            let w = l.split(separator: " ").map(String.init); guard w.count > 1 else { continue }
            switch w[0] {
            // Some people switch this off for local addresses. Then anything at that address could be the server.
            case "stricthostkeychecking": strict = !["no", "off", "false"].contains(w[1])
            case "userknownhostsfile": known = w[1] != "/dev/null" && w[1] != "none"
            case "proxyjump": if w[1] != "none" { hops = w[1].split(separator: ",").map(String.init) }
            case "proxycommand", "knownhostscommand": if w[1] != "none" { quiet = false }
            default: break
            }
        }
        return .init(checksServer: strict && known, runsNothing: quiet, hops: hops)
    }
    /// The ways in that ssh says worked, from its own messages.
    static func methods(_ said: String) -> Set<String> {
        Set(said.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("Authenticated ") }.compactMap { l in
            l.components(separatedBy: "using \"").dropFirst().first?.components(separatedBy: "\"").first })
    }
    init(command: [String], environment: [String: String]? = nil, questions q: Questions? = nil) throws {
        questions = q
        process.executableURL = URL(fileURLWithPath: command[0]); process.arguments = Array(command.dropFirst())
        if let e = environment { process.environment = e }
        process.standardInput = toServer; process.standardOutput = fromServer; process.standardError = errors
        // A dead server must be an error here, not a signal that ends the app.
        _ = fcntl(toServer.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }
    /// Blocks, perhaps while someone types a password. `close` from another thread ends the wait.
    func connect() throws {
        questions?.cancelled = { [weak self] in self?.stop() }
        let hello = Waiter()
        try lock.withLock { if dead { throw FileOpError("Stopped connecting.") }; waiting[0] = hello; heard = DispatchTime.now().uptimeNanoseconds; try process.run() }
        questions?.launched(process.processIdentifier)
        let t = DispatchSource.makeTimerSource(queue: .global()); t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.look() }; t.resume(); watchdog = t
        let quiet = DispatchGroup(); quiet.enter()
        Thread.detachNewThread { [weak self, h = errors.fileHandleForReading] in
            while case let d = h.availableData, !d.isEmpty { if let s = self { s.lock.withLock { s.said = (s.said + d).suffix(4000) } } }
            quiet.leave()
        }
        Thread.detachNewThread { [weak self, fd = fromServer.fileHandleForReading] in Self.listen(fd) { self?.take($0) ?? false }; _ = quiet.wait(timeout: .now() + 1); self?.drop() }
        do {
            try write(Packet(1).u32(3).framed)
            hello.sem.wait()
            guard hello.type == 2 else { throw lost() }
            lock.withLock { patience = Self.patience }
            // Anything but a full path would change which server the address names.
            if case let h = try realpath("."), h.hasPrefix("/") { home = h }
            finishQuestions(true); questions?.close()
        } catch { finishQuestions(false); let e = lock.withLock { stopped } ? FileOpError("Stopped connecting.") : error; close(); throw e }
    }
    deinit { close() }
    private func finishQuestions(_ connected: Bool) {
        guard let q = questions, q.hasAnswered else { return }
        // ssh says it on another pipe, which can be read a moment later than the first answer from the server.
        func text() -> String { lock.withLock { String(decoding: said, as: UTF8.self) } }
        func done() -> Bool { text().split(whereSeparator: \.isNewline).contains { $0.hasPrefix("Authenticated to ") } }
        for _ in 0..<50 where !done() && process.isRunning { usleep(20_000) }
        if !connected, !done() { usleep(100_000) }
        let m = Self.methods(text())
        // Getting as far as files is proof. Short of that, ssh's word is, unless it may be about a server on the way.
        if connected || (done() && !q.hasHops) { q.finish(.signedIn(methods: m)) }
        else { q.finish(lock.withLock { stopped } ? .stopped : .refused(methods: q.hasHops ? [] : m)) }
    }
    /// How long a server may say nothing while something is being waited for. Slow is fine; silent is not.
    nonisolated(unsafe) static var patience = 45.0
    var silentFor: Double { lock.withLock { waiting.isEmpty ? 0 : Double(DispatchTime.now().uptimeNanoseconds - heard) / 1e9 } }
    private func look() {
        // Storage in the cloud may do its real work when a file is closed or renamed, and say nothing until it is done.
        guard silentFor > lock.withLock({ waiting.values.contains(where: \.slow) ? max(patience, 600) : patience }) else { return }
        lock.withLock { stalled = true }; close()
    }
    /// The person gave up, which says nothing about whether a password was right.
    func stop() { lock.withLock { stopped = true }; close() }
    public var isAlive: Bool { lock.withLock { !dead } }
    public func close() { watchdog?.cancel(); drop(); questions?.close(); if process.isRunning { process.terminate() } }

    // MARK: Packets

    struct Packet {
        var d = Data()
        init(_ type: UInt8) { d.append(type) }
        func u32(_ v: UInt32) -> Packet { var p = self; withUnsafeBytes(of: v.bigEndian) { p.d.append(contentsOf: $0) }; return p }
        func u64(_ v: UInt64) -> Packet { var p = self; withUnsafeBytes(of: v.bigEndian) { p.d.append(contentsOf: $0) }; return p }
        func str(_ s: Data) -> Packet { var p = u32(UInt32(s.count)); p.d.append(s); return p }
        var framed: Data { var o = Data(); withUnsafeBytes(of: UInt32(d.count).bigEndian) { o.append(contentsOf: $0) }; o.append(d); return o }
    }
    /// Reads an answer. Lengths come from the server, so every one is checked.
    struct Reader {
        let d: Data; var at: Int
        init(_ d: Data) { self.d = d; at = d.startIndex }
        mutating func take(_ n: Int) throws -> Data {
            guard n >= 0, d.endIndex - at >= n else { throw FileOpError("The server sent something that makes no sense.") }
            defer { at += n }; return d[at..<(at + n)]
        }
        mutating func u32() throws -> UInt32 { try take(4).reduce(0) { $0 << 8 | UInt32($1) } }
        mutating func u64() throws -> UInt64 { try take(8).reduce(0) { $0 << 8 | UInt64($1) } }
        mutating func str() throws -> Data { let n = try u32(); return try take(Int(n)) }
        mutating func attrs() throws -> Attrs {
            let f = try u32(); var a = Attrs()
            if f & 1 != 0 { a.size = Int64(clamping: try u64()) }
            if f & 2 != 0 { _ = try u64() }
            if f & 4 != 0 { a.mode = try u32() }
            if f & 8 != 0 { _ = try u32(); a.modified = try u32() }
            if f & 0x8000_0000 != 0 { for _ in 0..<(try u32()) { _ = try str(); _ = try str() } }
            return a
        }
    }

    private static func listen(_ h: FileHandle, _ take: (Data) -> Bool) {
        let fd = h.fileDescriptor
        func read(_ n: Int) -> Data? {
            var d = Data(count: n), got = 0
            while got < n {
                let r = d.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, n - got) }
                if r < 0, errno == EINTR { continue }
                if r <= 0 { return nil }
                got += r
            }
            return d
        }
        while let l = read(4) {
            let n = l.reduce(0) { $0 << 8 | Int($1) }
            guard n > 0, n <= 1 << 20 else { _ = take(Data()); return }
            guard let body = read(n), take(body) else { return }
        }
    }
    private func take(_ p: Data) -> Bool {
        guard let type = p.first else { lock.withLock { garbled = true }; return false }
        var id: UInt32 = 0, r = Reader(p.dropFirst())
        if type != 2 { guard let i = try? r.u32() else { return false }; id = i }
        if let w = lock.withLock({ heard = DispatchTime.now().uptimeNanoseconds; return waiting.removeValue(forKey: id) }) { w.type = type; w.data = p[r.at...]; w.sem.signal() }
        return true
    }
    private func drop() {
        let w = lock.withLock { () -> [Waiter] in dead = true; defer { waiting = [:] }; return Array(waiting.values) }
        for x in w { x.sem.signal() }
    }
    private func lost() -> FileOpError {
        let (text, odd, quiet) = lock.withLock { (String(decoding: said, as: UTF8.self), garbled, stalled) }
        if quiet { return FileOpError("The server stopped answering.") }
        if odd { return FileOpError("The server printed text where files were expected. A shell startup file there may be writing something.") }
        let last = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("@") && !$0.hasPrefix("Warning:") && !$0.hasPrefix("Authenticated ") && !$0.hasPrefix("Transferred: ") && !$0.hasPrefix("Bytes per second: ") }.suffix(3).joined(separator: "\n")
        return FileOpError(last.isEmpty ? "The connection to the server was lost." : last)
    }
    private func write(_ d: Data) throws {
        writing.lock(); defer { writing.unlock() }
        try d.withUnsafeBytes { b in
            var sent = 0
            while sent < b.count {
                let n = Darwin.write(toServer.fileHandleForWriting.fileDescriptor, b.baseAddress! + sent, b.count - sent)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { throw lost() }
                sent += n
            }
        }
    }
    private func ask(_ type: UInt8, slow: Bool = false, _ body: (Packet) -> Packet) throws -> Waiter {
        let w = Waiter(); w.slow = slow || type == 18
        let id: UInt32 = try lock.withLock {
            if dead { throw FileOpError("The connection to the server was lost.") }
            let i = next; next = next == .max ? 1 : next + 1
            if waiting.isEmpty { heard = DispatchTime.now().uptimeNanoseconds }
            waiting[i] = w; return i
        }
        try write(body(Packet(type).u32(id)).framed)
        return w
    }
    /// Waits. A refusal becomes a Status; anything else is handed back to read.
    private func answer(_ w: Waiter) throws -> (type: UInt8, r: Reader) {
        w.sem.wait()
        if w.type == 0 { throw lost() }
        var r = Reader(w.data)
        if w.type == 101 {
            let code = try r.u32()
            if code != 0 { throw Status(code: code, text: String(decoding: (try? r.str()) ?? Data(), as: UTF8.self)) }
        }
        return (w.type, r)
    }
    private func expect(_ w: Waiter, _ type: UInt8) throws -> Reader {
        let a = try answer(w)
        guard a.type == type else { throw FileOpError("The server sent something that makes no sense.") }
        return a.r
    }
    static func explain(_ e: Error) -> Error {
        guard let s = e as? Status else { return e }
        switch s.code {
        case 2: return FileOpError("It isn’t on the server any more.")
        case 3: return FileOpError("The server doesn’t allow that.")
        case 8: return FileOpError("The server can’t do that.")
        default: return FileOpError(s.text.isEmpty || s.text == "Failure" ? "The server refused. The disk may be full, or something is in the way." : s.text)
        }
    }

    // MARK: Names

    /// The bytes the server knows this path by. Unseen names are sent composed, which is how Linux and people type them.
    private func wire(_ path: String) throws -> Data {
        var out = Data(), at = ""
        // Split on the byte, not the character: a slash followed by a combining accent is one character to Swift.
        for c in path.utf8.split(separator: 0x2F).map({ String(decoding: $0, as: UTF8.self) }) {
            at += "/" + c.decomposedStringWithCanonicalMapping
            out.append(0x2F)
            if let known = lock.withLock({ spelled[at] }) {
                guard let k = known else { throw FileOpError("Two things in that folder have names that look the same, so Strata won’t guess which one you mean.") }
                out.append(k)
            } else { out.append(Data(c.precomposedStringWithCanonicalMapping.utf8)) }
        }
        return out.isEmpty ? Data("/".utf8) : out
    }

    // MARK: Asking

    func realpath(_ p: String) throws -> String {
        var r = try expect(ask(16) { $0.str(Data(p.utf8)) }, 104)
        guard try r.u32() > 0 else { return "/" }
        return String(decoding: try r.str(), as: UTF8.self)
    }
    /// Nil when there is nothing there. `follow` looks through a link.
    public func stat(_ path: String, follow: Bool = false) throws -> Attrs? {
        do { var r = try expect(ask(follow ? 17 : 7) { [p = try wire(path)] in $0.str(p) }, 105); return try r.attrs() }
        catch let s as Status where s.code == 2 { return nil }
    }
    public func list(_ path: String) throws -> [Entry] {
        var h = try expect(ask(11) { [p = try wire(path)] in $0.str(p) }, 102); let handle = try h.str()
        defer { if let w = try? ask(4, { $0.str(handle) }) { _ = try? answer(w) } }
        var out: [(raw: Data, e: Entry)] = []
        while true {
            do {
                var r = try expect(ask(12) { $0.str(handle) }, 104)
                let n = try r.u32()
                if n == 0 { break }
                for _ in 0..<n {
                    let raw = try r.str(); _ = try r.str(); let a = try r.attrs()
                    let name = String(decoding: raw, as: UTF8.self)
                    // A name is one step down and nothing else. A hostile server could otherwise write anywhere on this Mac.
                    // Checked as bytes, because that is how the disk reads it.
                    if raw.isEmpty || raw.contains(0x2F) || raw.contains(0) || name == "." || name == ".." || ("/" + name).first != "/" { continue }
                    out.append((Data(raw), Entry(name: name, attrs: a)))
                }
            } catch let s as Status where s.code == 1 { break }
        }
        let base = (path == "/" ? "" : path).decomposedStringWithCanonicalMapping
        let keys = out.map { base + "/" + $0.e.name.decomposedStringWithCanonicalMapping }
        lock.withLock {
            var seen = Set<String>()
            for (k, o) in zip(keys, out) { spelled.updateValue(seen.insert(k).inserted ? o.raw : nil, forKey: k) }
        }
        // Some servers leave the kind of file out of a listing.
        return try out.map { o in o.e.attrs.type != 0 ? o.e : Entry(name: o.e.name, attrs: try stat((path == "/" ? "" : path) + "/" + o.e.name) ?? o.e.attrs) }
    }
    func stats(_ paths: [String]) -> [Attrs?] {
        let w = paths.map { p in try? ask(17) { [b = try wire(p)] in $0.str(b) } }
        return w.map { w in w.flatMap { x in (try? expect(x, 105)).flatMap { r in var r = r; return try? r.attrs() } } }
    }
    private func done(_ type: UInt8, _ body: (Packet) throws -> Packet) throws { let p = try body(Packet(0)).d.dropFirst(); _ = try answer(ask(type) { var q = $0; q.d.append(p); return q }) }
    func makeDirectory(_ p: String) throws { try done(14) { $0.str(try wire(p)).u32(0) } }
    func removeFile(_ p: String) throws { try done(13) { $0.str(try wire(p)) } }
    func removeDirectory(_ p: String) throws { try done(15) { $0.str(try wire(p)) } }
    /// Never replaces: the protocol says a rename onto something fails.
    func rename(_ a: String, _ b: String) throws { try done(18) { $0.str(try wire(a)).str(try wire(b)) } }
    func readLink(_ p: String) throws -> String { var r = try expect(ask(19) { [b = try wire(p)] in $0.str(b) }, 104); _ = try r.u32(); return String(decoding: try r.str(), as: UTF8.self) }
    /// OpenSSH takes the target first, whatever the standard says.
    func makeLink(_ p: String, to target: String) throws { try done(20) { $0.str(Data(target.utf8)).str(try wire(p)) } }
    func set(_ p: String, mode: UInt32, modified: UInt32) throws { try done(9) { $0.str(try wire(p)).u32(4 | 8).u32(mode & 0o777).u32(modified).u32(modified) } }

    // MARK: Contents

    static let chunk = 32768, window = 48

    /// Keeps many requests in flight, or a distant server would be painfully slow.
    func read(_ path: String, _ each: (Data) throws -> Void) throws {
        var h = try expect(ask(3) { [p = try wire(path)] in $0.str(p).u32(1).u32(0) }, 102); let handle = try h.str()
        defer { if let w = try? ask(4, { $0.str(handle) }) { _ = try? answer(w) } }
        func part(_ at: UInt64, _ n: Int) throws -> Waiter { try ask(5) { $0.str(handle).u64(at).u32(UInt32(n)) } }
        func data(_ w: Waiter) throws -> Data? { do { var r = try expect(w, 103); return try r.str() } catch let s as Status where s.code == 1 { return nil } }
        var flight: [(at: UInt64, w: Waiter)] = [], at: UInt64 = 0
        while true {
            while flight.count < Self.window { flight.append((at, try part(at, Self.chunk))); at += UInt64(Self.chunk) }
            let f = flight.removeFirst()
            guard var d = try data(f.w) else { return }
            while d.count < Self.chunk, let more = try data(part(f.at + UInt64(d.count), Self.chunk - d.count)), !more.isEmpty { d.append(more) }
            if d.count > Self.chunk { throw FileOpError("The server sent something that makes no sense.") }
            if !d.isEmpty { try each(d) }
            if d.count < Self.chunk { return }
        }
    }
    /// Makes a new file; fails if one is there. Returns how much was written once the server has confirmed all of it.
    func write(_ path: String, mode: UInt32, _ next: () throws -> Data?) throws -> Int64 {
        var h = try expect(ask(3) { [p = try wire(path)] in $0.str(p).u32(2 | 8 | 32).u32(4).u32(mode & 0o777 | 0o200) }, 102); let handle = try h.str()
        var open = true
        defer { if open, let w = try? ask(4, { $0.str(handle) }) { _ = try? answer(w) } }
        var flight: [Waiter] = [], at: UInt64 = 0
        while let d = try next() {
            var s = d.startIndex
            while s < d.endIndex {
                let e = min(s + Self.chunk, d.endIndex), piece = Data(d[s..<e])
                flight.append(try ask(6) { [at] in $0.str(handle).u64(at).str(piece) }); at += UInt64(piece.count); s = e
                if flight.count >= Self.window { _ = try answer(flight.removeFirst()) }
            }
        }
        for w in flight { _ = try answer(w) }
        open = false
        _ = try answer(ask(4, slow: true) { $0.str(handle) })
        return Int64(at)
    }
}

/// There is no way to reach the server, so there is no point in trying the next file.
struct NoConnection: LocalizedError { var errorDescription: String? }

/// Connections by server, made when first needed and shared after that.
public final class SFTPPool: @unchecked Sendable {
    public static let shared = SFTPPool()
    private final class Slot { let cond = NSCondition(); var c: SFTP?, connecting = false, closed = false, failure: Error? }
    private let lock = NSLock()
    private var slots: [String: Slot] = [:]
    /// Set once at launch.
    public var askpass: String?
    public var vault: Vault?
    private var keys: [String: String] = [:]
    /// Key files chosen for particular servers. The others use whatever ssh would.
    public func use(keys k: [String: String]) { lock.withLock { keys = k } }
    var open: ((String) throws -> SFTP)?

    /// Blocks, perhaps while someone types a password. Never call from the main thread.
    public func get(_ host: String) throws -> SFTP {
        let s = lock.withLock { () -> Slot in if let s = slots[host] { return s }; let s = Slot(); slots[host] = s; return s }
        s.cond.lock()
        if s.connecting {
            // Everyone waiting shares one attempt and its outcome, so cancelling the password once is enough.
            while s.connecting { s.cond.wait() }
            defer { s.cond.unlock() }
            if let c = s.c, c.isAlive { return c }
            throw s.failure ?? FileOpError("The connection to the server was lost.")
        }
        if let c = s.c, c.isAlive { s.cond.unlock(); return c }
        s.connecting = true; s.c = nil; s.failure = nil
        s.cond.unlock()
        do {
            let c = try open?(host) ?? SFTP(host: host, key: lock.withLock { keys[host] }, askpass: askpass, vault: vault)
            let gone = s.cond.withLock { s.c = c; return s.closed }
            if gone { c.close() }
            try c.connect()
            s.cond.withLock { s.connecting = false; s.cond.broadcast() }
            return c
        } catch {
            s.cond.withLock { s.c = nil; s.failure = error; s.connecting = false; s.cond.broadcast() }
            throw error
        }
    }
    func current(_ host: String) -> SFTP? { lock.withLock { slots[host] }.flatMap { s in s.cond.withLock { s.c } } }
    private func end(_ s: Slot) { let c = s.cond.withLock { s.closed = true; return s.c }; c?.stop() }
    /// Also gives up on a connection still being made.
    public func close(_ host: String) { lock.withLock { slots.removeValue(forKey: host) }.map(end) }
    public func closeAll() { for s in lock.withLock({ () -> [Slot] in defer { slots = [:] }; return Array(slots.values) }) { end(s) } }
}

/// Runs something that may wait a long time on a thread of its own. Swift's shared threads are as few as the
/// processor's cores, so a handful of stuck servers there would stop local folders from opening.
public func onOwnThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { c in
        let t = Thread { c.resume(returning: work()) }
        t.stackSize = 8 << 20; t.qualityOfService = .userInitiated; t.start()
    }
}
