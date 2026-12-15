// MIT License - Copyright (c) fintonlabs.com
import XCTest
@testable import StrataCore

final class LogicTests: TempCase {
    func items() -> [FileItem] { try! DirectoryLoader.load(dir, showHidden: false).sorted { $0.name < $1.name } }

    func testBatchRenameSwapAndUndo() throws {
        let a = file("a.txt", "A"), b = file("b.txt", "B")
        let r = try BatchRename.apply([.init(url: a, newName: "b.txt"), .init(url: b, newName: "a.txt")])
        XCTAssertEqual(read("a.txt"), "B"); XCTAssertEqual(read("b.txt"), "A")
        XCTAssertEqual(undo(r.record).errors, [])
        XCTAssertEqual(read("a.txt"), "A"); XCTAssertEqual(read("b.txt"), "B")
    }

    func testBatchRenameRules() {
        file("IMG_1.JPG"); file("IMG_2.JPG")
        var b = BatchRename(); b.find = "img_(\\d)"; b.regex = true; b.replace = "Trip $1"; b.number = .before; b.start = 9; b.digits = 3
        XCTAssertEqual(b.preview(items()).map(\.newName), ["009 Trip 1.JPG", "010 Trip 2.JPG"])
        b = BatchRename(); b.number = .replace; b.prefix = "x"; b.letterCase = .lower
        XCTAssertEqual(b.preview(items()).map(\.newName), ["x01.jpg", "x02.jpg"])
    }

    func testBatchRenameProblems() throws {
        file("a1.txt"); file("a2.txt"); file("b.txt")
        var b = BatchRename(); b.find = "\\d"; b.regex = true
        let p = b.preview(Array(items().prefix(2)))
        XCTAssertTrue(p.allSatisfy { $0.problem != nil })
        XCTAssertThrowsError(try BatchRename.apply(p))
        b.find = "a1"; b.replace = "b"
        XCTAssertNotNil(b.preview([items()[0]])[0].problem)
        XCTAssertEqual(names(), ["a1.txt", "a2.txt", "b.txt"])
        b.find = "("; XCTAssertNotNil(b.patternError)
    }

    func testScannerStatsAndTree() throws {
        file("p/a.png", String(repeating: "a", count: 10_000)); file("p/q/b.swift", String(repeating: "b", count: 5_000))
        file("p/X.app/Contents/pic.png", String(repeating: "c", count: 3_000))
        try fm.linkItem(at: dir.appendingPathComponent("p/a.png"), to: dir.appendingPathComponent("p/a-again.png"))
        let n = try XCTUnwrap(FolderScanner.scan(dir.appendingPathComponent("p").path, tree: true))
        XCTAssertEqual(n.stats.bytes, 18_000, "hard links count once")
        XCTAssertEqual(n.stats.byKind, [.image: 10_000, .code: 5_000, .app: 3_000])
        XCTAssertEqual(n.stats.layers.map(\.kind), [.image, .code, .app])
        XCTAssertEqual(n.children.map(\.name).sorted(), ["X.app", n.children.contains { $0.name == "a.png" } ? "a.png" : "a-again.png", "q"])
        XCTAssertNil(FolderScanner.scan(dir.path + "/missing"))
    }

    func testScannerFoldsSmallOnesAndSurvivesLockedFolders() throws {
        for i in 0..<30 { file("m/f\(i)", String(repeating: "a", count: 100 + i)) }
        let locked = folder("m/locked"); file("m/locked/x")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let n = try XCTUnwrap(FolderScanner.scan(dir.appendingPathComponent("m").path, tree: true, keep: 10))
        XCTAssertEqual(n.stats.unreadable, 1)
        XCTAssertEqual(n.children.filter(\.isRemainder).count, 1)
        XCTAssertEqual(n.children.reduce(0) { $0 + $1.bytes }, n.bytes)
    }

    func testTreemapFillsWithoutOverlap() {
        let w: [Double] = [60, 40, 30, 20, 10, 5, 5, 1], r = CGRect(x: 10, y: 20, width: 400, height: 250)
        let out = Treemap.layout(w, in: r)
        XCTAssertEqual(out.count, w.count)
        for (i, a) in out.enumerated() {
            XCTAssertEqual(Double(a.width * a.height), w[i] / 171 * 100_000, accuracy: 0.5)
            XCTAssertTrue(r.insetBy(dx: -0.01, dy: -0.01).contains(a))
            for b in out[(i + 1)...] { let x = a.intersection(b); XCTAssertTrue(x.isNull || x.width * x.height < 0.01) }
        }
        XCTAssertEqual(Treemap.layout([0, 0], in: r), [.zero, .zero])
    }

