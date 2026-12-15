// MIT License - Copyright (c) fintonlabs.com
import Foundation

/// What an AI model is allowed to suggest. It names things in one folder; this type decides
/// whether each suggestion is safe, and the ordinary file engine carries it out.
public struct FilePlan: Sendable {
    public struct Raw: Codable, Sendable {
        public struct Action: Codable, Sendable {
            public var op: String       // "move", "rename", "trash", "folder"
            public var source: String   // a name in the folder; empty for "folder"
            public var target: String   // new name, or folder to move into; empty for "trash"
            public init(op: String, source: String, target: String) { self.op = op; self.source = source; self.target = target }
        }
        public var reply: String
        public var filter: String
        public var actions: [Action]
        public init(reply: String, filter: String = "", actions: [Action] = []) { self.reply = reply; self.filter = filter; self.actions = actions }
    }
    public enum Op: String, Sendable { case move, rename, trash, folder }
    public struct Step: Identifiable, Sendable {
        public let id: Int
        public let op: Op
        public let source: URL?
        public let target: String
        /// Why it can't run. Steps with a problem are shown but never carried out.
        public var problem: String?
        public var enabled: Bool
    }

    public let folder: URL
    public let reply: String
    public let filter: String
    public var steps: [Step]

    static func safeRelative(_ p: String) -> String? {
        let parts = p.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !p.hasPrefix("/"), !p.hasPrefix("~"), !parts.isEmpty, parts.count <= 4,
              parts.allSatisfy({ (try? FileOps.validate(name: $0)) != nil }) else { return nil }
        return parts.joined(separator: "/")
    }

    public init(_ raw: Raw, folder: URL, names: Set<String>) {
        self.folder = folder
        reply = raw.reply
        filter = raw.filter
        var used = Set<String>()
        steps = raw.actions.enumerated().compactMap { i, a in
            guard let op = Op(rawValue: a.op.lowercased()) else { return nil }
            var problem: String?
            let known = names.contains(a.source)
            let target: String
            switch op {
            case .move:
                target = Self.safeRelative(a.target) ?? a.target
                if Self.safeRelative(a.target) == nil { problem = "Outside this folder" }
                else if target == a.source || target.hasPrefix(a.source + "/") { problem = "Can’t go inside itself" }
                else if let dir = Self.linkOnTheWay(target, folder) { problem = "“\(dir)” is a link to somewhere else" }
            case .rename:
                target = a.target
                do { try FileOps.validate(name: target) } catch { problem = error.localizedDescription }
                if problem == nil, target != a.source, FileOps.exists(folder.appendingPathComponent(target)),
                   !FileOps.sameFile(folder.appendingPathComponent(a.source), folder.appendingPathComponent(target)) { problem = "That name is taken" }
            case .folder:
                target = Self.safeRelative(a.target) ?? a.target
                if Self.safeRelative(a.target) == nil { problem = "Outside this folder" }
            case .trash: target = ""
            }
            if op != .folder {
                if !known { problem = "No such item here" }
                else if !used.insert(a.source).inserted { problem = "Already in another step" }
            }
            // Throwing things away is never pre-ticked.
            return Step(id: i, op: op, source: op == .folder ? nil : folder.appendingPathComponent(a.source),
                        target: target, problem: problem, enabled: problem == nil && op != .trash)
        }
    }

    /// A symlinked folder would quietly carry files out of the folder the user is looking at.
    static func linkOnTheWay(_ rel: String, _ folder: URL) -> String? {
        var u = folder
        for p in rel.split(separator: "/") {
            u.appendPathComponent(String(p))
            var st = stat()
            if lstat(u.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK { return String(p) }
        }
        return nil
    }

    public func run(job: FileJob) -> OpResult {
        var out = OpResult(record: UndoRecord(label: "Apply Plan"))
        let fm = FileManager.default
        func take(_ r: OpResult) { out.record.steps += r.record.steps; out.errors += r.errors; out.produced += r.produced }
        func ensure(_ rel: String) throws -> URL {
            // Checked again here: an earlier step may have put a link where there was nothing.
            if let l = Self.linkOnTheWay(rel, folder) { throw FileOpError("“\(l)” is a link to somewhere else.") }
            var u = folder
            for p in rel.split(separator: "/") {
                u.appendPathComponent(String(p))
                if !FileOps.exists(u) {
                    try fm.createDirectory(at: u, withIntermediateDirectories: false)
                    out.record.steps.append(.created(u))
                }
            }
            return u
        }
        for s in steps where s.enabled && s.problem == nil {
            do {
                switch s.op {
                case .folder: out.produced.append(try ensure(s.target))
                case .move: take(FileOps.transfer([s.source!], to: try ensure(s.target), move: true, policy: .keepBoth, job: FileJob(label: "")))
                case .rename: take(try FileOps.rename(s.source!, to: s.target))
                case .trash: take(FileOps.trash([s.source!]))
                }
            } catch { out.errors.append("\(s.source?.lastPathComponent ?? s.target): \(error.localizedDescription)") }
        }
        job.finish()
        return out
    }

    /// JSON Schema shared by every provider that supports one.
    public static let schema: [String: Any] = [
        "type": "object", "additionalProperties": false, "required": ["reply", "filter", "actions"],
        "properties": [
            "reply": ["type": "string"], "filter": ["type": "string"],
            "actions": ["type": "array", "items": [
                "type": "object", "additionalProperties": false, "required": ["op", "source", "target"],
                "properties": ["op": ["type": "string", "enum": ["move", "rename", "trash", "folder"]],
                               "source": ["type": "string"], "target": ["type": "string"]],
            ] as [String: Any]],
        ] as [String: Any],
    ]
}
