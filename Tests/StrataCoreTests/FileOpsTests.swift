// MIT License - Copyright (c) fintonlabs.com
import XCTest
@testable import StrataCore

/// Every test works inside its own temporary folder, and takes back out of the Trash whatever it put there.
class TempCase: XCTestCase {
    var dir: URL!
    var trashed: [URL] = []
    let fm = FileManager.default

    override func setUpWithError() throws {
        dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("strata-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() {
        try? fm.removeItem(at: dir)
        trashed.forEach { try? fm.removeItem(at: $0) }
    }
    @discardableResult func file(_ p: String, _ s: String = "x") -> URL {
        let u = dir.appendingPathComponent(p)
        try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(s.utf8).write(to: u)
        return u
    }
    @discardableResult func folder(_ p: String) -> URL {
        let u = dir.appendingPathComponent(p)
        try! fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    func read(_ p: String) -> String? { try? String(contentsOf: dir.appendingPathComponent(p), encoding: .utf8) }
    func names(_ p: String = "") -> [String] { (try! fm.contentsOfDirectory(atPath: dir.appendingPathComponent(p).path)).sorted() }
    func note(_ r: OpResult) -> OpResult {
        for case let .trashed(_, t) in r.record.steps { trashed.append(t) }
        return r
    }
    func go(_ s: [URL], _ d: URL, move: Bool = false, _ p: ConflictPolicy = .keepBoth) -> OpResult {
        note(FileOps.transfer(s, to: d, move: move, policy: p, job: FileJob(label: "t")))
    }
    func undo(_ r: UndoRecord) -> OpResult { note(FileOps.undo(r)) }
}

final class FileOpsTests: TempCase {
    func testCopyThenUndoThenRedo() {
        let a = file("a.txt", "hello"), d = folder("d")
        let r = go([a], d)
        XCTAssertEqual(r.errors, [])
        XCTAssertEqual(read("d/a.txt"), "hello")
        let u = undo(r.record)
        XCTAssertEqual(names("d"), [])
        XCTAssertEqual(undo(u.record).errors, [])
        XCTAssertEqual(read("d/a.txt"), "hello")
    }

    func testCopyFolderKeepsEverything() throws {
        file("src/one/a.txt", "1"); file("src/.hidden", "2")
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("src/link").path, withDestinationPath: "one/a.txt")
        XCTAssertEqual(go([dir.appendingPathComponent("src")], folder("d")).errors, [])
        XCTAssertEqual(names("d/src"), [".hidden", "link", "one"])
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: dir.appendingPathComponent("d/src/link").path), "one/a.txt")
    }

    func testDuplicateInPlace() {
        let a = file("a.txt")
        _ = go([a], dir); _ = go([a], dir)
        XCTAssertEqual(names(), ["a copy 2.txt", "a copy.txt", "a.txt"])
    }

    func testMoveToSameFolderIsNothing() {
        let r = go([file("a.txt", "keep")], dir, move: true, .replace)
        XCTAssertTrue(r.record.steps.isEmpty)
        XCTAssertEqual(read("a.txt"), "keep")
    }

    func testReplaceSendsOldToTrashAndUndoRestoresBoth() {
        let a = file("a.txt", "new"), d = folder("d"); file("d/a.txt", "old")
        XCTAssertEqual(FileOps.conflicts([a], in: d), [a])
        for move in [false, true] {
            let r = go([a], d, move: move, .replace)
            XCTAssertEqual(read("d/a.txt"), "new")
            XCTAssertEqual(undo(r.record).errors, [])
            XCTAssertEqual(read("d/a.txt"), "old")
            XCTAssertEqual(read("a.txt"), "new")
        }
    }

    func testSkipAndKeepBoth() {
        let a = file("a.txt", "new"), d = folder("d"); file("d/a.txt", "old")
        _ = go([a], d, .skip)
        XCTAssertEqual(read("d/a.txt"), "old")
        _ = go([a], d, .keepBoth)
        XCTAssertEqual(read("d/a 2.txt"), "new")
        XCTAssertEqual(read("d/a.txt"), "old")
    }

    func testMergeFoldersAndUndo() {
        file("s/F/new.txt", "n"); file("s/F/same.txt", "from-src"); file("s/F/sub/x", "x")
        file("d/F/old.txt", "o"); file("d/F/same.txt", "from-dst"); file("d/F/sub/y", "y")
        let r = go([dir.appendingPathComponent("s/F")], dir.appendingPathComponent("d"), move: true, .merge)
        XCTAssertEqual(r.errors, [])
        XCTAssertEqual(names("d/F"), ["new.txt", "old.txt", "same.txt", "sub"])
        XCTAssertEqual(names("d/F/sub"), ["x", "y"])
        XCTAssertEqual(read("d/F/same.txt"), "from-src")
        XCTAssertEqual(names("s"), [])
        XCTAssertEqual(undo(r.record).errors, [])
        XCTAssertEqual(read("d/F/same.txt"), "from-dst")
        XCTAssertEqual(read("s/F/same.txt"), "from-src")
        XCTAssertEqual(names("s/F"), ["new.txt", "same.txt", "sub"])
    }

    func testFolderIntoItselfIsRefused() {
        let a = folder("a"); folder("a/b")
        for move in [true, false] {
            XCTAssertEqual(go([a], dir.appendingPathComponent("a/b"), move: move).errors.count, 1)
        }
        XCTAssertEqual(names("a/b"), [])
    }

    func testReplacingOwnParentIsRefused() {
        file("b/b/precious.txt", "p")
        let r = go([dir.appendingPathComponent("b/b")], dir, move: true, .replace)
        XCTAssertEqual(r.errors.count, 1)
        XCTAssertEqual(read("b/b/precious.txt"), "p")
    }

    func testCancelledCopyLeavesNothingBehind() {
        let a = file("a.txt", "new"), d = folder("d"); file("d/a.txt", "old")
        let job = FileJob(label: "t"); job.cancel()
        _ = FileOps.transfer([a], to: d, move: false, policy: .replace, job: job)
        XCTAssertEqual(names("d"), ["a.txt"])
        XCTAssertEqual(read("d/a.txt"), "old")
    }

    func testUnreadableFileFailsWholeCopyWithoutLeftovers() throws {
        file("s/ok.txt"); let bad = file("s/secret.txt")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: bad.path)
        let r = go([dir.appendingPathComponent("s")], folder("d"))
        XCTAssertEqual(r.errors.count, 1)
        XCTAssertEqual(names("d"), [])
    }

    func testRename() throws {
        let a = file("a.txt", "1"); file("b.txt", "2")
        XCTAssertThrowsError(try FileOps.rename(a, to: "b.txt"))
        XCTAssertThrowsError(try FileOps.rename(a, to: "x/y"))
        XCTAssertThrowsError(try FileOps.rename(a, to: "  "))
        _ = try FileOps.rename(a, to: "A.txt")
        XCTAssertEqual(names(), ["A.txt", "b.txt"])
    }

    func testUniqueNames() {
        file("a.tar.gz"); file("Report v1.2 final"); file(".env")
        XCTAssertEqual(FileOps.uniqueURL(dir.appendingPathComponent("a.tar.gz")).lastPathComponent, "a 2.tar.gz")
        XCTAssertEqual(FileOps.uniqueURL(dir.appendingPathComponent("Report v1.2 final")).lastPathComponent, "Report v1.2 final 2")
        XCTAssertEqual(FileOps.uniqueURL(dir.appendingPathComponent(".env")).lastPathComponent, ".env 2")
    }

    func testUndoRefusesToOverwrite() {
        let a = file("a.txt", "orig"), d = folder("d")
        let r = go([a], d, move: true)
        file("a.txt", "someone else")
        XCTAssertEqual(undo(r.record).errors.count, 1)
        XCTAssertEqual(read("a.txt"), "someone else")
        XCTAssertEqual(read("d/a.txt"), "orig")
    }

    func testPauseHoldsAndResumeCompletes() {
        let job = FileJob(label: "t"); job.pause()
        let a = file("a.txt"), d = folder("d")
        let done = expectation(description: "done")
        DispatchQueue.global().async { _ = FileOps.transfer([a], to: d, move: false, policy: .skip, job: job); done.fulfill() }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(names("d"), [])
        job.resume()
        wait(for: [done], timeout: 5)
        XCTAssertEqual(names("d"), ["a.txt"])
    }

    /// A real second volume, because rename(2) and copy-then-delete are different code.
    func testMoveAcrossVolumes() throws {
        let img = dir.appendingPathComponent("v.dmg"), mnt = folder("mnt")
        let made = try Shell.run("/usr/bin/hdiutil", ["create", "-size", "20m", "-fs", "APFS", "-volname", "StrataTest", img.path])
        try XCTSkipIf(made.status != 0, "no disk image: \(made.err)")
        let att = try Shell.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-mountpoint", mnt.path, img.path])
        try XCTSkipIf(att.status != 0, "no mount: \(att.err)")
        defer { _ = try? Shell.run("/usr/bin/hdiutil", ["detach", "-force", mnt.path]) }
        file("s/F/a.bin", String(repeating: "z", count: 3_000_000))
        let job = FileJob(label: "t")
        let r = FileOps.transfer([dir.appendingPathComponent("s/F")], to: mnt, move: true, policy: .skip, job: job)
        XCTAssertEqual(r.errors, [])
        XCTAssertEqual(names("s"), [])
        XCTAssertEqual(read("mnt/F/a.bin")?.count, 3_000_000)
        XCTAssertEqual(job.snapshot.fraction, 1, accuracy: 0.01)
        XCTAssertEqual(undo(r.record).errors, [])
        XCTAssertEqual(read("s/F/a.bin")?.count, 3_000_000)
        // One file can't be removed: by then others may be gone, so undo must leave the whole copy alone.
        for n in ["1", "2", "3"] { file("p/G/\(n).txt", n) }
        let locked = dir.appendingPathComponent("p/G/2.txt").path
        chflags(locked, UInt32(UF_IMMUTABLE)); defer { chflags(locked, 0) }
        let h = FileOps.transfer([dir.appendingPathComponent("p/G")], to: mnt, move: true, policy: .skip, job: FileJob(label: "t"))
        XCTAssertEqual(h.errors.count, 1); XCTAssertEqual(h.record.steps, [])
        XCTAssertEqual(names("mnt/G"), ["1.txt", "2.txt", "3.txt"])
        chflags(mnt.appendingPathComponent("G/2.txt").path, 0)
        // Too big to fit: the original must survive and nothing partial may remain.
        let big = file("big.bin", String(repeating: "q", count: 40_000_000))
        let f = FileOps.transfer([big], to: mnt, move: true, policy: .skip, job: FileJob(label: "t"))
        XCTAssertEqual(f.errors.count, 1)
        XCTAssertEqual(read("big.bin")?.count, 40_000_000)
        XCTAssertFalse(names("mnt").contains { $0.contains("partial") || $0 == "big.bin" })
    }

    // Cases found by review. Each one used to act on the wrong file.

    func testTwoSourcesWithOneNameNeverReplaceEachOther() {
        let a = file("a/x.txt", "A"), b = file("b/x.txt", "B"), y = file("y.txt", "new"); file("d/y.txt", "old")
        for policy in [ConflictPolicy.replace, .merge, .skip] {
            let d = folder("d-\(policy)"); file("d-\(policy)/y.txt", "old")
            XCTAssertEqual(go([a, b, y], d, policy).errors, [])
            XCTAssertEqual(read("d-\(policy)/x.txt"), "A"); XCTAssertEqual(read("d-\(policy)/x 2.txt"), "B")
            XCTAssertEqual(read("d-\(policy)/y.txt"), policy == .skip ? "old" : "new")
        }
    }
    func testMergingTwoFoldersWithOneNameKeepsBothFiles() {
        file("a/F/x.txt", "A"); file("b/F/x.txt", "B"); file("d/F/z.txt", "Z")
        XCTAssertEqual(go([dir.appendingPathComponent("a/F"), dir.appendingPathComponent("b/F")], dir.appendingPathComponent("d"), .merge).errors, [])
        XCTAssertEqual(names("d/F"), ["x 2.txt", "x.txt", "z.txt"])
    }
    func testMergeTreatsAnAppAsOneThing() {
        file("new/Foo.app/Contents/Info.plist", "new"); file("d/Foo.app/Contents/Info.plist", "old"); file("d/Foo.app/Contents/stale", "old")
        XCTAssertEqual(go([dir.appendingPathComponent("new/Foo.app")], dir.appendingPathComponent("d"), .merge).errors, [])
        XCTAssertEqual(names("d/Foo.app/Contents"), ["Info.plist"])
    }
    func testFailedUndoStepsComeBackForAnotherTry() {
        let a = file("a.txt", "mine"), d = folder("d")
        let r = go([a], d, move: true); file("a.txt", "in the way")
        let u = undo(r.record)
        XCTAssertEqual(u.errors.count, 1); XCTAssertEqual(u.failed, r.record.steps); XCTAssertEqual(read("d/a.txt"), "mine")
        try! fm.removeItem(at: a)
        XCTAssertEqual(undo(UndoRecord(label: "", steps: u.failed)).errors, []); XCTAssertEqual(read("a.txt"), "mine")
    }
    func testRenameOntoAHardLinkIsRefused() throws {
        let a = file("a.txt"); try fm.linkItem(at: a, to: dir.appendingPathComponent("b.txt"))
        XCTAssertThrowsError(try FileOps.rename(a, to: "b.txt"))
        XCTAssertNoThrow(try FileOps.rename(a, to: "A.txt"))
    }
    func testZipKeepsBothNamesAndTags() throws {
        let a = file("a/x.txt", "A"), b = file("b/x.txt", "B")
        XCTAssertEqual(setxattr(a.path, "com.apple.metadata:_kMDItemUserTags", "tag", 3, 0, 0), 0)
        let z = try Archive.zip([a, b], in: dir), out = folder("out")
        let r = try Archive.extract(z.produced[0], in: out), got = r.produced[0]
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: got.path).sorted(), ["x 2.txt", "x.txt"])
        XCTAssertEqual(try String(contentsOf: got.appendingPathComponent("x.txt"), encoding: .utf8), "A")
        XCTAssertEqual(getxattr(got.appendingPathComponent("x.txt").path, "com.apple.metadata:_kMDItemUserTags", nil, 0, 0, 0), 3)
        XCTAssertFalse(names().contains { $0.hasPrefix(".strata") })
        XCTAssertNoThrow(try Archive.zip([a], in: dir))
    }
    func testDownloadedZipStaysQuarantinedAndInside() throws {
        let z = dir.appendingPathComponent("evil.zip")
        let py = "import zipfile,sys\nz=zipfile.ZipFile(sys.argv[1],'w')\nz.writestr('../escaped.txt','x')\nz.writestr('ok.txt','y')\nz.close()"
        XCTAssertEqual(try Shell.run("/usr/bin/python3", ["-c", py, z.path]).status, 0)
        _ = try? Archive.extract(z, in: folder("out"))
        XCTAssertFalse(names().contains("escaped.txt")); XCTAssertFalse(names("out").contains("escaped.txt"))
        let safe = try Archive.zip([file("s.txt")], in: dir).produced[0]
        XCTAssertEqual(setxattr(safe.path, "com.apple.quarantine", "0081;0;t;", 9, 0, 0), 0)
        let r = try Archive.extract(safe, in: folder("out2"))
        XCTAssertGreaterThan(getxattr(r.produced[0].path, "com.apple.quarantine", nil, 0, 0, 0), 0)
    }

    func testDamagedZipIsRefused() throws {
        let z = dir.appendingPathComponent("z.zip")
        let py = "import zipfile,sys\nz=zipfile.ZipFile(sys.argv[1],'w')\nz.writestr('a.txt','MARKMARKMARK')\nz.close()\nb=bytearray(open(sys.argv[1],'rb').read())\nb[b.index(b'MARKMARK')]^=1\nopen(sys.argv[1],'wb').write(b)"
        XCTAssertEqual(try Shell.run("/usr/bin/python3", ["-c", py, z.path]).status, 0)
        XCTAssertThrowsError(try Archive.extract(z, in: folder("out"))); XCTAssertEqual(names("out"), [])
    }
    func testUndoOfABatchRenameNeverLeavesAHiddenFile() throws {
        let a = file("a.txt", "mine")
        let r = try BatchRename.apply([BatchRename.Change(url: a, newName: "b.txt")]); file("a.txt", "other")
        let u = undo(r.record)
        XCTAssertFalse(u.errors.isEmpty); XCTAssertEqual(names(), ["a.txt", "b.txt"]); XCTAssertEqual(read("b.txt"), "mine")
        try fm.removeItem(at: a)
        XCTAssertEqual(undo(UndoRecord(label: "", steps: u.failed)).errors, []); XCTAssertEqual(names(), ["a.txt"]); XCTAssertEqual(read("a.txt"), "mine")
    }
    func testZippingALockedFileLeavesNothingBehind() throws {
        let a = file("a.txt"), b = file("b.txt"); chflags(a.path, UInt32(UF_IMMUTABLE)); defer { chflags(a.path, 0) }
        _ = try? Archive.zip([a, b], in: dir)
        XCTAssertFalse(names().contains { $0.hasPrefix(".strata") })
    }
}