    func testFuzzy() {
        XCTAssertNil(Fuzzy.score("xyz", "Documents"))
        XCTAssertGreaterThan(Fuzzy.score("nf", "New Folder")!, Fuzzy.score("nf", "Confetti unfurled") ?? -99)
        XCTAssertGreaterThan(Fuzzy.score("doc", "Documents")!, Fuzzy.score("doc", "dead or cold")!)
    }

    func testSearchQuery() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let q = SearchQuery("Holiday kind:im size:>10mb date:<7d ext:.HEIC tag:red", now: now)
        XCTAssertEqual(q.words, ["holiday"]); XCTAssertEqual(q.kinds, [.image]); XCTAssertEqual(q.exts, ["heic"])
        XCTAssertEqual(q.minSize, 10_000_000); XCTAssertEqual(q.newerThan, now.addingTimeInterval(-604_800)); XCTAssertEqual(q.tags, ["red"])
        XCTAssertTrue(SearchQuery("kind: size:>").isEmpty)
        XCTAssertTrue(SearchQuery("resume").matches(name: "Résumé.pdf"))
        XCTAssertNil(SearchQuery("size:>999999999999999tb").minSize)
    }

    func testDuplicates() throws {
        let body = String(repeating: "d", count: 80_000)
        file("x/a.bin", body); file("y/b.bin", body); file("y/c.bin", String(body.dropLast()) + "e")
        try fm.linkItem(at: dir.appendingPathComponent("x/a.bin"), to: dir.appendingPathComponent("x/hard.bin"))
        let g = Duplicates.find(in: dir)
        XCTAssertEqual(g.count, 1); XCTAssertEqual(g[0].files.count, 2); XCTAssertEqual(g[0].wasted, 80_000)
    }

    func testArchiveRoundTripWithAwkwardNames() throws {
        let a = file("-rf", "dash"), b = file("@list", "at")
        let z = try Archive.zip([a, b], in: dir)
        XCTAssertEqual(z.produced[0].lastPathComponent, "Archive.zip")
        let out = folder("out")
        let e = try Archive.extract(z.produced[0], in: out)
        XCTAssertEqual(names("out"), ["Archive"]); XCTAssertEqual(names("out/Archive"), ["-rf", "@list"])
        XCTAssertEqual(e.errors, [])
        file("bad.zip", "not a zip")
        XCTAssertThrowsError(try Archive.extract(dir.appendingPathComponent("bad.zip"), in: out))
        XCTAssertEqual(names("out"), ["Archive"])
    }

    func testGitParse() {
        let raw = "## main...origin/main [ahead 2, behind 1]\0 M src/a.swift\0R  new.txt\0old.txt\0?? docs/\0UU src/b.swift\0"
        let g = GitStatus.parse(Data(raw.utf8), root: "/r")
        XCTAssertEqual(g.branch, "main"); XCTAssertEqual(g.ahead, 2); XCTAssertEqual(g.behind, 1); XCTAssertEqual(g.changes, 4)
        XCTAssertEqual(g.states["/r/src/a.swift"], .modified); XCTAssertEqual(g.states["/r/src"], .conflict)
        XCTAssertEqual(g.states["/r/new.txt"], .staged); XCTAssertEqual(g.states["/r/docs"], .untracked); XCTAssertNil(g.states["/r/old.txt"])
        XCTAssertEqual(GitStatus.parse(Data("## No commits yet on main\0".utf8), root: "/r").branch, "main")
    }

    func testSorting() {
        file("b10.txt", "22"); file("b2.txt", "1"); folder("zed")
        let by = { (k: SortKey, up: Bool) in FileSort(key: k, ascending: up).sort(self.items(), foldersFirst: true).map(\.name) }
        XCTAssertEqual(by(.name, true), ["zed", "b2.txt", "b10.txt"])
        XCTAssertEqual(by(.size, false), ["zed", "b10.txt", "b2.txt"])
    }

    func testEndingsAskedOfAnIndex() {
        XCTAssertNil(SearchQuery("beach").endings); XCTAssertNil(SearchQuery("kind:folder").endings)
        XCTAssertEqual(SearchQuery("ext:pdf").endings, ["pdf"])
        let e = SearchQuery("kind:image").endings ?? []
        XCTAssertTrue(e.contains("jpg") && e.contains("heic")); XCTAssertFalse(e.contains("pdf"))
    }
}
