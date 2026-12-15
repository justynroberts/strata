// MIT License - Copyright (c) fintonlabs.com
import Foundation
import UniformTypeIdentifiers

/// The families a file can belong to. Every colour in the app comes from this.
public enum FileKind: String, CaseIterable, Codable, Sendable {
    case folder, image, video, audio, document, code, archive, app, other

    public var title: String {
        switch self {
        case .folder: return "Folders"
        case .image: return "Images"
        case .video: return "Video"
        case .audio: return "Audio"
        case .document: return "Documents"
        case .code: return "Code"
        case .archive: return "Archives"
        case .app: return "Apps"
        case .other: return "Other"
        }
    }

    private static let table: [String: FileKind] = {
        var t: [String: FileKind] = [:]
        func add(_ k: FileKind, _ s: String) { for e in s.split(separator: " ") { t[String(e)] = k } }
        add(.image, "jpg jpeg png gif heic heif webp tiff tif bmp svg ico icns raw cr2 cr3 nef arw dng psd ai sketch fig avif xcf orf rw2")
        add(.video, "mp4 mov m4v mkv avi webm mpg mpeg wmv flv 3gp mts m2ts prores braw")
        add(.audio, "mp3 wav aif aiff flac m4a aac ogg opus mid midi als alp adg adv amxd band logicx caf wma asd")
        add(.document, "pdf doc docx pages txt rtf md markdown odt xls xlsx numbers csv tsv ppt pptx key epub tex eml msg ics vcf log")
        add(.code, "swift c h m mm cpp cc hpp rs go py rb js mjs cjs ts tsx jsx java kt kts scala cs php pl lua sh zsh bash fish sql html htm css scss sass less vue svelte json jsonl yaml yml toml xml plist ini conf cfg env lock gradle tf tfvars hcl dart r jl ex exs erl hs clj zig nim asm wat ipynb map proto graphql dockerfile makefile cmake patch diff")
        add(.archive, "zip tar gz tgz bz2 xz 7z rar zst lz4 dmg iso pkg jar war cab deb rpm xip sparseimage sparsebundle")
        add(.app, "app framework bundle plugin kext prefpane appex xcframework component vst vst3 dylib so dll exe ipa apk wasm a o")
        return t
    }()

    /// The extensions that mean this kind. Folders and "other" have none.
    public var extensions: [String] { Self.table.filter { $0.value == self }.map(\.key).sorted() }

    /// Extension lookup only, so it is cheap enough to run for every file in a scan.
    public static func of(ext: String, isDirectory: Bool = false) -> FileKind {
        let known = table[ext.lowercased()]
        if isDirectory { return known ?? .folder }
        return known ?? .other
    }

    /// Adds names without an extension (Makefile) and falls back to the system's type tree.
    public static func of(name: String, isDirectory: Bool, isPackage: Bool) -> FileKind {
        let ext = (name as NSString).pathExtension.lowercased()
        if isDirectory && !isPackage { return .folder }
        if let k = table[ext] { return k }
        if isPackage { return .app }
        if ext.isEmpty { return table[name.lowercased()] ?? .other }
        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .sourceCode) || type.conforms(to: .script) { return .code }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return .archive }
        if type.conforms(to: .text) || type.conforms(to: .compositeContent) { return .document }
        return .other
    }
}

public struct FileItem: Identifiable, Hashable, Sendable {
    public let url: URL
    public let path: String
    public let name: String
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isSymlink: Bool
    public let isHidden: Bool
    public let size: Int64
    public let modified: Date
    public let created: Date
    public let tags: [String]
    public let kind: FileKind
    /// Where the contents are, for files a cloud service looks after. Nil for everything else.
    public let cloud: Cloud?

    public enum Cloud: String, Sendable {
        case away, downloading, uploading, here
        public var title: String {
            switch self { case .away: return "Not downloaded"; case .downloading: return "Downloading"; case .uploading: return "Uploading"; case .here: return "On this Mac" }
        }
    }

    public var id: String { path }
    /// Opens in the browser rather than in an app.
    public var isBrowsable: Bool { isDirectory && !isPackage }
    public var ext: String { (name as NSString).pathExtension }

