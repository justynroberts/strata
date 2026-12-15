// MIT License - Copyright (c) fintonlabs.com
import Foundation

/// "holiday kind:image size:>10mb date:<7d tag:red ext:heic"
public struct SearchQuery: Equatable, Sendable {
    public var words: [String] = []
    public var kinds: Set<FileKind> = []
    public var exts: Set<String> = []
    public var tags: [String] = []
    public var minSize: Int64?
    public var maxSize: Int64?
    public var newerThan: Date?
    public var olderThan: Date?

    public var isEmpty: Bool { self == SearchQuery() }
    public var text: String { words.joined(separator: " ") }

    /// What a name may end in, for asking an index. Nil when the extension alone can't decide.
    public var endings: [String]? {
        if !exts.isEmpty { return exts.sorted() }
        if kinds.isEmpty || kinds.contains(.folder) || kinds.contains(.other) { return nil }
        return kinds.flatMap(\.extensions).sorted()
    }

    public init() {}
    public init(_ raw: String, now: Date = Date()) {
        for token in raw.split(separator: " ").map(String.init) {
            guard let colon = token.firstIndex(of: ":"), colon != token.startIndex else { words.append(token.lowercased()); continue }
            let key = token[..<colon].lowercased()
            let value = token[token.index(after: colon)...].lowercased()
            // Half-typed filters ("kind:") should not empty the list.
            switch key {
            case "kind", "type":
                if let k = Self.kind(value) { kinds.insert(k) }
            case "ext": if !value.isEmpty { exts.insert(value.hasPrefix(".") ? String(value.dropFirst()) : value) }
            case "tag": if !value.isEmpty { tags.append(value) }
            case "size":
                guard let (op, rest) = Self.op(value), let n = Self.bytes(rest) else { continue }
                if op == ">" { minSize = n } else { maxSize = n }
            case "date", "modified":
                if value == "today" { newerThan = Calendar.current.startOfDay(for: now); continue }
                guard let (op, rest) = Self.op(value), let s = Self.seconds(rest) else { continue }
                // "<7d" reads as "less than seven days old".
                if op == "<" { newerThan = now.addingTimeInterval(-s) } else { olderThan = now.addingTimeInterval(-s) }
            default: words.append(token.lowercased())
            }
        }
    }

    static func kind(_ v: String) -> FileKind? {
        guard !v.isEmpty else { return nil }
        return FileKind.allCases.first { $0.rawValue.hasPrefix(v) || $0.title.lowercased().hasPrefix(v) }
    }
    static func op(_ v: String) -> (String, String)? {
        guard let f = v.first else { return nil }
        if f == ">" || f == "<" { return (String(f), String(v.dropFirst())) }
        return (">", v)
    }
    static func bytes(_ v: String) -> Int64? {
        let num = v.prefix { $0.isNumber || $0 == "." }
        guard let n = Double(num) else { return nil }
        let mult: [String: Double] = ["": 1, "b": 1, "k": 1e3, "kb": 1e3, "m": 1e6, "mb": 1e6, "g": 1e9, "gb": 1e9, "t": 1e12, "tb": 1e12]
        guard let m = mult[String(v.dropFirst(num.count))], n * m < 9e18 else { return nil }
        return Int64(n * m)
    }
    static func seconds(_ v: String) -> Double? {
        let num = v.prefix { $0.isNumber }
        let mult: [String: Double] = ["h": 3600, "": 86400, "d": 86400, "w": 604800, "m": 2_592_000, "y": 31_536_000]
        guard let n = Double(num), let m = mult[String(v.dropFirst(num.count))] else { return nil }
        return n * m
    }

    public func matches(_ f: FileItem) -> Bool {
        if !kinds.isEmpty, !kinds.contains(f.kind) { return false }
        if !exts.isEmpty, !exts.contains(f.ext.lowercased()) { return false }
        if let m = minSize, f.isBrowsable || f.size < m { return false }
        if let m = maxSize, f.isBrowsable || f.size > m { return false }
        if let d = newerThan, f.modified < d { return false }
        if let d = olderThan, f.modified > d { return false }
        for t in tags where !f.tags.contains(where: { $0.lowercased().hasPrefix(t) }) { return false }
        return matches(name: f.name)
    }

    /// Ignores case and accents: "resume" finds "Résumé".
    public func matches(name: String) -> Bool {
        words.allSatisfy { name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}
