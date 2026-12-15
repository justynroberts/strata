// MIT License - Copyright (c) fintonlabs.com
import CoreServices
import Foundation

/// FSEvents for one folder. Reports every changed directory below it; the caller decides what matters.
/// Starting and stopping a stream can block for a fifth of a second, so both happen off the main thread.
final class Watcher {
    private static let queue = DispatchQueue(label: "strata.watch", qos: .utility)
    private final class Box { var onChange: (([String]) -> Void)?; var stream: FSEventStreamRef?; var asked = "", real = "" }
    private let box = Box()

    init(_ path: String, onChange: @escaping ([String]) -> Void) {
        box.onChange = onChange; box.asked = path
        Self.queue.async { [box] in Self.start(box, path) }
    }
    private static func start(_ box: Box, _ path: String) {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        box.real = realpath(path, &buf) != nil ? String(cString: buf) : path
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { p in p.map { UnsafeRawPointer(Unmanaged<Box>.fromOpaque($0).retain().toOpaque()) } }, release: { p in if let p { Unmanaged<Box>.fromOpaque(p).release() } }, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, paths, _, _ in
            let w = Unmanaged<Box>.fromOpaque(info!).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            // Events come back with symlinks resolved; give them back in the caller's terms.
            w.onChange?(list.map { p in
                let t = p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
                return t == w.real ? w.asked : t.hasPrefix(w.real + "/") ? w.asked + t.dropFirst(w.real.count) : t
            })
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, [box.real] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)) else { return }
        box.stream = s
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
    }
    deinit {
        box.onChange = nil
        Self.queue.async { [box] in if let s = box.stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); box.stream = nil } }
    }
}
