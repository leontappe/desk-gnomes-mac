import AppKit
import Security

/// Looks for a newer release on GitHub, downloads it, makes sure it is the same app (signed by the
/// same team and notarized by Apple), puts it in place of the running copy and relaunches.
@MainActor
final class Updater {
    static let repo = "leontappe/desk-gnomes-mac"
    static let releasesPage = URL(string: "https://github.com/\(repo)/releases")!
    /// Only an app with this identity may replace the running one.
    static let requirement = "anchor apple generic and identifier \"de.mittwald.desk-gnomes\""
        + " and certificate leaf[subject.OU] = \"DHWAVSUCJL\" and notarized"
    private static let checkEvery: TimeInterval = 6 * 3600

    struct Release {
        let version: String
        let page: URL
        let zip: URL
    }

    enum State {
        case idle
        case checking
        case upToDate(Date)
        case available(Release)
        case installing(String)
        case failed(String)
    }

    private(set) var state: State = .idle { didSet { onChange?() } }
    var onChange: (() -> Void)?
    /// Asked before installing on its own: false while something should not be interrupted.
    var mayInstallNow: () -> Bool = { true }
    var autoInstall: () -> Bool = { true }
    let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    private var timer: Timer?

    /// Why this copy cannot update itself, or nil if it can.
    var blocker: String? {
        guard Self.parse(current) != nil, Bundle.main.bundleURL.pathExtension == "app" else {
            return "Development build: no updates."
        }
        let path = Bundle.main.bundlePath
        if path.contains("/AppTranslocation/") {
            return "Move Desk Gnomes to the Applications folder to get updates."
        }
        if !FileManager.default.isWritableFile(atPath: Bundle.main.bundleURL.deletingLastPathComponent().path) {
            return "No permission to replace the app in \(Bundle.main.bundleURL.deletingLastPathComponent().path)."
        }
        return nil
    }

    var available: Release? {
        if case .available(let r) = state { return r }
        return nil
    }

    var statusText: String {
        if let b = blocker { return b }
        switch state {
        case .idle: return ""
        case .checking: return "Looking for updates…"
        case .upToDate(let d): return "Up to date, checked \(Self.clock.string(from: d))."
        case .available(let r): return "Version \(r.version) is available."
        case .installing(let s): return s
        case .failed(let s): return s
        }
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    func start() {
        guard blocker == nil else { return }
        timer?.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.check() }
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkEvery, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    func check(userInitiated: Bool = false) {
        guard blocker == nil else { onChange?(); return }
        if case .installing = state { return }
        state = .checking
        Task {
            do {
                if let r = try await latest(), let new = Self.parse(r.version), let cur = Self.parse(current), cur.lexicographicallyPrecedes(new) {
                    state = .available(r)
                    if !userInitiated && autoInstall() { installWhenPossible() }
                } else {
                    state = .upToDate(Date())
                }
            } catch {
                state = .failed("Could not look for updates: \(error.localizedDescription)")
            }
        }
    }

    /// Installs now, or once nothing important is going on (checked every minute).
    private func installWhenPossible() {
        guard available != nil else { return }
        if mayInstallNow() { install(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.installWhenPossible() }
    }

    func install() {
        guard let r = available, blocker == nil else { return }
        state = .installing("Downloading \(r.version)…")
        Task {
            do {
                let app = try await download(r)
                state = .installing("Installing \(r.version)…")
                try replaceRunningApp(with: app, version: r.version)
                UserDefaults.standard.set(r.version, forKey: "updatedTo")
                UserDefaults.standard.set(r.page.absoluteString, forKey: "updatedNotes")
                relaunch()
            } catch {
                state = .failed("Update to \(r.version) failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Steps

    private func latest() async throws -> Release? {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("DeskGnomes/\(current)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { return nil }
        if http.statusCode == 404 { return nil }   // no release yet
        guard http.statusCode == 200 else { throw TOMLError(description: "GitHub answered \(http.statusCode)") }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let assets = json["assets"] as? [[String: Any]] ?? []
        guard let zip = assets.first(where: { ($0["name"] as? String) == "DeskGnomes-\(version).zip" })
            .flatMap({ ($0["browser_download_url"] as? String).flatMap(URL.init(string:)) }) else { return nil }
        return Release(version: version, page: page, zip: zip)
    }

    /// Download and unpack; returns the verified app in a temporary folder.
    private func download(_ r: Release) async throws -> URL {
        var req = URLRequest(url: r.zip)
        req.setValue("DeskGnomes/\(current)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 120
        let (file, resp) = try await URLSession.shared.download(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw TOMLError(description: "download failed") }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("desk-gnomes-update-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let zip = dir.appendingPathComponent("update.zip")
        try fm.moveItem(at: file, to: zip)
        try await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
        let app = dir.appendingPathComponent("Desk Gnomes.app")
        try Self.verify(app, version: r.version)
        return app
    }

    /// The new copy must be this app, in the announced version, intact, signed by the same team and notarized.
    static func verify(_ app: URL, version: String) throws {
        guard let info = Bundle(url: app)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == "de.mittwald.desk-gnomes",
              info["CFBundleShortVersionString"] as? String == version else {
            throw TOMLError(description: "the download is not Desk Gnomes \(version)")
        }
        var code: SecStaticCode?
        var req: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else {
            throw TOMLError(description: "cannot check the signature")
        }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode))
        var err: Unmanaged<CFError>?
        guard SecStaticCodeCheckValidityWithErrors(code, flags, req, &err) == errSecSuccess else {
            let why = err?.takeRetainedValue().localizedDescription ?? "unknown"
            throw TOMLError(description: "the download's signature does not check out (\(why))")
        }
    }

    /// Swap the new app in where the running one lives. The running process keeps its files open.
    private func replaceRunningApp(with app: URL, version: String) throws {
        let fm = FileManager.default
        let current = Bundle.main.bundleURL
        // Copy next to the target first, so the swap happens on one volume.
        let staged = current.deletingLastPathComponent().appendingPathComponent(".Desk Gnomes \(version).app")
        try? fm.removeItem(at: staged)
        try fm.copyItem(at: app, to: staged)
        do {
            _ = try fm.replaceItemAt(current, withItemAt: staged)
        } catch {
            try? fm.removeItem(at: staged)
            throw error
        }
        try? fm.removeItem(at: app.deletingLastPathComponent())
    }

    /// Start the new copy once this process has quit (one instance at a time), then quit.
    private func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                       "sh", "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    private static func run(_ tool: String, _ args: [String]) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            p.terminationHandler = { p in
                p.terminationStatus == 0 ? c.resume() : c.resume(throwing: TOMLError(description: "\(tool) failed"))
            }
            do { try p.run() } catch { c.resume(throwing: error) }
        }
    }

    /// "0.3.10" → [0, 3, 10]; nil for anything that is not a plain version.
    nonisolated static func parse(_ v: String) -> [Int]? {
        let parts = v.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        var out = parts.compactMap { $0 }
        while out.count < 3 { out.append(0) }
        return out
    }
}
