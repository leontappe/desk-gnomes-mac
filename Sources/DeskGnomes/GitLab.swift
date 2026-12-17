import AppKit
import Security

// MARK: - Token storage

enum TokenStore {
    private static let service = "de.mittwald.desk-gnomes.gitlab"

    static func load(host: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: host,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func save(_ token: String, host: String) {
        delete(host: host)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: host,
                                kSecAttrLabel as String: "Desk Gnomes GitLab token (\(host))",
                                kSecValueData as String: Data(token.utf8)]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete(host: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: host]
        SecItemDelete(q as CFDictionary)
    }
}

// MARK: - API client

enum GitLabError: LocalizedError {
    case unauthorized
    case http(Int)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "GitLab did not accept the token (expired or revoked?)"
        case .http(let c): return "GitLab answered with HTTP \(c)"
        case .badResponse: return "GitLab sent an unexpected answer"
        }
    }
}

final class GitLabClient {
    let host: String
    private let token: String
    private let session: URLSession

    init(host: String, token: String) {
        self.host = host
        self.token = token
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.httpAdditionalHeaders = ["User-Agent": "DeskGnomes"]
        session = URLSession(configuration: cfg)
    }

    static func url(host: String, path: String, query: [String: String] = [:]) -> URL? {
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.path = path
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        return c.url
    }

    /// GET /api/v4/<path>; returns the decoded JSON.
    func get(_ path: String, _ query: [String: String] = [:]) async throws -> Any {
        guard let url = Self.url(host: host, path: "/api/v4/" + path, query: query) else { throw GitLabError.badResponse }
        var req = URLRequest(url: url)
        req.setValue(token, forHTTPHeaderField: "PRIVATE-TOKEN")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw GitLabError.badResponse }
        if http.statusCode == 401 { throw GitLabError.unauthorized }
        guard (200..<300).contains(http.statusCode) else { throw GitLabError.http(http.statusCode) }
        return try JSONSerialization.jsonObject(with: data)
    }

    func currentUser() async throws -> String {
        guard let u = try await get("user") as? [String: Any], let name = u["username"] as? String else { throw GitLabError.badResponse }
        return name
    }

    /// Page where the user creates a read-only token for Desk Gnomes, with the form filled in.
    static func tokenPage(host: String) -> URL? {
        url(host: host, path: "/-/user_settings/personal_access_tokens", query: ["name": "Desk Gnomes", "scopes": "read_api"])
    }
}

// MARK: - Activity

/// Something a colleague did on GitLab that their gnome reacts to.
enum ActivityKind: String, CaseIterable {
    case pipelineFailed, pipelineFixed, merged, approved, mrOpened, pushMain, tag, comment, issueOpened, issueClosed

    var title: String {
        switch self {
        case .pipelineFailed: return "Pipeline failed"
        case .pipelineFixed: return "Pipeline green again"
        case .merged: return "Merge request merged"
        case .approved: return "Merge request approved"
        case .mrOpened: return "Merge request opened"
        case .pushMain: return "Push to main/master"
        case .tag: return "Tag / release pushed"
        case .comment: return "Comment written"
        case .issueOpened: return "Issue opened"
        case .issueClosed: return "Issue closed"
        }
    }

    /// Actions to play, in order of preference; the first one the character has wins.
    var actions: [String] {
        switch self {
        case .pipelineFailed: return ["headbang", "saw", "smoke", "vape", "yawn"]
        case .pipelineFixed: return ["dance", "sing", "wave"]
        case .merged: return ["beer", "dance", "wave"]
        case .approved: return ["wave"]
        case .mrOpened: return ["vibecode", "laptop", "hack"]
        case .pushMain: return ["hack", "laptop", "vibecode"]
        case .tag: return ["guitar", "sing", "dance"]
        case .comment: return ["talk", "laptop", "look"]
        case .issueOpened: return ["yawn", "look"]
        case .issueClosed: return ["bosseln", "dance", "wave"]
        }
    }

    /// Higher wins when several things happen at once.
    var priority: Int {
        switch self {
        case .pipelineFailed: return 9
        case .merged, .tag: return 8
        case .pipelineFixed: return 7
        case .approved: return 6
        case .mrOpened, .pushMain: return 5
        case .issueClosed: return 4
        case .issueOpened, .comment: return 3
        }
    }

