// MIT License - Copyright (c) fintonlabs.com
import XCTest
@testable import StrataCore

final class PlanHealthTests: TempCase {
    func testPlanCannotLeaveThroughALinkItRenamedItself() throws {
        let t = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("strata-\(UUID().uuidString)"), f = t.appendingPathComponent("f"), out = t.appendingPathComponent("out")
        defer { try? FileManager.default.removeItem(at: t) }
        for d in [f, out] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data("x".utf8).write(to: f.appendingPathComponent("a.txt"))
        try FileManager.default.createSymbolicLink(at: f.appendingPathComponent("Elsewhere"), withDestinationURL: out)
        let p = FilePlan(.init(reply: "", actions: [.init(op: "rename", source: "Elsewhere", target: "Docs"), .init(op: "move", source: "a.txt", target: "Docs")]), folder: f, names: ["Elsewhere", "a.txt"])
        XCTAssertEqual(p.run(job: FileJob(label: "")).errors.count, 1)
        XCTAssertTrue(FileOps.exists(f.appendingPathComponent("a.txt"))); XCTAssertFalse(FileOps.exists(out.appendingPathComponent("a.txt")))
    }

    func plan(_ a: [(String, String, String)]) -> FilePlan {
        FilePlan(.init(reply: "", actions: a.map { .init(op: $0.0, source: $0.1, target: $0.2) }), folder: dir, names: Set(names()))
    }

    func testPlanRunsAndUndoes() {
        file("a.png", "a"); file("b.txt", "b"); file("junk", "j")
        var p = plan([("folder", "", "Docs"), ("move", "a.png", "Pictures/2026"), ("rename", "b.txt", "Notes.txt"), ("trash", "junk", "")])
        XCTAssertFalse(p.steps[3].enabled, "trash must be opted into")
        p.steps[3].enabled = true
        let r = note(p.run(job: FileJob(label: "t")))
        XCTAssertEqual(r.errors, [])
        XCTAssertEqual(names(), ["Docs", "Notes.txt", "Pictures"]); XCTAssertEqual(names("Pictures/2026"), ["a.png"])
        XCTAssertEqual(undo(r.record).errors, [])
        XCTAssertEqual(names(), ["a.png", "b.txt", "junk"])
    }

    func testPlanCannotEscapeTheFolder() throws {
        file("a.txt"); file("b.txt"); folder("F")
        try fm.createSymbolicLink(at: dir.appendingPathComponent("Elsewhere"), withDestinationURL: fm.temporaryDirectory)
        let p = plan([("move", "a.txt", "../up"), ("move", "a.txt", "/etc"), ("move", "a.txt", "~/x"), ("rename", "a.txt", "../../x"),
                      ("folder", "", "x/../../y"), ("trash", "/etc/hosts", ""), ("trash", "../other", ""), ("rename", "a.txt", "b.txt"),
                      ("move", "F", "F/inner"), ("move", "b.txt", "Elsewhere/sub"), ("run", "a.txt", "rm -rf")])
        XCTAssertEqual(p.steps.count, 10, "unknown operations are dropped")
        for s in p.steps { XCTAssertNotNil(s.problem, "\(s.op) \(s.target)"); XCTAssertFalse(s.enabled) }
        var forced = p; for i in forced.steps.indices { forced.steps[i].enabled = true }
        XCTAssertTrue(forced.run(job: FileJob(label: "t")).record.steps.isEmpty)
        XCTAssertEqual(names(), ["Elsewhere", "F", "a.txt", "b.txt"])
    }

    func testDiskVerdicts() throws {
        var d: [String: Any] = ["SMARTStatus": "Verified", "APFSContainerSize": 1000, "APFSContainerFree": 500,
                                "SMARTDeviceSpecificKeysMayVaryNotGuaranteed": ["PERCENTAGE_USED": 8, "TEMPERATURE": 318, "DATA_UNITS_WRITTEN_0": 2]]
        func h() throws -> DiskHealth { try XCTUnwrap(DiskHealth.parse(PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0))) }
        XCTAssertEqual(try h().verdict, .good); XCTAssertEqual(try h().celsius, 45); XCTAssertEqual(try h().bytesWritten, 1_024_000)
        d["APFSContainerFree"] = 50; XCTAssertEqual(try h().verdict, .watch)
        d["SMARTStatus"] = "Failing"; XCTAssertEqual(try h().verdict, .bad)
    }

    func testVitalsAreSane() {
        let r = VitalsReader(); _ = r.read(); Thread.sleep(forTimeInterval: 0.3)
        let v = r.read()
        XCTAssertTrue((0...1).contains(v.cpu)); XCTAssertGreaterThan(v.memoryUsed, 0); XCTAssertLessThanOrEqual(v.memoryUsed, v.memoryTotal)
        XCTAssertGreaterThan(v.procs.count, 20); XCTAssertGreaterThan(v.uptime, 0)
    }
}
