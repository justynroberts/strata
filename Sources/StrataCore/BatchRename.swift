// MIT License - Copyright (c) fintonlabs.com
import Foundation

public struct BatchRename: Equatable, Sendable {
    public enum Case: String, CaseIterable, Sendable { case keep = "Keep", lower = "lowercase", upper = "UPPERCASE", title = "Title Case" }
    public enum Number: String, CaseIterable, Sendable { case none = "Off", before = "Before name", after = "After name", replace = "Instead of name" }

    public var find = ""
    public var replace = ""
    public var regex = false
    public var caseSensitive = false
    public var prefix = ""
    public var suffix = ""
    public var letterCase: Case = .keep
    public var number: Number = .none
    public var start = 1
    public var digits = 2
    public init() {}

    public struct Change: Identifiable, Equatable, Sendable {
        public let url: URL
        public let newName: String
        public var problem: String?
        public var id: String { url.path }
        public var changed: Bool { newName != url.lastPathComponent }
    }

    public var patternError: String? {
        guard regex, !find.isEmpty else { return nil }
        return (try? NSRegularExpression(pattern: find)) == nil ? "That pattern isn’t valid." : nil
    }

    func newName(_ name: String, index: Int, isFolder: Bool) -> String {
        var (base, ext) = isFolder ? (name, "") : FileOps.split(name)
        if !find.isEmpty {
            if regex {
                if let re = try? NSRegularExpression(pattern: find, options: caseSensitive ? [] : .caseInsensitive) {
                    base = re.stringByReplacingMatches(in: base, range: NSRange(base.startIndex..., in: base), withTemplate: replace)
                }
            } else {
                base = base.replacingOccurrences(of: find, with: replace, options: caseSensitive ? [] : .caseInsensitive)
            }
        }
        switch letterCase {
        case .keep: break
        case .lower: base = base.lowercased(); ext = ext.lowercased()
        case .upper: base = base.uppercased()
        case .title: base = base.capitalized
        }
        let n = String(start + index)
        let num = String(repeating: "0", count: max(0, digits - n.count)) + n
        switch number {
        case .none: break
        case .before: base = num + " " + base
        case .after: base = base + " " + num
        case .replace: base = num
        }
        base = prefix + base + suffix
        return ext.isEmpty ? base : base + "." + ext
    }

    public func preview(_ items: [FileItem]) -> [Change] {
        var out = items.enumerated().map { i, f in
            Change(url: f.url, newName: newName(f.name, index: i, isFolder: f.isBrowsable), problem: nil)
        }
        // Disks are usually case-insensitive, so compare that way.
        func key(_ c: Change) -> String { c.url.deletingLastPathComponent().path + "/" + c.newName.lowercased() }
        let counts = Dictionary(out.map { (key($0), 1) }, uniquingKeysWith: +)
        let moving = Set(out.filter(\.changed).map { $0.url.path.lowercased() })
        for i in out.indices {
            let c = out[i]
            do { try FileOps.validate(name: c.newName) } catch { out[i].problem = error.localizedDescription; continue }
            if counts[key(c), default: 0] > 1 { out[i].problem = "Two items would get this name"; continue }
            let target = c.url.deletingLastPathComponent().appendingPathComponent(c.newName)
            if c.changed, FileOps.exists(target), !moving.contains(target.path.lowercased()) {
                out[i].problem = "Already exists here"
            }
        }
        return out
    }

    /// Goes through temporary names so swaps like a→b, b→a work. Any failure rolls everything back.
    public static func apply(_ changes: [Change]) throws -> OpResult {
        let todo = changes.filter(\.changed)
        if let bad = changes.first(where: { $0.problem != nil }) { throw FileOpError("\(bad.newName): \(bad.problem!)") }
        var done: [(from: URL, to: URL)] = []
        func step(_ a: URL, _ b: URL) throws {
            if FileOps.exists(b), !FileOps.sameEntry(a, b) { throw FileOpError("“\(b.lastPathComponent)” already exists here.") }
            guard Darwin.rename(a.path, b.path) == 0 else { throw FileOpError(String(cString: strerror(errno))) }
            done.append((a, b))
        }
        do {
            var temps: [(URL, Change)] = []
            for c in todo {
                let t = c.url.deletingLastPathComponent().appendingPathComponent(".strata-rename-\(UUID().uuidString)")
                try step(c.url, t)
                temps.append((t, c))
            }
            for (t, c) in temps { try step(t, c.url.deletingLastPathComponent().appendingPathComponent(c.newName)) }
        } catch {
            var stuck: [String] = []
            for d in done.reversed() where Darwin.rename(d.to.path, d.from.path) != 0 { stuck.append("“\(d.from.lastPathComponent)” is now called “\(d.to.lastPathComponent)”") }
            if !stuck.isEmpty { throw FileOpError("\(error.localizedDescription) Some names could not be put back: \(stuck.joined(separator: ", ")).") }
            throw error
        }
        // Recorded with both hops, so undo also survives swaps.
        let steps = done.map { UndoRecord.Step.moved(from: $0.from, to: $0.to) }
        return OpResult(record: UndoRecord(label: "Rename \(todo.count) Items", steps: steps),
                        produced: todo.map { $0.url.deletingLastPathComponent().appendingPathComponent($0.newName) })
    }
}