    var defaultEnabled: Bool { true }

    /// For "Seit vorhin: 3× gemergt, …".
    var tally: String {
        switch self {
        case .pipelineFailed: return "Pipeline rot"
        case .pipelineFixed: return "wieder grün"
        case .merged: return "gemergt"
        case .approved: return "approved"
        case .mrOpened: return "MR eröffnet"
        case .pushMain: return "Push auf main"
        case .tag: return "Release"
        case .comment: return "Kommentar"
        case .issueOpened: return "Ticket eröffnet"
        case .issueClosed: return "Ticket zu"
        }
    }
}

struct Activity {
    let username: String
    let kind: ActivityKind
    /// Short text for the speech bubble with title details.
    let detail: String
    /// Short text without titles (when titles are switched off).
    let plain: String
    /// The page on GitLab: merge request, issue, commit, tag or pipeline.
    var url: URL? = nil
    /// When it happened on GitLab.
    var at: Date? = nil
}

private func shorten(_ s: String, _ n: Int = 48) -> String {
    let t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    return t.count > n ? String(t.prefix(n - 1)) + "…" : t
}

/// Whether an event is one gnomes react to; checked before looking up its project name.
func isInteresting(event e: [String: Any]) -> Bool {
    classify(event: e, project: nil, projectURL: nil) != nil
}

/// Link to what an event is about, below the project's web URL.
private func eventURL(_ e: [String: Any], projectURL: String?) -> URL? {
    guard let base = projectURL else { return nil }
    let type = e["target_type"] as? String ?? ""
    let iid = e["target_iid"] as? Int
    var path: String?
    switch type {
    case "MergeRequest": path = iid.map { "/-/merge_requests/\($0)" }
    case "Issue": path = iid.map { "/-/issues/\($0)" }
    case "Note", "DiffNote", "DiscussionNote":
        let note = e["note"] as? [String: Any]
        let nIID = note?["noteable_iid"] as? Int
        switch note?["noteable_type"] as? String {
        case "MergeRequest": path = nIID.map { "/-/merge_requests/\($0)" }
        case "Issue": path = nIID.map { "/-/issues/\($0)" }
        case "Commit": path = (note?["commit_id"] as? String).map { "/-/commit/\($0)" }
        default: path = nil
        }
        if let id = note?["id"] as? Int, let p = path { path = p + "#note_\(id)" }
    default:
        if let push = e["push_data"] as? [String: Any] {
            let ref = push["ref"] as? String ?? ""
            if push["ref_type"] as? String == "tag" {
                path = "/-/tags/" + (ref.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ref)
            } else if let sha = push["commit_to"] as? String {
                path = "/-/commit/\(sha)"
            }
        }
    }
    return URL(string: base + (path ?? ""))
}

/// Turns one entry of the GitLab Events API into an activity, or nil for things gnomes ignore.
/// `project` is the project's path (the Events API only has its id); references then read the
/// way GitLab writes them, e.g. "m3-helmfile!42" and "inbox#12".
func classify(event e: [String: Any], project: String?, projectURL: String?) -> Activity? {
    guard var a = classifyText(event: e, project: project) else { return nil }
    a.url = eventURL(e, projectURL: projectURL)
    return a
}

