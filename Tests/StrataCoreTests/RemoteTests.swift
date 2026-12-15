// MIT License - Copyright (c) fintonlabs.com
import XCTest
@testable import StrataCore

/// Against Apple's own sftp-server, run directly, so every byte of the protocol is real and no network is needed.
final class RemoteTests: XCTestCase {
    var dir: URL!, far: URL!, near: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("strata-\(UUID().uuidString)")
        far = dir.appendingPathComponent("far"); near = dir.appendingPathComponent("near")
        for d in [far!, near!] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        SFTPPool.shared.closeAll()
        SFTPPool.shared.open = { _ in try SFTP(command: ["/usr/libexec/sftp-server"]) }
    }
    override func tearDownWithError() throws { SFTPPool.shared.closeAll(); SFTPPool.shared.open = nil; try fm.removeItem(at: dir) }

    func r(_ p: String, host: String = "h") -> URL { URL(fileURLWithPath: Remote.path(host, far.path + (p.isEmpty ? "" : "/" + p))) }
    @discardableResult func put(_ base: URL, _ p: String, _ s: String) -> URL {
        let u = base.appendingPathComponent(p); try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(s.utf8).write(to: u); return u
    }
    func text(_ base: URL, _ p: String) -> String? { try? String(contentsOf: base.appendingPathComponent(p), encoding: .utf8) }
    func names(_ u: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: u.path)) ?? []).sorted() }
    func go(_ s: [URL], _ d: URL, move: Bool = false, _ p: ConflictPolicy = .keepBoth) -> OpResult { FileOps.transfer(s, to: d, move: move, policy: p, job: FileJob(label: "")) }

    func testAddresses() {
        XCTAssertEqual(Remote.parse("sftp://me@box:2222/srv/www"), .init(host: "me@box:2222", path: "/srv/www"))
        XCTAssertEqual(Remote.parse("box"), .init(host: "box", path: ""))
        for bad in ["", "-oProxyCommand=x", "a b", "me@-oX", "box:99999", "box:22:1", "$(x)", "@box"] { XCTAssertNil(Remote.parse(bad), bad) }
        XCTAssertEqual(Remote.place(Remote.path("h", "/a/b")), .init(host: "h", path: "/a/b")); XCTAssertEqual(Remote.place("/sftp:/h")?.path, "/")
        XCTAssertFalse(Remote.isRemote("/srv/www"))
        XCTAssertEqual(Remote.sshHosts("Host web db\n  HostName x\nHost *\nhost=nas\nMatch all\n"), ["web", "db", "nas"])
    }
    func testListing() throws {
        put(far, "b.txt", "hello"); put(far, "D/x", ""); put(far, ".hidden", ""); put(far, "a#b %20?.txt", "")
        try fm.createSymbolicLink(atPath: far.path + "/L", withDestinationPath: "D"); try fm.createSymbolicLink(atPath: far.path + "/Broken", withDestinationPath: "nowhere")
        let l = try DirectoryLoader.load(r(""), showHidden: false).sorted { $0.name < $1.name }
        XCTAssertEqual(l.map(\.name), ["Broken", "D", "L", "a#b %20?.txt", "b.txt"])
        XCTAssertEqual(l.map(\.isBrowsable), [false, true, true, false, false]); XCTAssertEqual(l[4].size, 5); XCTAssertTrue(l[2].isSymlink)
        XCTAssertEqual(l[4].modified.timeIntervalSinceNow, 0, accuracy: 60)
        XCTAssertEqual(try DirectoryLoader.load(r(""), showHidden: true).count, 6)
        XCTAssertThrowsError(try DirectoryLoader.load(r("none"), showHidden: false))
    }
    func testThereAndBack() throws {
        let big = String((0..<400_000).map { _ in "0123456789abcdef".randomElement()! })
        put(near, "F/big", big); put(near, "F/sub/empty", ""); put(near, "F/run.sh", "#!"); chmod(near.path + "/F/run.sh", 0o755)
        try fm.createSymbolicLink(atPath: near.path + "/F/link", withDestinationPath: "big")
        let job = FileJob(label: ""), up = FileOps.transfer([near.appendingPathComponent("F")], to: r(""), move: false, policy: .keepBoth, job: job)
        XCTAssertEqual(up.errors, []); XCTAssertEqual(up.produced.map(\.path), [r("F").path]); XCTAssertEqual(job.snapshot.fraction, 1, accuracy: 0.01)
        XCTAssertEqual(names(far), ["F"]); XCTAssertEqual(text(far, "F/big"), big); XCTAssertEqual(names(far.appendingPathComponent("F")), ["big", "link", "run.sh", "sub"])
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: far.path + "/F/link"), "big"); XCTAssertTrue(fm.isExecutableFile(atPath: far.path + "/F/run.sh"))
        let back = near.appendingPathComponent("back"); try fm.createDirectory(at: back, withIntermediateDirectories: true)
        let down = go([r("F")], back)
        XCTAssertEqual(down.errors, []); XCTAssertEqual(text(back, "F/big"), big); XCTAssertEqual(names(back), ["F"])
        XCTAssertEqual(FileOps.undo(down.record).errors, []); XCTAssertEqual(names(back), []); XCTAssertEqual(text(far, "F/big"), big)
    }
    func testMoves() {
        put(near, "a", "A"); put(far, "b", "B"); put(far, "D/z", "")
        let up = go([near.appendingPathComponent("a")], r(""), move: true)
        XCTAssertEqual(up.errors, []); XCTAssertEqual(text(far, "a"), "A"); XCTAssertEqual(names(near), [])
        let down = go([r("b")], near, move: true)
        XCTAssertEqual(down.errors, []); XCTAssertEqual(text(near, "b"), "B"); XCTAssertEqual(names(far), ["D", "a"])
        // The copy here is the only one now, so undo must not offer to bin it.
        XCTAssertEqual(down.record.steps, [])
        let on = go([r("a")], r("D"), move: true)
        XCTAssertEqual(on.errors, []); XCTAssertEqual(names(far.appendingPathComponent("D")), ["a", "z"])
        XCTAssertEqual(FileOps.undo(on.record).errors, []); XCTAssertEqual(names(far), ["D", "a"])
    }
    func testConflicts() {
        put(far, "x.txt", "old"); let x = put(near, "x.txt", "new")
        XCTAssertEqual(FileOps.conflicts([x], in: r("")), [x])
        XCTAssertEqual(go([x], r(""), .skip).errors, []); XCTAssertEqual(text(far, "x.txt"), "old")
        XCTAssertEqual(go([x], r("")).errors, []); XCTAssertEqual(text(far, "x 2.txt"), "new")
        XCTAssertEqual(go([x], r(""), .replace).errors, []); XCTAssertEqual(text(far, "x.txt"), "new"); XCTAssertEqual(names(far), ["x 2.txt", "x.txt"])
        put(far, "x.txt", "far again")
        let d = go([r("x.txt")], near, .replace)
        XCTAssertEqual(d.errors, []); XCTAssertEqual(text(near, "x.txt"), "far again")
        XCTAssertEqual(FileOps.undo(d.record).errors, []); XCTAssertEqual(text(near, "x.txt"), "new")
        XCTAssertEqual(go([r("x.txt")], r("")).errors, []); XCTAssertEqual(names(far), ["x 2.txt", "x copy.txt", "x.txt"])
    }
    func testMergeAndTwoSourcesWithOneName() {
        put(near, "F/a", "new"); put(near, "F/S/c", "c"); put(far, "F/a", "old"); put(far, "F/b", "b"); put(far, "F/S/d", "d")
        XCTAssertEqual(go([near.appendingPathComponent("F")], r(""), move: true, .merge).errors, [])
        XCTAssertEqual(names(far.appendingPathComponent("F")), ["S", "a", "b"]); XCTAssertEqual(text(far, "F/a"), "new"); XCTAssertEqual(names(far.appendingPathComponent("F/S")), ["c", "d"])
        XCTAssertEqual(names(near), [])
        let one = put(near, "1/n", "1"), two = put(near, "2/n", "2")
        XCTAssertEqual(go([one, two], r(""), .replace).errors, []); XCTAssertEqual(text(far, "n"), "1"); XCTAssertEqual(text(far, "n 2"), "2")
        XCTAssertEqual(go([one, r("n 2"), r("n")], near, .replace).errors, []); XCTAssertEqual(names(near), ["1", "2", "n", "n 2", "n 3"])
    }
    /// The same folder by another name: a careless move would copy the file over itself and then delete it.
    func testSameFolderReachedTwoWays() {
        put(far, "x", "precious"); put(far, "D/y", "y")
        for (s, d) in [(r("x"), far!), (far.appendingPathComponent("x"), r("")), (r("x"), r("", host: "alias")), (r("D"), far.appendingPathComponent("D")), (r("D"), r("D", host: "alias"))] {
            for move in [true, false] { XCTAssertEqual(go([s], d, move: move, .replace).errors.count, 1, "\(s.path) \(d.path)") }
        }
        XCTAssertEqual(text(far, "x"), "precious"); XCTAssertEqual(names(far), ["D", "x"]); XCTAssertEqual(names(far.appendingPathComponent("D")), ["y"])
        XCTAssertEqual(go([r("D")], r("D")).errors.count, 1)
        // Other folders on the same machine are fine.
        XCTAssertEqual(go([r("x")], near, move: true).errors, []); XCTAssertEqual(text(near, "x"), "precious")
    }
    func testDeleteRenameAndMake() throws {
        put(near, "keep", "k"); put(far, "D/x", ""); try fm.createSymbolicLink(atPath: far.path + "/D/out", withDestinationPath: near.path)
        XCTAssertEqual(FileOps.delete([r("D")]), []); XCTAssertEqual(names(far), []); XCTAssertEqual(text(near, "keep"), "k")
        put(far, "a", "a"); put(far, "b", "b")
        XCTAssertThrowsError(try FileOps.rename(r("a"), to: "b")); XCTAssertEqual(text(far, "b"), "b")
        let n = try FileOps.rename(r("a"), to: "c"); XCTAssertEqual(names(far), ["b", "c"])
        XCTAssertEqual(FileOps.undo(n.record).errors, []); XCTAssertEqual(names(far), ["a", "b"])
        XCTAssertEqual(try FileOps.newFolder(in: r("")).produced[0].lastPathComponent, "New Folder")
        XCTAssertEqual(try FileOps.newFolder(in: r("")).produced[0].lastPathComponent, "New Folder 2")
        XCTAssertEqual(FileOps.trash([r("a")]).errors.count, 1); XCTAssertEqual(text(far, "a"), "a")
    }
    /// A path that forgets it is remote must find nothing, above all not the local file of the same name.
    func testLocalCodeCannotReachLocalFilesThroughARemotePath() {
        put(far, "x", "x")
        XCTAssertFalse(FileOps.exists(r("x"))); XCTAssertNil(FileItem(url: r("x"))); XCTAssertNil(try? Data(contentsOf: r("x")))
        XCTAssertNil(FolderScanner.scan(r("").path)); XCTAssertThrowsError(try Archive.zip([r("x")], in: near))
    }
    func testAccentedNames() throws {
        let nfc = "caf\u{e9}.txt"
        XCTAssertEqual(Array(nfc.utf8).count, 9)
        let fd = open(far.path + "/" + nfc, O_CREAT | O_WRONLY, 0o644); Darwin.write(fd, "x", 1); close(fd)
        _ = try DirectoryLoader.load(r(""), showHidden: false)
        XCTAssertEqual(go([r(nfc)], near).errors, []); XCTAssertEqual(text(near, nfc), "x")
        XCTAssertEqual(FileOps.delete([r(nfc)]), []); XCTAssertEqual(names(far), [])
    }
    func testCancelLeavesNothing() {
        put(near, "big", String(repeating: "x", count: 60_000_000)); put(far, "far", String(repeating: "y", count: 60_000_000))
        for (s, d) in [(near.appendingPathComponent("big"), r("")), (r("far"), near!)] {
            let job = FileJob(label: "")
            DispatchQueue.global().async { while job.snapshot.done < 500_000 { usleep(50) }; job.cancel() }
            let o = FileOps.transfer([s], to: d, move: true, policy: .keepBoth, job: job)
            XCTAssertEqual(o.produced, []); XCTAssertEqual(names(near), ["big"]); XCTAssertEqual(names(far), ["far"])
        }
    }
    func testLostServerIsAnErrorNotAHang() throws {
        put(far, "x", "x"); _ = try DirectoryLoader.load(r(""), showHidden: false)
        SFTPPool.shared.open = { _ in try SFTP(command: ["/bin/echo", "Welcome to the server, friend"]) }
        try SFTPPool.shared.get("h").close()
        XCTAssertThrowsError(try DirectoryLoader.load(r(""), showHidden: false)) { XCTAssertTrue($0.localizedDescription.contains("printed text"), $0.localizedDescription) }
        SFTPPool.shared.open = { _ in try SFTP(command: ["/bin/sh", "-c", "echo 'Permission denied (publickey).' >&2; exit 255"]) }
        XCTAssertThrowsError(try DirectoryLoader.load(r(""), showHidden: false)) { XCTAssertEqual($0.localizedDescription, "Permission denied (publickey).") }
    }

    // MARK: Found in review

    /// A server in a few lines of Python. `tree` maps a folder to its entries: (name, kind), kind d, l or f.
    func fake(_ tree: String, link: String = "/", size: Int = 0, body: String = "", after: String = "") -> [String] {
        ["/usr/bin/python3", "-I", "-c", """
        import sys,struct,time
        i,o=sys.stdin.buffer,sys.stdout.buffer
        s=lambda b:struct.pack('>I',len(b))+b
        u=lambda n:struct.pack('>I',n)
        def send(b): o.write(s(b)); o.flush()
        M={'d':0o40755,'l':0o120777,'f':0o100644}
        def at(k): return struct.pack('>IQI',5,\(size) if k=='f' else 0,M[k])
        tree=\(tree)
        open_={}; n=0
        while True:
            h=i.read(4)
            if len(h)<4: break
            p=i.read(struct.unpack('>I',h)[0]); t=p[0]; id=p[1:5]
            a=p[9:9+struct.unpack('>I',p[5:9])[0]] if len(p)>=9 else b''
            st=lambda c:send(b'\\x65'+id+u(c)+s(b'')+s(b''))
            \(after.isEmpty ? "pass" : after)
            if t==1: send(b'\\x02'+u(3))
            elif t==16: send(b'\\x68'+id+u(1)+s(a if a!=b'.' else b'/')+s(b'')+u(0))
            elif t==19: send(b'\\x68'+id+u(1)+s(b'\(link)')+s(b'')+u(0))
            elif t in(7,17):
                d,_,b=a.rpartition(b'/'); k=dict(tree(d or b'/')).get(b) if b else 'd'
                if t==17 and k=='l': k='f'
                send(b'\\x69'+id+at(k)) if k else st(2)
            elif t in(3,11): n+=1; open_[b'%d'%n]=[a,0]; send(b'\\x66'+id+s(b'%d'%n))
            elif t==12:
                x=open_[a]; x[1]+=1; e=tree(x[0])
                if x[1]>1 or not e: st(1)
                else: send(b'\\x68'+id+u(len(e))+b''.join(s(q)+s(b'')+at(k) for q,k in e))
            elif t==5:
                off=struct.unpack('>Q',p[9+len(a):17+len(a)])[0]; B=b'\(body)'
                send(b'\\x67'+id+s(B[off:off+32768])) if off<len(B) else st(1)
            else: st(0)
        """]
    }
    func serve(_ c: [String]) { SFTPPool.shared.closeAll(); SFTPPool.shared.open = { _ in try SFTP(command: c) } }

    /// Names from a hostile server must not climb out of the folder being copied into.
    /// To Swift, a slash with an accent on it isn't a slash. To the disk it is.
    func testSlashWithAccentCannotEscape() {
        let out = dir.appendingPathComponent("out"); try! fm.createDirectory(at: out, withIntermediateDirectories: true)
        serve(fake("lambda d: {b'/':[(b'F','d')],b'/F':[(b'L','l'),(b'L/\\xcc\\x81evil','f'),(b'\\xcc\\x81x','f'),(b'../evil','f'),(b'..','d'),(b'/evil','f'),(b'a\\0b','f'),(b'ok','f')]}.get(d,[])", link: out.path))
        XCTAssertEqual(go([URL(fileURLWithPath: "/sftp:/h/F")], near).errors, [])
        XCTAssertEqual(names(out), []); XCTAssertEqual(names(near.appendingPathComponent("F")), ["L", "ok"])
    }
    func testOpeningALinkNeverTouchesThisMac() throws {
        let mine = put(near, "mine", "mine"); chmod(mine.path, 0o644)
        try fm.createSymbolicLink(atPath: far.path + "/hosts", withDestinationPath: mine.path)
        let d = dir.appendingPathComponent("opened"), o = FileOps.copiesToRead([r("hosts")], in: d, job: FileJob(label: ""))
        XCTAssertEqual(o.errors, []); XCTAssertFalse(try fm.attributesOfItem(atPath: o.produced[0].path)[.type] as? FileAttributeType == .typeSymbolicLink)
        XCTAssertEqual(try fm.attributesOfItem(atPath: o.produced[0].path)[.posixPermissions] as? Int, 0o400); XCTAssertGreaterThan(getxattr(o.produced[0].path, "com.apple.quarantine", nil, 0, 0, 0), 0)
        XCTAssertEqual(try fm.attributesOfItem(atPath: mine.path)[.posixPermissions] as? Int, 0o644); XCTAssertLessThan(getxattr(mine.path, "com.apple.quarantine", nil, 0, 0, 0), 0)
        try fm.createSymbolicLink(atPath: far.path + "/dir", withDestinationPath: near.path)
        XCTAssertEqual(FileOps.copiesToRead([r("dir")], in: d, job: FileJob(label: "")).errors.count, 1)
    }
    /// A shared disk seen at two paths. Nothing in the paths says they are one folder.
    func testSameFolderAtUnrelatedPaths() throws {
        put(far, "S/x", "precious"); try fm.createSymbolicLink(atPath: near.path + "/mount", withDestinationPath: far.path + "/S")
        let alias = URL(fileURLWithPath: Remote.path("other", near.path + "/mount"))
        for p in [ConflictPolicy.replace, .merge, .keepBoth] { for (s, d) in [(r("S/x"), alias), (alias.appendingPathComponent("x"), r("S")), (URL(fileURLWithPath: Remote.path("h", near.path + "/mount/x")), r("S")), (r("S/x"), near.appendingPathComponent("mount"))] {
            XCTAssertEqual(go([s], d, move: true, p).errors.count, 1, "\(s.path)"); XCTAssertEqual(names(far.appendingPathComponent("S")), ["x"])
        } }
        XCTAssertEqual(text(far, "S/x"), "precious")
    }
    func testNamesThatDifferOnlyByCase() {
        put(far, "1/n", "ONE"); put(far, "2/N", "TWO"); put(far, "D/z", "")
        XCTAssertEqual(go([r("1/n"), r("2/N")], r("D"), move: true, .replace).errors, [])
        XCTAssertEqual(Set(names(far.appendingPathComponent("D")).compactMap { text(far, "D/" + $0) }), ["ONE", "TWO", ""])
    }
    func testMoveKeepsWhatArrivedDuringTheCopy() {
        put(far, "F/a", String(repeating: "a", count: 40_000_000)); put(far, "F/S/b", "b")
        let job = FileJob(label: ""), late = far.appendingPathComponent("F/S/late")
        DispatchQueue.global().async { while job.snapshot.done < 100_000 { usleep(50) }; try? Data("late".utf8).write(to: late); try? Data("changed".utf8).write(to: self.far.appendingPathComponent("F/S/b")) }
        let o = FileOps.transfer([r("F")], to: near, move: true, policy: .keepBoth, job: job)
        let got = text(near, "F/S/late") ?? text(far, "F/S/late"), b = [text(near, "F/S/b"), text(far, "F/S/b")]
        XCTAssertEqual(got, "late", "\(o.errors)"); XCTAssertTrue(b.contains("changed"))
    }
    func testUndoOfMergingMoves() {
        put(near, "F/a", "a"); put(near, "F/S/c", "c"); put(far, "F/b", "b")
        let up = go([near.appendingPathComponent("F")], r(""), move: true, .merge)
        XCTAssertEqual(up.errors, []); XCTAssertEqual(names(near), [])
        XCTAssertEqual(FileOps.undo(up.record).errors, []); XCTAssertEqual(text(near, "F/a"), "a"); XCTAssertEqual(text(near, "F/S/c"), "c")
        put(far, "X/F/new", "new")
        let on = go([r("X/F")], r(""), move: true, .merge)
        XCTAssertEqual(on.errors, []); XCTAssertEqual(names(far.appendingPathComponent("X")), [])
        XCTAssertEqual(FileOps.undo(on.record).errors, []); XCTAssertEqual(text(far, "X/F/new"), "new")
    }
    func testShortDownloadIsAnError() {
        serve(fake("lambda d: [(b'f','f')] if d==b'/' else []", size: 9000, body: "only this"))
        let o = go([URL(fileURLWithPath: "/sftp:/h/f")], near, move: true)
        XCTAssertEqual(o.errors.count, 1); XCTAssertTrue(o.errors[0].contains("whole"), o.errors[0]); XCTAssertEqual(names(near), [])
    }
    func testEndlessFoldersAreAnError() {
        serve(fake("lambda d: [(b'd','d')]"))
        let o = go([URL(fileURLWithPath: "/sftp:/h/d")], near)
        XCTAssertEqual(o.errors.count, 1); XCTAssertTrue(o.errors[0].contains("too deep"), o.errors[0]); XCTAssertEqual(names(near), [])
        XCTAssertEqual(FileOps.delete([URL(fileURLWithPath: "/sftp:/h/d")]).count, 1)
    }
    /// The connection drops between the old file stepping aside and the new one arriving.
    func testReplaceSurvivesALostConnection() {
        put(far, "x", "old"); let x = put(near, "x", "new"), flag = dir.appendingPathComponent("dropped").path
        // Passes everything to the real server, and hangs up at the second rename, once.
        let py = """
        import sys,struct,subprocess,threading,os
        k=subprocess.Popen(['/usr/libexec/sftp-server'],stdin=subprocess.PIPE,stdout=subprocess.PIPE)
        def back():
            while True:
                b=os.read(k.stdout.fileno(),65536)
                if not b: os._exit(0)
                os.write(1,b)
        threading.Thread(target=back,daemon=True).start()
        n=0; i=sys.stdin.buffer
        while True:
            h=i.read(4)
            if len(h)<4: break
            p=i.read(struct.unpack('>I',h)[0])
            if p[0]==18:
                n+=1
                if n==2 and not os.path.exists('\(flag)'): open('\(flag)','w').close(); k.kill(); os._exit(1)
            k.stdin.write(h+p); k.stdin.flush()
        """
        serve(["/usr/bin/python3", "-I", "-c", py])
        let o = go([x], r(""), .replace)
        XCTAssertTrue(fm.fileExists(atPath: flag)); XCTAssertEqual(o.errors.count, 1); XCTAssertEqual(text(far, "x"), "old"); XCTAssertEqual(names(far), ["x"], "\(o.errors)"); XCTAssertEqual(text(near, "x"), "new")
    }
    func testSilentServerIsGivenUpOn() throws {
        let was = SFTP.patience; SFTP.patience = 2; defer { SFTP.patience = was }
        serve(fake("lambda d: []", after: "t==11 and time.sleep(60)"))
        let t = Date()
        XCTAssertThrowsError(try DirectoryLoader.load(URL(fileURLWithPath: "/sftp:/h/a"), showHidden: false)) { XCTAssertEqual($0.localizedDescription, "The server stopped answering.") }
        XCTAssertLessThan(Date().timeIntervalSince(t), 8)
    }
    func testWaitersShareOneConnectionAttempt() {
        nonisolated(unsafe) var tries = 0
        SFTPPool.shared.open = { _ in tries += 1; return try SFTP(command: ["/bin/sh", "-c", "sleep 1; echo no >&2; exit 1"]) }
        let g = DispatchGroup()
        for _ in 0..<6 { g.enter(); Thread.detachNewThread { _ = try? SFTPPool.shared.get("h"); g.leave() } }
        XCTAssertEqual(g.wait(timeout: .now() + 10), .success); XCTAssertEqual(tries, 1)
        // And a connection still being made can be given up on.
        SFTPPool.shared.open = { _ in try SFTP(command: ["/bin/sleep", "60"]) }
        let t = Date(); DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { SFTPPool.shared.close("h") }
        XCTAssertThrowsError(try SFTPPool.shared.get("h")); XCTAssertLessThan(Date().timeIntervalSince(t), 5)
    }
    func testStuckServersDoNotHoldUpLocalFolders() async throws {
        serve(fake("lambda d: []", after: "t==11 and time.sleep(4)"))
        for n in 0..<24 { Task { _ = await onOwnThread { try? DirectoryLoader.load(URL(fileURLWithPath: "/sftp:/h\(n)/a"), showHidden: false) } } }
        try await Task.sleep(for: .seconds(1))
        let t = Date(), u = near!
        _ = try await Task.detached { try DirectoryLoader.load(u, showHidden: false) }.value
        XCTAssertLessThan(Date().timeIntervalSince(t), 1)
    }

    /// Every file from the folder is refused, not only the first.
    func testSeveralFilesMovedOntoThemselves() throws {
        for n in ["x", "y", "z"] { put(far, "S/" + n, n) }
        try fm.createSymbolicLink(atPath: near.path + "/mount", withDestinationPath: far.path + "/S")
        let alias = URL(fileURLWithPath: Remote.path("other", near.path + "/mount")), real = ["x", "y", "z"].map { r("S/" + $0) }
        for p in [ConflictPolicy.replace, .merge, .keepBoth] {
            for (s, d) in [(real, alias), (real, near.appendingPathComponent("mount")), (["x", "y", "z"].map { alias.appendingPathComponent($0) }, r("S")), (["x", "y", "z"].map { far.appendingPathComponent("S/" + $0) }, alias)] {
                XCTAssertEqual(go(s, d, move: true, p).errors.count, 3); XCTAssertEqual(names(far.appendingPathComponent("S")), ["x", "y", "z"])
            }
        }
    }
    func testOneFailedSignInIsEnough() {
        nonisolated(unsafe) var tries = 0
        SFTPPool.shared.open = { _ in tries += 1; return try SFTP(command: ["/bin/sh", "-c", "echo 'Permission denied.' >&2; exit 255"]) }
        let many = (0..<12).map { r("f\($0)") }
        func once(_ what: String, _ e: [String]) { XCTAssertEqual(tries, 1, what); XCTAssertEqual(e, ["f0: Permission denied.", "11 more were not tried."], what); tries = 0 }
        once("copy", go(many, near).errors); once("delete", FileOps.delete(many)); once("open", FileOps.copiesToRead(many, in: near, job: FileJob(label: "")).errors)
        let u = FileOps.undo(UndoRecord(label: "", steps: many.map { .moved(from: $0, to: $0.appendingPathExtension("x")) }))
        XCTAssertEqual(tries, 1); XCTAssertEqual(u.errors, ["Permission denied."]); XCTAssertEqual(u.failed.count, 12)
    }
    /// The server goes quiet between the two renames, the person cancels, and it can't be reached again.
    func testCancelStillSaysWhereTheOldFileWent() {
        put(far, "x", "old"); let x = put(near, "x", "new")
        let py = """
        import sys,struct,subprocess,threading,os,time
        k=subprocess.Popen(['/usr/libexec/sftp-server'],stdin=subprocess.PIPE,stdout=subprocess.PIPE)
        def back():
            while True:
                b=os.read(k.stdout.fileno(),65536)
                if not b: os._exit(0)
                os.write(1,b)
        threading.Thread(target=back,daemon=True).start()
        n=0; i=sys.stdin.buffer
        while True:
            h=i.read(4)
            if len(h)<4: break
            p=i.read(struct.unpack('>I',h)[0])
            if p[0]==18:
                n+=1
                if n==2: time.sleep(60)
            k.stdin.write(h+p); k.stdin.flush()
        """
        nonisolated(unsafe) var first = true
        SFTPPool.shared.open = { _ in defer { first = false }; return try SFTP(command: first ? ["/usr/bin/python3", "-I", "-c", py] : ["/usr/bin/false"]) }
        let job = FileJob(label: ""); let there = far!
        Thread.detachNewThread {
            while !((try? FileManager.default.contentsOfDirectory(atPath: there.path)) ?? []).contains(where: { $0.hasPrefix(".strata-replaced-") }) { usleep(10_000) }
            job.cancel(); sleep(1); SFTPPool.shared.current("h")?.close()
        }
        let o = FileOps.transfer([x], to: r(""), move: false, policy: .replace, job: job)
        let hidden = names(far).first { $0.hasPrefix(".strata-replaced-") } ?? "?"
        XCTAssertEqual(o.errors.count, 1); XCTAssertTrue(o.errors.first?.contains(hidden) == true, "\(o.errors)"); XCTAssertEqual(text(far, hidden), "old")
    }
    func testMergeInsideAReadOnlyFolder() {
        put(near, "F/S/new", "new"); put(far, "F/S/old", "old"); chmod(far.path + "/F", 0o555); defer { chmod(far.path + "/F", 0o755) }
        XCTAssertEqual(go([near.appendingPathComponent("F")], r(""), .merge).errors, []); XCTAssertEqual(names(far.appendingPathComponent("F/S")), ["new", "old"])
    }

    func testSameFolderWhereNewFoldersAreDenied() throws {
        for n in ["x", "y"] { put(far, "S/" + n, n) }
        try fm.createSymbolicLink(atPath: near.path + "/mount", withDestinationPath: far.path + "/S")
        func acl(_ a: [String]) throws { let p = try Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: a + [far.path + "/S"]); p.waitUntilExit(); XCTAssertEqual(p.terminationStatus, 0) }
        try acl(["+a", "\(NSUserName()) deny add_subdirectory"]); defer { try? acl(["-N"]) }
        let alias = URL(fileURLWithPath: Remote.path("other", near.path + "/mount"))
        for p in [ConflictPolicy.replace, .merge] { for d in [alias, near.appendingPathComponent("mount")] {
            XCTAssertEqual(go([r("S/x"), r("S/y")], d, move: true, p).errors.count, 2); XCTAssertEqual(names(far.appendingPathComponent("S")), ["x", "y"])
        } }
    }

    func testChosenKey() throws {
        let good = put(near, "my key", "-----BEGIN OPENSSH PRIVATE KEY-----\nx"), pub = put(near, "k.pub", "ssh-ed25519 AAAA"), ppk = put(near, "k.ppk", "PuTTY-User-Key-File-3: x"), other = put(near, "n.txt", "hello")
        XCTAssertNil(Remote.keyProblem(good.path)); for k in [pub, ppk, other, near.appendingPathComponent("gone")] { XCTAssertNotNil(Remote.keyProblem(k.path)) }
        chmod(good.path, 0o644); XCTAssertTrue(Remote.keyIsOpen(good.path)); chmod(good.path, 0o600); XCTAssertFalse(Remote.keyIsOpen(good.path))
        let a = try SFTP.ssh("me@box:22", key: good.path)
        XCTAssertTrue(a.contains("-oIdentityFile=\"\(good.path)\"")); XCTAssertTrue(a.contains("-oIdentitiesOnly=yes")); XCTAssertEqual(a.suffix(4), ["-s", "--", "me@box", "sftp"])
        XCTAssertFalse(try SFTP.ssh("me@box").contains { $0.contains("Identit") }); XCTAssertThrowsError(try SFTP.ssh("box", key: pub.path))
    }

    // MARK: Passwords

    final class Kept: @unchecked Sendable { var d: [String: String] = [:]; let l = NSLock(); var vault: Vault { Vault(get: { h, q in self.l.withLock { self.d[h + "|" + q] } }, set: { h, q, s in self.l.withLock { self.d[h + "|" + q] = s } }) } }
    /// Stands in for ssh: asks through a helper process, as ssh does, then signs in or hangs up.
    /// `type` is what the person types if a dialog appears. Each answer is checked against `right`.
    func signIn(_ k: Kept, _ questions: [String], right: String, type: String, rules: Questions.Settings = .init(checksServer: true, runsNothing: true), way: String = "password", drop: Bool = false, before: String = "", cancel: Bool = false, log: URL) throws {
        let helper = put(dir, "helper.py", """
        import socket,sys,base64 as b
        s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); f=s.makefile('rw')
        e=lambda *a:' '.join(b.b64encode(x.encode()).decode() for x in a)+'\\n'
        f.write(e(sys.argv[2])); f.flush(); l=f.readline()
        if not l: sys.exit(3)
        r=[b.b64decode(x).decode() for x in l.rstrip('\\n').split(' ')]
        open(sys.argv[4],'a').write(r[0]+(' '+' '.join(r[1:]) if r[0]=='dialog' else '')+'\\n')
        if r[0]=='answer': print(r[1])
        elif sys.argv[3]=='CANCEL': sys.exit(1)
        else: f.write(e('keep',sys.argv[3])); f.flush(); print(sys.argv[3])
        """)
        let q = try Questions(host: "h", vault: k.vault, settings: { rules }, genuine: { _, _ in true })
        let asks = questions.map { "a=$(exec /usr/bin/python3 -I '\(helper.path)' '\(q.path)' \"\($0)\" '\(type)' '\(log.path)') || \(cancel ? "sleep 20" : "exit 1")" }.joined(separator: "\n")
        try SFTP(command: ["/bin/sh", "-c", (before.isEmpty ? "" : "echo '\(before)' >&2\n") + asks + "\n[ \"$a\" = '\(right)' ] || { echo denied >&2; exit 255; }\necho 'Authenticated to h ([::1]:22) using \"\(way)\".' >&2\n" + (drop ? "exit 1" : "exec /usr/libexec/sftp-server")], questions: q).connect()
    }
    func testPasswordsAreKeptOnlyWhenTheyWork() throws {
        let k = Kept(), log = dir.appendingPathComponent("log"), q = "me@h's password:"
        func said() -> String { defer { try? fm.removeItem(at: log) }; return (try? String(contentsOf: log, encoding: .utf8))?.replacingOccurrences(of: "\n", with: ";") ?? "" }
        XCTAssertThrowsError(try signIn(k, [q], right: "good", type: "typo", log: log)); XCTAssertEqual(k.d, [:]); _ = said()
        try signIn(k, [q], right: "good", type: "good", log: log); XCTAssertEqual(k.d, ["h|" + q: "good"]); XCTAssertEqual(said(), "dialog  keep;")
        try signIn(k, [q], right: "good", type: "x", log: log); XCTAssertEqual(said(), "answer;")
        // Changed on the server, which hangs up after one try: not sent a second time.
        XCTAssertThrowsError(try signIn(k, [q], right: "new", type: "x", log: log)); XCTAssertEqual(said(), "answer;"); XCTAssertEqual(k.d, [:])
        // Asked twice: the first answer was wrong, and only the second is kept.
        k.d = ["h|" + q: "old"]; try signIn(k, [q, q], right: "new", type: "new", log: log); XCTAssertEqual(said(), "answer;dialog again keep;"); XCTAssertEqual(k.d, ["h|" + q: "new"])
        // Nothing is sent by itself where ssh isn't checking who the server is.
        try signIn(k, [q], right: "typed", type: "typed", rules: .init(checksServer: false, runsNothing: true), log: log); XCTAssertEqual(said(), "dialog  ;"); XCTAssertEqual(k.d, ["h|" + q: "new"])
        // Nor where the settings start another program, which could be the one asking.
        try signIn(k, [q], right: "typed", type: "typed", rules: .init(checksServer: true, runsNothing: false), log: log); XCTAssertEqual(said(), "dialog  ;")
        // It was right, and the connection dropped afterwards: still right.
        XCTAssertThrowsError(try signIn(k, [q], right: "new", type: "x", drop: true, log: log)); XCTAssertEqual(said(), "answer;"); XCTAssertEqual(k.d, ["h|" + q: "new"])
        // Typed, but a key was what got in: not known to be right.
        k.d = [:]; try signIn(k, [q], right: "maybe", type: "maybe", way: "publickey", log: log); XCTAssertEqual(k.d, [:]); _ = said(); k.d = ["h|" + q: "new"]
        // A code is different each time.
        try signIn(k, ["(me@h) Verification code:"], right: "123", type: "123", log: log); XCTAssertEqual(said(), "dialog  ;")
    }
    /// Another program that finds the socket, or runs the helper itself, gets nothing.
    func testStrangersGetNoAnswer() throws {
        let k = Kept(); k.d = ["h|me@h's password:": "secret"]
        let q = try Questions(host: "h", vault: k.vault, settings: { .init(checksServer: true, runsNothing: true) }, genuine: { _, _ in true }); defer { q.close() }
        let ssh = try Process.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"]); defer { ssh.terminate() }
        q.launched(ssh.processIdentifier)
        let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.standardOutput = out
        p.arguments = ["-I", "-c", "import socket,sys,base64; s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.send(base64.b64encode(b\"me@h's password:\")+b'\\n'); sys.stdout.write('got:'+s.recv(99).decode())", q.path]
        try p.run(); p.waitUntilExit()
        XCTAssertFalse(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains(Data("secret".utf8).base64EncodedString())); XCTAssertNil(QuestionsClient(path: q.path)?.ask("me@h's password:"))
        XCTAssertEqual(k.d.count, 1)
    }
    /// A program that ssh starts for itself, such as a ProxyCommand, is not our helper.
    func testOnlyThisAppsHelperIsAnswered() throws {
        let k = Kept(); k.d = ["h|Enter passphrase for key 'k':": "secret"]
        let q = try Questions(host: "h", vault: k.vault, settings: { .init(checksServer: true, runsNothing: true) }, genuine: { t, _ in CodeIdentity.isThisApp(t) }); defer { q.close() }
        let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.standardOutput = out
        p.arguments = ["-c", "/usr/bin/python3 -I -c 'import socket,sys,base64; s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.send(base64.b64encode(sys.argv[2].encode())+b\"\\n\"); sys.stdout.write(s.recv(99).decode())' '\(q.path)' \"Enter passphrase for key 'k':\"; true"]
        try p.run(); q.launched(p.processIdentifier); p.waitUntilExit()
        XCTAssertEqual(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "")
        XCTAssertFalse(CodeIdentity.isSSH(getpid()))
    }
    /// And the helper tells nothing to a socket that isn't ours.
    func testHelperRefusesAnImpostor() throws {
        let at = "/tmp/strata-\(UUID().uuidString.prefix(6))"; defer { unlink(at) }
        let p = try Process.run(URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-I", "-c", "import socket,sys,time; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(1); time.sleep(20)", at]); defer { p.terminate() }
        for _ in 0..<100 where !fm.fileExists(atPath: at) { usleep(50_000) }; usleep(100_000)
        XCTAssertNil(QuestionsClient(path: at))
        let q = try Questions(host: "h", vault: Kept().vault, settings: { .init(checksServer: true, runsNothing: true) }); defer { q.close() }
        XCTAssertNotNil(QuestionsClient(path: q.path))
    }
    func testWhatTheSettingsAllow() {
        let ok = "user me\nstricthostkeychecking ask\nuserknownhostsfile /a/known_hosts /b\nproxyjump hop"
        XCTAssertEqual(SFTP.settings(text: ok), .init(checksServer: true, runsNothing: true, hops: ["hop"]))
        for s in ["stricthostkeychecking false\nuserknownhostsfile /a", "stricthostkeychecking ask\nuserknownhostsfile /dev/null"] { XCTAssertEqual(SFTP.settings(text: s), .init(checksServer: false, runsNothing: true)) }
        XCTAssertFalse(SFTP.settings(text: ok + "\nproxycommand /opt/tool %h").runsNothing); XCTAssertEqual(SFTP.settings(text: ""), .init(checksServer: false, runsNothing: false))
        XCTAssertEqual(SFTP.methods("hi\nAuthenticated using \"publickey\" with partial success.\nAuthenticated to h ([1.2.3.4]:22) using \"password\".\n"), ["publickey", "password"])
        for q in ["me@codeberg.org's password:", "(me@h) Password:"] { XCTAssertTrue(Questions.asksForPassword(q)) }
        for q in ["(me@h) New password:", "(me@h) One-time password:", "(me@h) Code:", "Password:"] { XCTAssertFalse(Questions.asksForPassword(q)) }
    }

    func testARefusalAfterAnAcceptedKeyDropsOnlyThePassword() throws {
        let k = Kept(), log = dir.appendingPathComponent("log"), pw = "me@h's password:", pass = "Enter passphrase for key 'k':", both = ["h|" + pass: "words", "h|" + pw: "old"]
        k.d = both
        XCTAssertThrowsError(try signIn(k, [pass, pw], right: "new", type: "x", before: "Authenticated using \"publickey\" with partial success.", log: log)); XCTAssertEqual(k.d, ["h|" + pass: "words"])
        // Signed in to a server on the way, then refused by the real one.
        k.d = ["h|" + pw: "old"]
        XCTAssertThrowsError(try signIn(k, [pw], right: "new", type: "x", rules: .init(checksServer: true, runsNothing: true, hops: ["hop"]), before: "Authenticated to hop ([1.1.1.1]:22) using \"password\".", log: log)); XCTAssertEqual(k.d, [:])
    }
    func testCancellingStopsAtOnce() throws {
        let k = Kept(), log = dir.appendingPathComponent("log"), t = Date()
        XCTAssertThrowsError(try signIn(k, ["me@h's password:", "me@h's password:"], right: "x", type: "CANCEL", cancel: true, log: log)) { XCTAssertEqual($0.localizedDescription, "Stopped connecting.") }
        XCTAssertLessThan(Date().timeIntervalSince(t), 5); XCTAssertEqual(try String(contentsOf: log, encoding: .utf8).split(separator: "\n").count, 1)
    }
    func testSettingsOfServersOnTheWay() {
        func ask(_ host: String) -> Questions.Settings { SFTP.settings(["/usr/bin/ssh", "-F", cfg.path, "-s", "--", host, "sftp"]) }
        let cfg = put(dir, "cfg", "Host a\n ProxyJump good\nHost b\n ProxyJump good,me@bad:2222\nHost c\n ProxyJump a\nHost d\n ProxyJump b\nHost bad\n ProxyCommand /opt/tool %h\n")
        for h in ["a", "c", "plain"] { XCTAssertTrue(ask(h).runsNothing, h) }; for h in ["b", "d", "bad"] { XCTAssertFalse(ask(h).runsNothing, h) }
    }
}
