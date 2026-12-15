// MIT License - Copyright (c) fintonlabs.com
import AppKit
import QuickLookThumbnailing
import StrataCore

/// Folder icons with their contents banded into the front face, plus cached file thumbnails.
@MainActor
enum Artwork {
    private static let folders = NSCache<NSString, NSImage>()

    static func glyph(_ path: String) -> String? {
        let h = NSHomeDirectory()
        switch path {
        case h: return "house.fill"
        case h + "/Desktop": return "menubar.dock.rectangle"
        case h + "/Documents": return "doc.text.fill"
        case h + "/Downloads": return "arrow.down"
        case h + "/Pictures": return "photo.fill"
        case h + "/Movies": return "film.fill"
        case h + "/Music": return "music.note"
        case h + "/Library", "/Library": return "building.columns.fill"
        case "/Applications", h + "/Applications": return "square.grid.2x2.fill"
        case "/Users": return "person.2.fill"
        case h + "/.Trash": return "trash.fill"
        default: return nil
        }
    }

    static func folder(_ size: CGFloat, path: String, stats: FolderStats?) -> NSImage {
        let layers = stats?.layers ?? []
        let total = Double(max(1, stats?.bytes ?? 1))
        let shares = layers.map { (kind: $0.kind, share: Int((Double($0.bytes) / total * 20).rounded())) }.filter { $0.share > 0 }
        let g = glyph(path)
        let key = "\(Int(size))|\(g ?? "")|\(shares.map { "\($0.kind.rawValue)\($0.share)" }.joined(separator: ","))" as NSString
        if let hit = folders.object(forKey: key) { return hit }
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            drawFolder(in: r, shares: shares, glyph: g); return true
        }
        folders.setObject(img, forKey: key)
        return img
    }

    nonisolated static func drawFolder(in r: NSRect, shares: [(kind: FileKind, share: Int)], glyph: String?) {
        let s = r.width
        func R(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect { NSRect(x: r.minX + x * s, y: r.minY + y * s, width: w * s, height: h * s) }
        let rad = max(1.2, s * 0.05)
        Theme.NS.folderBack.setFill()
        NSBezierPath(roundedRect: R(0.06, 0.62, 0.40, 0.22), xRadius: rad, yRadius: rad).fill()
        NSBezierPath(roundedRect: R(0.06, 0.16, 0.88, 0.60), xRadius: rad, yRadius: rad).fill()
        let front = NSBezierPath(roundedRect: R(0.06, 0.14, 0.88, 0.54), xRadius: rad, yRadius: rad)
        Theme.NS.folderFront.setFill(); front.fill()
        if !shares.isEmpty {
            NSGraphicsContext.saveGraphicsState()
            front.addClip()
            let band = R(0.06, 0.14, 0.88, s < 24 ? 0.20 : 0.19)
            let sum = CGFloat(shares.reduce(0) { $0 + $1.share })
            if s < 24 {
                // Too small for layers: one bar, split along its length.
                var x = band.minX
                for l in shares { let w = band.width * CGFloat(l.share) / sum; Theme.NS.kind(l.kind).setFill(); NSRect(x: x, y: band.minY, width: w, height: band.height).fill(); x += w }
            } else {
                var y = band.minY
                for l in shares {
                    let h = max(s * 0.012, band.height * CGFloat(l.share) / sum)
                    Theme.NS.kind(l.kind).setFill(); NSRect(x: band.minX, y: y, width: band.width, height: h + 0.5).fill(); y += h
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        if let glyph, s >= 24, let sym = NSImage(systemSymbolName: glyph, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: s * 0.2, weight: .semibold).applying(.init(paletteColors: [Theme.NS.side.withAlphaComponent(0.62)]))) {
            let z = sym.size
            sym.draw(in: NSRect(x: r.midX - z.width / 2, y: r.minY + s * 0.5 - z.height / 2, width: z.width, height: z.height))
        }
    }

    // MARK: Files

    private static let thumbs: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.totalCostLimit = 220_000_000; return c }()
    private static let typeIcons = NSCache<NSString, NSImage>()

    /// Instant icon. File types share one; apps have their own.
    static func icon(_ f: FileItem, size: CGFloat) -> NSImage {
        if f.isBrowsable { return folder(size, path: f.path, stats: StatsStore.shared.stats[f.path]) }
        if f.isRemote { return remoteIcon(f) }
        let key = (f.isPackage || f.ext.isEmpty ? f.path : "ext:" + f.ext.lowercased()) as NSString
        if let i = typeIcons.object(forKey: key) { return i }
        let i = NSWorkspace.shared.icon(forFile: f.path)
        typeIcons.setObject(i, forKey: key)
        return i
    }

    /// There is no file here to ask about, so the name decides.
    private static func remoteIcon(_ f: FileItem) -> NSImage {
        let k = "ext:" + f.ext.lowercased() as NSString
        if let i = typeIcons.object(forKey: k) { return i }
        let i = NSWorkspace.shared.icon(for: UTType(filenameExtension: f.ext) ?? .data)
        typeIcons.setObject(i, forKey: k); return i
    }
    /// Not for files on a server or only in the cloud: drawing one would download it.
    static func wantsThumb(_ f: FileItem) -> Bool {
        !f.isRemote && f.cloud != .away && !f.isDirectory && f.size > 0 && (f.kind == .image || f.kind == .video || f.kind == .document || f.kind == .audio)
    }
    private static func key(_ f: FileItem, _ size: CGFloat) -> NSString { "\(f.path)|\(f.modified.timeIntervalSince1970)|\(Int(size))" as NSString }
    private static func bucket(_ s: CGFloat) -> CGFloat { [20, 64, 128, 256, 512].first { $0 >= s } ?? 512 }

    static func cachedThumb(_ f: FileItem, size: CGFloat) -> NSImage? { thumbs.object(forKey: key(f, bucket(size))) }

    static func thumb(_ f: FileItem, size: CGFloat, done: @escaping @MainActor (NSImage) -> Void) -> QLThumbnailGenerator.Request? {
        let b = bucket(size), k = key(f, b) as String
        let req = QLThumbnailGenerator.Request(fileAt: f.url, size: CGSize(width: b, height: b), scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            guard let rep else { return }
            let img = rep.nsImage
            DispatchQueue.main.async {
                thumbs.setObject(img, forKey: k as NSString, cost: Int(b * b * 16))
                done(img)
            }
        }
        return req
    }
    static func cancel(_ r: QLThumbnailGenerator.Request?) { if let r { QLThumbnailGenerator.shared.cancel(r) } }

    /// Only what needs attention gets a mark; a file that is here looks like any other.
    static func cloudBadge(_ c: FileItem.Cloud?) -> NSImage? {
        let n: String
        switch c { case .away: n = "icloud.and.arrow.down"; case .downloading: n = "arrow.down.circle"; case .uploading: n = "icloud.and.arrow.up"; default: return nil }
        return NSImage(systemSymbolName: n, accessibilityDescription: c?.title)?.withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
    }

    static let typeNames = NSCache<NSString, NSString>()
    static func typeName(_ f: FileItem) -> String {
        if f.isBrowsable { return f.isSymlink ? "Folder link" : "Folder" }
        let e = f.ext.lowercased()
        if e.isEmpty { return f.isPackage ? "Package" : "Document" }
        if let n = typeNames.object(forKey: e as NSString) { return n as String }
        var n = UTType(filenameExtension: e)?.localizedDescription ?? "\(e.uppercased()) file"
        n = n.prefix(1).uppercased() + n.dropFirst()
        typeNames.setObject(n as NSString, forKey: e as NSString)
        return n
    }
}
import UniformTypeIdentifiers