private func classifyText(event e: [String: Any], project: String?) -> Activity? {
    guard let user = e["author_username"] as? String, let action = e["action_name"] as? String else { return nil }
    let type = e["target_type"] as? String ?? ""
    let title = e["target_title"] as? String ?? ""
    let proj = project ?? ""
    let mr = (e["target_iid"] as? Int).map { "\(proj)!\($0)" } ?? proj
    let issue = (e["target_iid"] as? Int).map { "\(proj)#\($0)" } ?? proj
    let inProj = project.map { " in \($0)" } ?? ""
    switch (action, type) {
    case ("accepted", "MergeRequest"):
        return Activity(username: user, kind: .merged, detail: "\(mr) gemergt 🍺 \(shorten(title, 36))", plain: "Gemergt! 🍺")
    case ("approved", "MergeRequest"):
        return Activity(username: user, kind: .approved, detail: "LGTM 👍 \(mr) \(shorten(title, 30))", plain: "LGTM 👍")
    case ("opened", "MergeRequest"):
        return Activity(username: user, kind: .mrOpened, detail: "Neuer MR\(inProj): \(shorten(title, 40))", plain: "Neuer MR!")
    case ("opened", "Issue"):
        return Activity(username: user, kind: .issueOpened, detail: "Neues Ticket\(inProj): \(shorten(title, 40))", plain: "Neues Ticket…")
    case ("closed", "Issue"):
        return Activity(username: user, kind: .issueClosed, detail: "\(issue) erledigt ✔︎ \(shorten(title, 30))", plain: "Erledigt ✔︎")
    case ("commented on", _):
        return Activity(username: user, kind: .comment, detail: "Kommentar\(inProj) zu \(shorten(title, 36))", plain: "💬")
    default:
        break
    }
    if action.hasPrefix("pushed"), let push = e["push_data"] as? [String: Any] {
        let ref = push["ref"] as? String ?? ""
        let refType = push["ref_type"] as? String ?? ""
        if refType == "tag", action == "pushed new" {
            let what = project.map { "\($0) \(shorten(ref, 24))" } ?? shorten(ref, 30)
            return Activity(username: user, kind: .tag, detail: "Release \(what) 🎸", plain: "Release! 🎸")
        }
        if refType == "branch", ["main", "master"].contains(ref) {
            let commit = push["commit_title"] as? String ?? ""
            // Merge commits come with their own "merged" event.
            if commit.hasPrefix("Merge branch") || commit.hasPrefix("Merge pull request") || commit.hasPrefix("Merge remote") { return nil }
            let target = project.map { "\($0)/\(ref)" } ?? ref
            return Activity(username: user, kind: .pushMain, detail: "→ \(target): \(shorten(commit, 36))", plain: "Direkt auf \(ref)!")
        }
    }
    return nil
}

/// "refs/merge-requests/85/head" in project "agent" → "agent!85"; a branch → "agent main".
func pipelineRefName(_ ref: String, project: String) -> String {
    if ref.hasPrefix("refs/merge-requests/"), let n = ref.split(separator: "/").dropFirst(2).first { return "\(project)!\(n)" }
    return "\(project) \(ref)"
}



// MARK: - Watcher

/// Polls GitLab for the activity of a set of users, one request at a time in a round robin,
/// so a full round takes about a minute regardless of how many people are watched.
/// Main actor: its callbacks create gnome windows, which AppKit only allows on the main thread.
@MainActor
final class GitLabWatcher {
    enum State: Equatable {
        case idle
        case running
        case failed(String)
    }

    private let client: GitLabClient
    private let defaults = UserDefaults.standard
    private var users: [String] = []
    private var jobs: [Job] = []
    private var jobIndex = 0
    private var timer: Timer?
    private var inFlight = false
    private let startedAt = Date()
    private var paused = false

    /// Projects each user pushed to recently, to watch their pipelines there.
    private var activeProjects: [String: [Int: Date]] = [:]
    private var pipelineSeen: [Int: String] = [:]
    private var failedRefs: Set<String> = []
    private var projects: [Int: (path: String, web: String?)] = [:]
    private var backoffUntil = Date.distantPast
    /// Comment threads already reacted to: "user|project|title" → time.
    private var commentSeen: [String: Date] = [:]

    var onActivity: ((Activity) -> Void)?
    var onState: ((State) -> Void)?
    /// After every successful request, for the live view.
    var onPoll: (() -> Void)?
    private(set) var state: State = .idle { didSet { if state != oldValue { onState?(state) } } }

    private enum Job {
        case events(String)
        case pipelines(String, Int)
    }

    init(client: GitLabClient) {
        self.client = client
    }

    func start(users: [String]) {
        setUsers(users)
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        state = .running
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        state = .idle
    }

    func setPaused(_ p: Bool) { paused = p }

    func setUsers(_ u: [String]) {
        users = Array(Set(u)).sorted()
        rebuildJobs()
    }

    private func rebuildJobs() {
        let cutoff = Date().addingTimeInterval(-6 * 3600)
        var j: [Job] = users.map { .events($0) }
        for u in users {
            let recent = (activeProjects[u] ?? [:]).filter { $0.value > cutoff }
            activeProjects[u] = recent
            for p in recent.sorted(by: { $0.value > $1.value }).prefix(3).map(\.key) { j.append(.pipelines(u, p)) }
        }
        jobs = j
        if jobIndex >= jobs.count { jobIndex = 0 }
    }

