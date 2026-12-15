// MIT License - Copyright (c) fintonlabs.com
import Foundation

/// A published version, read from GitHub's "latest release" answer.
public struct Release: Equatable, Sendable {
    public let version: String, notes: String
    public let page: URL, image: URL

    public init?(github data: Data) {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        struct Payload: Decodable { let tag_name: String; let html_url: URL; let body: String?; let assets: [Asset] }
        guard let p = try? JSONDecoder().decode(Payload.self, from: data),
              let dmg = p.assets.first(where: { $0.name.hasSuffix(".dmg") }), dmg.browser_download_url.scheme == "https" else { return nil }
        version = p.tag_name.hasPrefix("v") ? String(p.tag_name.dropFirst()) : p.tag_name
        notes = (p.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        page = p.html_url; image = dmg.browser_download_url
    }

    /// Number by number, so 0.10.0 is newer than 0.9.9. Anything that is not a plain version never counts as newer.
    public static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int]? { let p = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }; return p.contains(nil) ? nil : p.map { $0! } }
        guard var x = parts(a), var y = parts(b) else { return false }
        while x.count < y.count { x.append(0) }; while y.count < x.count { y.append(0) }
        for (i, j) in zip(x, y) where i != j { return i > j }
        return false
    }
}
