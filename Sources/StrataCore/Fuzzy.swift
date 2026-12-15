// MIT License - Copyright (c) fintonlabs.com
import Foundation

public enum Fuzzy {
    /// Higher is better; nil when the letters do not all appear in order.
    public static func score(_ query: String, _ text: String) -> Int? {
        let q = Array(query.lowercased().filter { $0 != " " })
        if q.isEmpty { return 0 }
        let original = Array(text), t = Array(text.lowercased())
        guard t.count == original.count, q.count <= t.count else { return nil }
        var best: Int?
        for start in t.indices where t[start] == q[0] {
            var qi = 0, score = 0, last = -2
            for i in start..<t.count where qi < q.count && t[i] == q[qi] {
                let boundary = i == 0 || !(t[i - 1].isLetter || t[i - 1].isNumber) || (original[i].isUppercase && original[i - 1].isLowercase)
                score += 1 + (i == last + 1 ? 11 : 0) + (boundary ? 8 : 0)
                last = i; qi += 1
            }
            guard qi == q.count else { break }
            let s = score * 4 - (last - start) - start / 2 - t.count / 8
            if best == nil || s > best! { best = s }
        }
        return best
    }
}