    /// Spread the jobs so that each one runs about once a minute, but never more than one request per second.
    private var secondsPerJob: Double { max(1, 60 / Double(max(1, jobs.count))) }
    private var lastRun = Date.distantPast

    private func step() {
        guard !paused, !inFlight, !jobs.isEmpty, Date() >= backoffUntil,
              Date().timeIntervalSince(lastRun) >= secondsPerJob else { return }
        lastRun = Date()
        let job = jobs[jobIndex % jobs.count]
        jobIndex = (jobIndex + 1) % max(1, jobs.count)
        if jobIndex == 0 { rebuildJobs() }
        inFlight = true
        Task { @MainActor in
            defer { self.inFlight = false }
            do {
                switch job {
                case .events(let u): try await self.pollEvents(u)
                case .pipelines(let u, let p): try await self.pollPipelines(u, p)
                }
                if case .failed = self.state { self.state = .running }
                self.onPoll?()
            } catch GitLabError.unauthorized {
                self.state = .failed("Token not accepted any more. Connect again in Settings → GitLab.")
                self.stop()
                self.state = .failed("Token not accepted any more. Connect again in Settings → GitLab.")
            } catch GitLabError.http(let code) where code == 429 || code >= 500 {
                self.backoffUntil = Date().addingTimeInterval(120)
                self.state = .failed("GitLab is busy (HTTP \(code)), retrying in 2 minutes.")
            } catch GitLabError.http(404) {
                // User or project not visible: skip quietly.
            } catch {
                self.backoffUntil = Date().addingTimeInterval(30)
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    private func lastSeen(_ u: String) -> Int? {
        (defaults.dictionary(forKey: "gitlabLastEvent") as? [String: Int])?[u]
    }

    private func setLastSeen(_ u: String, _ id: Int) {
        var d = defaults.dictionary(forKey: "gitlabLastEvent") as? [String: Int] ?? [:]
        d[u] = id
        defaults.set(d, forKey: "gitlabLastEvent")
    }

    private func pollEvents(_ u: String) async throws {
        let since = ISO8601DateFormatter.string(from: Date().addingTimeInterval(-2 * 86400), timeZone: .current,
                                                formatOptions: [.withFullDate])
        guard let list = try await client.get("users/\(u)/events", ["per_page": "30", "after": since]) as? [[String: Any]] else { return }
        let sorted = list.compactMap { e -> (Int, [String: Any])? in (e["id"] as? Int).map { ($0, e) } }.sorted { $0.0 < $1.0 }
        // Remember which projects this person works in, for the pipeline checks.
        for (_, e) in sorted {
            if let p = e["project_id"] as? Int, let a = e["action_name"] as? String, a.hasPrefix("pushed") || e["target_type"] as? String == "MergeRequest" {
                let t = (e["created_at"] as? String).flatMap { ISO8601DateFormatter.lenient($0) } ?? Date()
                if t > Date().addingTimeInterval(-6 * 3600) {
                    activeProjects[u, default: [:]][p] = max(activeProjects[u]?[p] ?? .distantPast, t)
                }
            }
        }
        guard let newest = sorted.last?.0 else { return }
        guard let seen = lastSeen(u) else {
            // First time: start from now, no flood of old events.
            setLastSeen(u, newest)
            return
        }
        for (id, e) in sorted where id > seen {
            // After the app was closed, the stored marker is old: only what happened since this start counts.
            let created = (e["created_at"] as? String).flatMap { ISO8601DateFormatter.lenient($0) } ?? Date()
            guard created >= startedAt.addingTimeInterval(-120), isInteresting(event: e) else { continue }
            let info = try? await (e["project_id"] as? Int).asyncMap { try await self.project($0) }
            guard var a = classify(event: e, project: info?.path, projectURL: info?.web ?? nil) else { continue }
            a.at = created
            if a.kind == .comment {
                // A review is many comments on one thing: react once per half hour and thread.
                let key = "\(u)|\(e["project_id"] as? Int ?? 0)|\(e["target_title"] as? String ?? "")"
                if let t = commentSeen[key], Date().timeIntervalSince(t) < 1800 { continue }
                commentSeen[key] = Date()
            }
            onActivity?(a)
        }
        commentSeen = commentSeen.filter { Date().timeIntervalSince($0.value) < 1800 }
        setLastSeen(u, max(seen, newest))
    }

    private func pollPipelines(_ u: String, _ project: Int) async throws {
        let after = ISO8601DateFormatter().string(from: max(startedAt, Date().addingTimeInterval(-3 * 3600)))
        guard let list = try await client.get("projects/\(project)/pipelines",
                                              ["username": u, "updated_after": after, "per_page": "10"]) as? [[String: Any]] else { return }
        for p in list.reversed() {
            guard let id = p["id"] as? Int, let status = p["status"] as? String else { continue }
            // Only pipelines the person started by pushing, from an MR or by hand: a nightly schedule
            // runs as its owner, and downstream/child pipelines as whoever triggered upstream.
            guard ["push", "merge_request_event", "web", "api"].contains(p["source"] as? String ?? "") else {
                pipelineSeen[id] = status
                continue
            }
            let ref = p["ref"] as? String ?? ""
            let when = (p["updated_at"] as? String).flatMap { ISO8601DateFormatter.lenient($0) }
            let key = "\(project):\(ref)"
            defer { pipelineSeen[id] = status }
            guard pipelineSeen[id] != status else { continue }
            if status == "failed" {
                failedRefs.insert(key)
                let name = try await projectName(project)
                onActivity?(Activity(username: u, kind: .pipelineFailed,
                                     detail: "Pipeline rot 💥 \(pipelineRefName(ref, project: name))", plain: "Pipeline rot 💥",
                                     url: (p["web_url"] as? String).flatMap(URL.init(string:)), at: when))
            } else if status == "success", failedRefs.contains(key) {
                failedRefs.remove(key)
                let name = try await projectName(project)
                onActivity?(Activity(username: u, kind: .pipelineFixed,
                                     detail: "Wieder grün ✅ \(pipelineRefName(ref, project: name))", plain: "Wieder grün ✅",
                                     url: (p["web_url"] as? String).flatMap(URL.init(string:)), at: when))
            }
        }
        if pipelineSeen.count > 2000 { pipelineSeen = [:] }
    }

    private func project(_ id: Int) async throws -> (path: String, web: String?) {
        if let p = projects[id] { return p }
        let p = try await client.get("projects/\(id)") as? [String: Any]
        let info = ((p?["path"] as? String) ?? "#\(id)", p?["web_url"] as? String)
        projects[id] = info
        return info
    }

    private func projectName(_ id: Int) async throws -> String { try await project(id).path }
}

extension ISO8601DateFormatter {
    static func lenient(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

// MARK: - Finding characters on GitLab

/// Suggests GitLab usernames for characters named by first name or nickname.
/// Convention: username = first letter of the first name + last name ("Leon Tappe" → ltappe).
/// Main actor: `progress` updates the settings window.
@MainActor
enum NameMatcher {
    struct Result {
        var found: [String: String] = [:]        // skin id → username
        var ambiguous: [String: [String]] = [:]  // skin id → candidate usernames
    }

    private static let nicknames: [String: [String]] = [
        "benny": ["benjamin", "benedikt", "bennet", "bennett", "benno"],
        "ben": ["benjamin", "benedikt"],
        "dave": ["david"], "davy": ["david"],
        "maxi": ["maximilian", "max"], "max": ["maximilian", "max"],
        "alex": ["alexander", "alexandra"], "chris": ["christian", "christoph", "christopher", "christina"],
        "flo": ["florian"], "basti": ["sebastian"], "seb": ["sebastian"], "tobi": ["tobias"],
        "jo": ["johannes", "jonas", "jonathan"], "johnny": ["johannes", "jonathan"],
        "micha": ["michael"], "mike": ["michael"], "nico": ["nicolas", "nikolas", "niklas"],
        "steffi": ["stefanie", "stephanie"], "kathi": ["katharina"], "andi": ["andreas"],
        "matze": ["matthias"], "timo": ["timo"], "fabi": ["fabian"], "lenny": ["leonard"],
    ]

    static func normalize(_ s: String) -> String {
        let lower = s.lowercased()
            .replacingOccurrences(of: "ä", with: "ae").replacingOccurrences(of: "ö", with: "oe")
            .replacingOccurrences(of: "ü", with: "ue").replacingOccurrences(of: "ß", with: "ss")
        let folded = lower.folding(options: .diacriticInsensitive, locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.lowercaseLetters.contains($0) && $0.isASCII })
    }

    private struct Candidate: Hashable {
        let username: String
        let name: String
    }

    /// Looks up every skin in `skins` without a mapping yet.
    static func match(_ skins: [Skin], client: GitLabClient, known: [String: String],
                      progress: @escaping (String) -> Void) async -> Result {
        var result = Result()
        var candidates: [String: [Candidate]] = [:]
        for s in skins where known[s.id] == nil {
            progress("Looking up \(s.displayName)…")
            let key = normalize(s.name)
            var terms = [key] + (nicknames[key] ?? [])
            // Surname nicknames like "hermsi" for Hermsmeier.
            for suffix in ["si", "i", "y", "e"] where key.hasSuffix(suffix) && key.count - suffix.count >= 4 {
                terms.append(String(key.dropLast(suffix.count)))
            }
            var found: Set<Candidate> = []
            for t in Set(terms) {
                guard let list = try? await client.get("users", ["search": t, "active": "true", "per_page": "50"]) as? [[String: Any]] else { continue }
                for u in list {
                    guard let user = u["username"] as? String, let name = u["name"] as? String,
                          !(u["bot"] as? Bool ?? false), !user.contains("_bot") else { continue }
                    let parts = name.split(separator: " ").map { normalize(String($0)) }
                    guard let first = parts.first, let last = parts.last, !first.isEmpty else { continue }
                    let nameMatches = terms.contains { first == $0 || (first.hasPrefix($0) && $0.count >= 3) }
                        || (parts.count > 1 && terms.contains { last.hasPrefix($0) && $0.count >= 4 })
                    let conventional = user.lowercased() == String(first.prefix(1)) + last
                        || user.lowercased().hasPrefix(String(first.prefix(1)) + last)
                    if nameMatches && conventional { found.insert(Candidate(username: user, name: name)) }
                }
            }
            // Exact first name beats a longer form (Jona over Jonas).
            let exact = found.filter { normalize(String($0.name.split(separator: " ").first ?? "")) == key }
            let pool = exact.isEmpty ? Array(found) : Array(exact)
            if pool.count == 1 { result.found[s.id] = pool[0].username } else if !pool.isEmpty { candidates[s.id] = pool }
        }
        guard !candidates.isEmpty else { return result }

        // Several people with that name: pick the one who works in the same projects as the others.
        progress("Comparing projects…")
        let team = Array(known.values) + Array(result.found.values)
        var teamProjects: [Int: Int] = [:]
        for u in team.prefix(20) {
            for p in await recentProjects(u, client: client) { teamProjects[p, default: 0] += 1 }
        }
        for (id, cands) in candidates {
            var scores: [(String, Int)] = []
            for c in cands.prefix(8) {
                let ps = await recentProjects(c.username, client: client)
                scores.append((c.username, ps.reduce(0) { $0 + (teamProjects[$1] ?? 0) }))
            }
            scores.sort { $0.1 > $1.1 }
            // Only a clear lead counts; otherwise the user picks (a near tie guesses wrong too often).
            if let top = scores.first, top.1 >= 4, top.1 >= 3 * (scores.dropFirst().first?.1 ?? 0) {
                result.found[id] = top.0
            } else {
                result.ambiguous[id] = scores.map(\.0)
            }
        }
        return result
    }

    private static func recentProjects(_ user: String, client: GitLabClient) async -> Set<Int> {
        let since = ISO8601DateFormatter.string(from: Date().addingTimeInterval(-180 * 86400), timeZone: .current,
                                                formatOptions: [.withFullDate])
        guard let list = try? await client.get("users/\(user)/events", ["per_page": "100", "after": since]) as? [[String: Any]] else { return [] }
        return Set(list.compactMap { $0["project_id"] as? Int })
    }
}

/// One GitLab activity as shown in the live view of the settings.
struct GitLabLogEntry {
    let id: Int
    let time: Date
    let username: String
    let skinID: String?
    let kind: ActivityKind
    let text: String
    var status: String
    let url: URL?
}


extension Optional {
    func asyncMap<T>(_ f: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let v = self else { return nil }
        return try await f(v)
    }
}