    static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey, .fileSizeKey,
        .contentModificationDateKey, .creationDateKey, .tagNamesKey,
    ]
    /// Asked only where a cloud service is at work: it costs a call to that service per file.
    static let cloudKeys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey, .ubiquitousItemIsUploadingKey]
    static func inCloud(_ dir: URL) -> Bool {
        dir.path.contains("/Library/Mobile Documents") || dir.path.contains("/Library/CloudStorage/") || FileManager.default.isUbiquitousItem(at: dir)
    }
    static func cloud(_ v: URLResourceValues) -> Cloud? {
        guard v.isUbiquitousItem == true else { return nil }
        if v.ubiquitousItemIsDownloading == true { return .downloading }
        if v.ubiquitousItemDownloadingStatus == .notDownloaded { return .away }
        return v.ubiquitousItemIsUploading == true ? .uploading : .here
    }

    public init?(url: URL) {
        // Read through a fresh URL: resource values are cached per URL object.
        var u = url
        u.removeAllCachedResourceValues()
        guard !Remote.isRemote(url), let v = try? u.resourceValues(forKeys: FileItem.inCloud(url.deletingLastPathComponent()) ? FileItem.keys.union(FileItem.cloudKeys) : FileItem.keys) else { return nil }
        self.init(url: url, values: v)
    }

    init(url: URL, values v: URLResourceValues) {
        self.url = url
        path = url.path
        name = url.path == "/" ? "Macintosh HD" : url.lastPathComponent
        isSymlink = v.isSymbolicLink ?? false
        var dir = v.isDirectory ?? false
        var package = v.isPackage ?? false
        if isSymlink {
            var isDir: ObjCBool = false
            dir = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            if dir {
                package = (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
            }
        }
        isDirectory = dir
        isPackage = package
        isHidden = v.isHidden ?? false
        size = Int64(v.fileSize ?? 0)
        modified = v.contentModificationDate ?? .distantPast
        created = v.creationDate ?? .distantPast
        tags = v.tagNames ?? []
        kind = FileKind.of(name: name, isDirectory: dir, isPackage: package)
        cloud = FileItem.cloud(v)
    }

    init(remote u: URL, name n: String, isDirectory d: Bool, isSymlink l: Bool, size s: Int64, modified m: Date) {
        url = u; path = u.path; name = n; isDirectory = d; isPackage = false; isSymlink = l; isHidden = n.hasPrefix(".")
        size = s; modified = m; created = .distantPast; tags = []; kind = FileKind.of(name: n, isDirectory: d, isPackage: false); cloud = nil
    }
    public var isRemote: Bool { Remote.isRemote(path) }
}

public enum DirectoryLoader {
    public static func load(_ dir: URL, showHidden: Bool) throws -> [FileItem] {
        if Remote.isRemote(dir) { return try RemoteOps.list(dir.path, showHidden: showHidden) }
        let keys = FileItem.inCloud(dir) ? FileItem.keys.union(FileItem.cloudKeys) : FileItem.keys
        let urls = try FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: Array(keys),
            options: showHidden ? [] : [.skipsHiddenFiles])
        return urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: keys) else { return nil }
            // Rebuild on the directory we were asked for, so /tmp does not turn into /private/tmp.
            let url = dir.appendingPathComponent(u.lastPathComponent, isDirectory: v.isDirectory ?? false)
            return FileItem(url: url, values: v)
        }
    }
}

public enum SortKey: String, CaseIterable, Codable, Sendable {
    case name, modified, created, size, kind
    public var title: String {
        switch self {
        case .name: return "Name"
        case .modified: return "Date Modified"
        case .created: return "Date Created"
        case .size: return "Size"
        case .kind: return "Kind"
        }
    }
    /// Dates and sizes are most useful largest first.
    public var defaultAscending: Bool { self == .name || self == .kind }
}

public struct FileSort: Equatable, Codable, Sendable {
    public var key: SortKey
    public var ascending: Bool
    public init(key: SortKey = .name, ascending: Bool = true) { self.key = key; self.ascending = ascending }

    public func sort(_ items: [FileItem], foldersFirst: Bool, folderSize: (String) -> Int64? = { _ in nil }) -> [FileItem] {
        let sizes: [String: Int64] = key == .size
            ? Dictionary(items.map { ($0.path, $0.isDirectory ? (folderSize($0.path) ?? -1) : $0.size) }, uniquingKeysWith: { a, _ in a })
            : [:]
        return items.sorted { a, b in
            if foldersFirst, a.isBrowsable != b.isBrowsable { return a.isBrowsable }
            let byName = a.name.localizedStandardCompare(b.name)
            func decide<T: Comparable>(_ x: T, _ y: T) -> Bool {
                if x == y { return byName == .orderedAscending }
                return ascending ? x < y : x > y
            }
            switch key {
            case .name: return ascending ? byName == .orderedAscending : byName == .orderedDescending
            case .modified: return decide(a.modified, b.modified)
            case .created: return decide(a.created, b.created)
            case .size: return decide(sizes[a.path] ?? 0, sizes[b.path] ?? 0)
            case .kind: return decide(a.kind.title + a.ext.lowercased(), b.kind.title + b.ext.lowercased())
            }
        }
    }
}
