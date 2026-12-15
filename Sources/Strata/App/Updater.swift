// MIT License - Copyright (c) fintonlabs.com
import AppKit
import Security
import StrataCore

/// Updates from GitHub Releases. A download is installed only if it carries this app's identifier, is signed by the
/// same team as the running copy, and Gatekeeper accepts it as notarised. The only thing sent is the request itself.
@MainActor @Observable
final class Updater {
    static let shared = Updater()
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    private static var repo: String? { Bundle.main.object(forInfoDictionaryKey: "StrataUpdateRepo") as? String }

    private(set) var ready: Release?
    private(set) var installing = false
    var auto: Bool { didSet { defaults.set(auto, forKey: "autoUpdate"); if auto { Task { await check() } } } }
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var updated: URL?
    private init() { auto = defaults.object(forKey: "autoUpdate") as? Bool ?? true }

    struct Problem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    /// On launch, then hourly. A build run from the source folder has no repo set, and never checks.
    func start() {
        guard Self.repo != nil else { return }
        let t = Timer(timeInterval: 3600, repeats: true) { _ in MainActor.assumeIsolated { if Updater.shared.auto { Task { await Updater.shared.check() } } } }
        t.tolerance = 300; RunLoop.main.add(t, forMode: .common); timer = t
        if auto { Task { try? await Task.sleep(for: .seconds(5)); await check() } }
    }
    @discardableResult private func check() async -> Result<Release?, Error> {
        do {
            let r = try await Self.latest()
            let newer = r.flatMap { Release.isNewer($0.version, than: Self.version) ? $0 : nil }
            if newer != ready { ready = newer }
            return .success(newer)
        } catch { return .failure(error) }
    }
    /// The menu item: always answers, even when there is nothing new.
    func checkNow(_ w: WindowModel) {
        Task {
            switch await check() {
            case .success(.some): offer(w)
            case .success(.none): _ = await Actions.confirm(w, "Strata is up to date", "You have version \(Self.version).", ["OK"])
            case let .failure(e): Actions.alert(w, "Couldn’t check for updates", e.localizedDescription)
            }
        }
    }
    func offer(_ w: WindowModel) {
        guard let r = ready, !installing else { return }
        Task {
            let notes = r.notes.isEmpty ? "" : "\n\n" + (r.notes.count > 900 ? r.notes.prefix(900) + "…" : r.notes)
            guard await Actions.confirm(w, "Strata \(r.version) is ready", "You have \(Self.version). Strata will install it and reopen." + notes, ["Install and Reopen", "Later"]) == 0 else { return }
            guard AppState.shared.idle else { Actions.alert(w, "Strata is still working on files", "Install the update when they have finished."); return }
            installing = true; defer { installing = false }
            do {
                let app = try await Self.install(r)
                ready = nil; updated = app
                NSApp.terminate(nil)
                updated = nil // Only reached if quitting was called off. The new version opens next time.
            } catch { Actions.alert(w, "The update wasn’t installed", error.localizedDescription + "\n\nThis copy has not been changed.") }
        }
    }

    // MARK: Work

    nonisolated private static func latest() async throws -> Release? {
        guard let repo = await repo, let u = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { throw Problem("This build doesn’t update itself.") }
        var q = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        q.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (d, r) = try await URLSession.shared.data(for: q)
        switch (r as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return Release(github: d)
        case 404: return nil // Nothing published yet.
        case 403, 429: return try await latestFromPage(repo)
        case let c: throw Problem("GitHub answered with error \(c).")
        }
    }

    /// The way round GitHub's hourly limit, which other apps on the same connection can use up.
    nonisolated private static func latestFromPage(_ repo: String) async throws -> Release? {
        var q = URLRequest(url: URL(string: "https://github.com/\(repo)/releases/latest")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        q.httpMethod = "HEAD"
        let (_, r) = try await URLSession.shared.data(for: q)
        guard let h = r as? HTTPURLResponse, h.statusCode == 200, let u = h.url, let found = Release(page: u, repo: repo) else { throw Problem("GitHub is limiting requests. Try again in an hour.") }
        return found
    }

    nonisolated private static func install(_ r: Release) async throws -> URL {
        let here = Bundle.main.bundleURL, folder = here.deletingLastPathComponent(), fm = FileManager.default
        guard here.pathExtension == "app" else { throw Problem("Strata isn’t running from an app.") }
        guard !here.path.contains("/AppTranslocation/"), fm.isWritableFile(atPath: folder.path) else { throw Problem("Move Strata to Applications first, then try again.") }
        guard let team = ownTeam() else { throw Problem("This copy isn’t signed, so an update can’t be checked against it.") }

        let work = fm.temporaryDirectory.appendingPathComponent("strata-update-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let (got, resp) = try await URLSession.shared.download(from: r.image)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw Problem("The download failed.") }
        let dmg = work.appendingPathComponent("update.dmg"), mount = work.appendingPathComponent("mount")
        try fm.moveItem(at: got, to: dmg)
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }

        // Copied first and checked second, so what was checked is what gets installed.
        let staged = folder.appendingPathComponent(".Strata-update-\(UUID().uuidString).app")
        defer { try? fm.removeItem(at: staged) }
        try run("/usr/bin/ditto", [mount.appendingPathComponent("Strata.app").path, staged.path])
        try verify(staged, team: team)
        let v = Bundle(url: staged)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        guard v == r.version, Release.isNewer(v, than: await version) else { throw Problem("The download is version \(v), not \(r.version).") }
        try canRun(staged)
        // The download may have taken a while.
        guard await AppState.shared.idle else { throw Problem("Strata started working on files in the meantime. Install the update when that has finished.") }
        _ = try fm.replaceItemAt(here, withItemAt: staged)
        return here
    }

    /// A correct build for some other Mac would replace a working app with one that won't open.
    nonisolated private static func canRun(_ app: URL) throws {
        guard let b = Bundle(url: app) else { throw Problem("The download is damaged.") }
        let need = (b.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String ?? "0").split(separator: ".").map { Int($0) ?? 0 } + [0, 0]
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: need[0], minorVersion: need[1], patchVersion: need.count > 4 ? need[2] : 0)) else { throw Problem("The new version needs macOS \(need[0]).\(need[1]) or later.") }
        #if arch(arm64)
        let mine = NSBundleExecutableArchitectureARM64
        #else
        let mine = NSBundleExecutableArchitectureX86_64
        #endif
        guard b.executableArchitectures?.contains(where: { $0.intValue == mine }) == true else { throw Problem("The new version isn’t made for this Mac’s processor.") }
    }
    nonisolated private static func verify(_ app: URL, team: String) throws {
        var code: SecStaticCode?, rule: SecRequirement?
        let text = "identifier \"com.fintonlabs.strata\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"\(team)\" and notarized"
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &rule) == errSecSuccess,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode), rule) == errSecSuccess
        else { throw Problem("The download isn’t signed by the maker of this copy.") }
        do { try run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path]) } catch { throw Problem("macOS doesn’t accept the download as notarised.") }
    }
    nonisolated private static func ownTeam() -> String? {
        var me: SecCode?, code: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
    /// Waits for this copy to be gone, then opens the new one.
    func reopenIfUpdated() {
        guard let app = updated else { return }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", app.path, "\(ProcessInfo.processInfo.processIdentifier)"]
        try? p.run()
    }
    nonisolated private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Problem("\(URL(fileURLWithPath: tool).lastPathComponent) failed.") }
    }
}
