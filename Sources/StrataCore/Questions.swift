// MIT License - Copyright (c) fintonlabs.com
import Darwin
import Foundation

/// Where answers are kept. The app uses the Keychain; tests use a dictionary.
public struct Vault: Sendable {
    public var get: @Sendable (_ host: String, _ question: String) -> String?
    public var set: @Sendable (_ host: String, _ question: String, _ secret: String?) -> Void
    public init(get: @escaping @Sendable (String, String) -> String?, set: @escaping @Sendable (String, String, String?) -> Void) { self.get = get; self.set = set }
}

/// Answers what ssh asks during one connection. ssh starts a small helper for each question, and the helper asks here over
/// a private socket. Only this app reads the Keychain, and it talks only to helpers started by the ssh it launched:
/// otherwise any program on the Mac could run the helper and be handed a saved password.
final class Questions: @unchecked Sendable {
    let path: String
    private let host: String, vault: Vault, dir: String, settings: @Sendable () -> Settings, genuine: @Sendable (audit_token_t, pid_t) -> Bool
    private let lock = NSLock()
    private var root: pid_t = 0, asked: [pid_t: Set<String>] = [:], used: Set<String> = [], fresh: [String: (secret: String, ours: Bool)] = [:], clients: Set<Int32> = []
    private var source: DispatchSourceRead?, jumps = false
    /// The person closed a dialog without answering. ssh would send an empty password and ask again.
    var cancelled: (@Sendable () -> Void)?

