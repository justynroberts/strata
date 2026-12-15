// MIT License - Copyright (c) fintonlabs.com
import Foundation
import StrataCore

/// One Spotlight question. Spotlight can stall indefinitely, so every query has a deadline.
@MainActor
final class Spotlight {
    private let q = NSMetadataQuery()
    private var token: NSObjectProtocol?
    private var deadline: DispatchWorkItem?
    private var done: (([String], _ timedOut: Bool) -> Void)?

    init(_ predicate: NSPredicate, scope: String?, limit: Int = 2000, sort: String? = nil, done: @escaping ([String], Bool) -> Void) {
        self.done = done
        // NSMetadataQuery throws, which ends the app, if an AND or OR holds only one condition.
        var p = predicate
        while let c = p as? NSCompoundPredicate, c.compoundPredicateType != .not, c.subpredicates.count == 1, let only = c.subpredicates[0] as? NSPredicate { p = only }
        q.predicate = p
        q.searchScopes = [scope.map { URL(fileURLWithPath: $0) as Any } ?? NSMetadataQueryLocalComputerScope]
        if let sort { q.sortDescriptors = [NSSortDescriptor(key: sort, ascending: false)] }
        token = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(limit, timedOut: false) }
        }
        let d = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.finish(limit, timedOut: true) } }
        deadline = d
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: d)
        q.start()
    }

    private func finish(_ limit: Int, timedOut: Bool) {
        guard let cb = done else { return }
        done = nil
        q.disableUpdates()
        let paths = (0..<min(limit, q.resultCount)).compactMap { (q.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String }
        stop()
        cb(paths, timedOut && paths.isEmpty)
    }
    func stop() {
        done = nil; deadline?.cancel(); q.stop()
        if let t = token { NotificationCenter.default.removeObserver(t); token = nil }
    }
}