    /// What ssh's own settings for this server allow.
    struct Settings: Sendable, Equatable {
        /// ssh checks who the server is. Without that, a saved password could go to anyone.
        var checksServer: Bool
        /// The settings start no other program. One that ssh starts looks much like the helper ssh starts.
        var runsNothing: Bool
        /// Other servers on the way, as ssh lists them.
        var hops: [String] = []
    }
    /// `genuine` says whether a caller is this app's helper, started by ssh. Tests have stand-ins for both.
    init(host: String, vault: Vault, settings: @escaping @Sendable () -> Settings,
         genuine: @escaping @Sendable (audit_token_t, pid_t) -> Bool = { CodeIdentity.isThisApp($0) && CodeIdentity.isSSH($1) }) throws {
        self.host = host; self.vault = vault; self.settings = settings; self.genuine = genuine
        dir = NSTemporaryDirectory() + "strata-" + UUID().uuidString.prefix(8); path = dir + "/s"
        guard mkdir(dir, 0o700) == 0 else { throw FileOpError("Strata couldn’t prepare to sign in.") }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var a = Self.address(path), withUnsafePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }) == 0, listen(fd, 8) == 0 else {
            if fd >= 0 { Darwin.close(fd) }; unlink(path); rmdir(dir); throw FileOpError("Strata couldn’t prepare to sign in.")
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK); _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
        s.setEventHandler { [weak self] in
            let c = accept(fd, nil, nil); guard c >= 0 else { return }
            guard let self, self.lock.withLock({ self.source != nil && self.clients.insert(c).inserted }) else { Darwin.close(c); return }
            _ = fcntl(c, F_SETFL, 0); Self.quiet(c)
            Thread.detachNewThread { self.serve(c); self.lock.withLock { _ = self.clients.remove(c); Darwin.close(c) } }
        }
        s.setCancelHandler { Darwin.close(fd) }
        source = s; s.resume()
    }
    func launched(_ pid: pid_t) { lock.withLock { root = pid } }
    var hasAnswered: Bool { lock.withLock { !used.isEmpty || !fresh.isEmpty } }
    /// With other servers on the way, ssh's messages may be about one of those.
    var hasHops: Bool { lock.withLock { jumps } }
    enum Outcome { case signedIn(methods: Set<String>), refused(methods: Set<String>), stopped }
    private static func ways(_ q: String) -> Set<String> { q.hasPrefix("Enter passphrase") ? ["publickey"] : ["password", "keyboard-interactive"] }
    /// Nothing is kept until it has worked, and what was kept and didn't work is dropped. Servers often hang up instead of
    /// asking twice, so a wrong one would otherwise be sent every time until the account locked.
    func finish(_ o: Outcome) {
        let (u, f) = lock.withLock { defer { used = []; fresh = [:] }; return (used, fresh) }
        switch o {
        case let .signedIn(methods):
            // A wrong password can be followed by some other way in, so keep only what was the way in.
            for (q, s) in f {
                if !s.ours || !methods.isDisjoint(with: Self.ways(q)) { vault.set(host, q, s.secret) }
            }
        // A server may accept the key and then refuse the password. Only the password was wrong.
        case let .refused(methods): for q in u where methods.isDisjoint(with: Self.ways(q)) { vault.set(host, q, nil) }
        case .stopped: break
        }
    }
    func close() {
        let s = lock.withLock { () -> DispatchSourceRead? in defer { source = nil }; for c in clients { shutdown(c, SHUT_RDWR) }; return source }
        if let s { s.cancel(); unlink(path); rmdir(dir) }
    }
    deinit { close() }

    private func serve(_ c: Int32) {
        guard let who = CodeIdentity.peer(c), case let peer = CodeIdentity.pid(who), peer > 0 else { return }
        // The helper can be quicker than the line that notes which ssh was launched.
        for _ in 0..<100 where lock.withLock({ root == 0 }) { usleep(10_000) }
        let mine = lock.withLock { root }, ssh = Self.parent(peer)
        guard mine > 0, ssh > 1, Self.descends(ssh, from: mine), genuine(who, ssh), let q = Self.hear(c), let question = q.first else { return }

        let passphrase = question.hasPrefix("Enter passphrase for key ")
        // A passphrase stays on this Mac. A password is sent, so it must be our own server asking and ssh must know it is.
        let password = Self.asksForPassword(question) && ssh == mine, rules = passphrase || password ? settings() : Settings(checksServer: false, runsNothing: false)
        if !rules.hops.isEmpty { lock.withLock { jumps = true } }
        let keepable = rules.runsNothing && (passphrase || (password && rules.checksServer))
        let again = lock.withLock { !asked[ssh, default: []].insert(question).inserted }
        if again {
            lock.withLock { _ = used.remove(question); fresh[question] = nil }
            if keepable { vault.set(host, question, nil) }
        } else if keepable, let s = vault.get(host, question) {
            lock.withLock { _ = used.insert(question) }
            Self.tell(c, ["answer", s]); return
        }
        Self.tell(c, ["dialog", again ? "again" : "", keepable ? "keep" : ""])
        guard let r = Self.hear(c) else { cancelled?(); return }
        if r.count == 2, r[0] == "keep", keepable, !r[1].isEmpty { lock.withLock { fresh[question] = (r[1], ssh == mine) } }
    }

    /// "me@host's password:" or a server's own "(me@host) Password:". Codes and new passwords are different every time.
    static func asksForPassword(_ q: String) -> Bool {
        let l = q.lowercased()
        return l.hasSuffix("'s password:") || (l.hasPrefix("(") && l.hasSuffix(") password:"))
    }
    private static func parent(_ p: pid_t) -> pid_t {
        var i = proc_bsdinfo(); let n = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &i, n) == n ? pid_t(i.pbi_ppid) : 0
    }
    private static func descends(_ p: pid_t, from root: pid_t) -> Bool {
        var p = p
        for _ in 0..<32 { if p == root { return true }; if p <= 1 { return false }; p = parent(p) }
        return false
    }

    // MARK: Both ends of the socket. One line a message, each part in base64.

    static func address(_ path: String) -> sockaddr_un? {
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        let b = Array(path.utf8); guard b.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: b) }
        return a
    }
    static func quiet(_ fd: Int32) { var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) }
    static func tell(_ fd: Int32, _ parts: [String]) {
        let d = Array((parts.map { Data($0.utf8).base64EncodedString() }.joined(separator: " ") + "\n").utf8)
        _ = d.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }
    static func hear(_ fd: Int32) -> [String]? {
        var line: [UInt8] = [], b: UInt8 = 0
        while line.count < 65536 {
            let n = read(fd, &b, 1)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { return nil }
            if b == 10 { return String(decoding: line, as: UTF8.self).components(separatedBy: " ").map { Data(base64Encoded: $0).map { String(decoding: $0, as: UTF8.self) } ?? "" } }
            line.append(b)
        }
        return nil
    }
}

/// The helper's side.
public final class QuestionsClient: @unchecked Sendable {
    public enum Reply { case answer(String), dialog(again: Bool, keepable: Bool) }
    private let fd: Int32
    public init?(path: String) {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var a = Questions.address(path) else { return nil }
        Questions.quiet(fd)
        guard withUnsafePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }) == 0 else { return nil }
        // Something else could have put its own socket there, to be told what is typed.
        guard let who = CodeIdentity.peer(fd), CodeIdentity.isThisApp(who) else { return nil }
    }
    public func ask(_ question: String) -> Reply? {
        Questions.tell(fd, [question])
        guard let r = Questions.hear(fd) else { return nil }
        if r.count == 2, r[0] == "answer" { return .answer(r[1]) }
        return r.count == 3 && r[0] == "dialog" ? .dialog(again: r[1] == "again", keepable: r[2] == "keep") : nil
    }
    public func said(_ secret: String, keep: Bool) { Questions.tell(fd, [keep ? "keep" : "no", keep ? secret : ""]) }
    /// The connection was given up, so nobody is waiting for the answer any more.
    public func whenAbandoned(_ f: @escaping @Sendable () -> Void) { Thread.detachNewThread { [self] in _ = Questions.hear(fd); f() } }
}
