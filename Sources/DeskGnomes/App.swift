import AppKit
import ServiceManagement

@main
enum Main {
    @MainActor
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || args.contains("-h") {
            print("""
            usage: DeskGnomes [--pack DIR]... [--count N] [--extra ACTION]
                   DeskGnomes --install-pack DIR_OR_ZIP

              --pack DIR      also load the pack in DIR (repeatable), on top of
                              ~/.config/desk-gnomes/packs/*
              --count N       show N characters at once (saved as a setting)
              --extra ACTION  every gnome plays ACTION once it has landed
            """)
            return
        }
        if let i = args.firstIndex(of: "--install-pack"), i + 1 < args.count {
            do {
                let name = try PackLoader.install(from: URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath))
                print("installed pack \(name) into \(PackLoader.packsDir.appendingPathComponent(name).path)")
                exit(0)
            } catch {
                FileHandle.standardError.write("error: \(error.localizedDescription)\n".data(using: .utf8)!)
                exit(1)
            }
        }
        if args.contains("--gitlab-dry-run") {
            // Classify the recent events of every linked person and print what their gnome would do.
            let d = UserDefaults.standard
            let host = d.string(forKey: "gitlabHost") ?? "gitlab.mittwald.it"
            guard let token = ProcessInfo.processInfo.environment["DESK_GNOMES_TOKEN"] ?? TokenStore.load(host: host) else {
                print("no token: set DESK_GNOMES_TOKEN or connect in the app"); exit(1)
            }
            let users = Array((d.dictionary(forKey: "gitlabMap") as? [String: String] ?? [:]).values).sorted()
            let client = GitLabClient(host: host, token: token)
            Task {
                for u in users where !u.isEmpty {
                    do {
                        let list = try await client.get("users/\(u)/events", ["per_page": "30"]) as? [[String: Any]] ?? []
                        var infos: [Int: [String: Any]] = [:]
                        var acts: [Activity] = []
                        for e in list where isInteresting(event: e) {
                            var info: [String: Any]?
                            if let pid = e["project_id"] as? Int {
                                if infos[pid] == nil { infos[pid] = (try? await client.get("projects/\(pid)")) as? [String: Any] }
                                info = infos[pid]
                            }
                            if let a = classify(event: e, project: info?["path"] as? String, projectURL: info?["web_url"] as? String) {
                                acts.append(a)
                            }
                        }
                        print("\(u): \(list.count) events, \(acts.count) reactions")
                        for a in acts.prefix(4) {
                            print("   \(a.kind.rawValue) → \(a.kind.actions.first ?? "") “\(a.detail)” \(a.url?.absoluteString ?? "-")")
                        }
                    } catch { print("\(u): \(error.localizedDescription)") }
                }
                exit(0)
            }
            RunLoop.main.run()
        }
        // One instance only: hand over to the running one (it opens its settings window).
        if let bid = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
               .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            other.activate()
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate(args: args)
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, GnomeHost, SettingsModel {
    static let releasesURL = URL(string: "https://gitlab.mittwald.it/ltappe/desk-gnomes-mac/-/releases")!

    private let world = World()
    private(set) var skins: [Skin] = []
    private var loadErrors: [String] = []
    private var gnomes: [Gnome] = []
    private var balls: [Ball] = []
    private var timer: Timer?
    private var last = CACurrentMediaTime()
    private var tickCount = 0
    private var nextRotation = 0.0
    private var nextMeetCheck = 0.0
    private var statusItem: NSStatusItem!
    private var settings: SettingsWindowController?
    private let defaults = UserDefaults.standard
    private let debug = ProcessInfo.processInfo.environment["DESK_GNOMES_DEBUG"] != nil
    private var lastDebug = 0.0

    private var watcher: GitLabWatcher?
    private(set) var gitlabState = "Not connected"
    /// Reactions waiting for their gnome to land: skin id → (activity, give up after).
    private var pendingReactions: [String: (Activity, Double, Int)] = [:]
    /// What came in from GitLab and what became of it, newest first, for the live view.
    private(set) var gitlabLog: [GitLabLogEntry] = []
    private(set) var gitlabLastPoll: Date?
    private var logSeq = 0
    /// Log entries of "Try It" reactions: they skip the gap between reactions.
    private var demoEntries: Set<Int> = []
    private var lastReaction: [String: Double] = [:]
    private var lastAnyReaction = 0.0
    private(set) var gitlabCandidates: [String: [String]] = [:]
    private var demoAtStart = false

    private var extraPackDirs: [URL] = []
    private var startExtra: String?
    private var startExtraPending = false
    private var hidden = false

    init(args: [String]) {
        super.init()
        var it = args.makeIterator()
        while let a = it.next() {
            switch a {
            case "--pack": if let v = it.next() { extraPackDirs.append(URL(fileURLWithPath: (v as NSString).expandingTildeInPath)) }
            case "--count": if let v = it.next(), let n = Int(v) { onScreen = n }
            case "--extra": startExtra = it.next()
            case "--gitlab-demo": demoAtStart = true
            default: break
            }
        }
        Overlay.hideFromCapture = hideFromCapture
    }

    // MARK: Settings (persisted)

    /// The cast: characters that take turns on the desktop.
    var activeIDs: [String] {
        get { defaults.stringArray(forKey: "active") ?? [] }
        set { defaults.set(newValue, forKey: "active"); castChanged() }
    }

    /// How many characters are on the desktop at the same time.
    var onScreen: Int {
        get { max(1, defaults.object(forKey: "onScreen") as? Int ?? 5) }
        set { defaults.set(max(1, newValue), forKey: "onScreen"); syncGnomes() }
    }

    /// Minutes between two swaps when the cast is bigger than the stage; 0 = never.
    var rotateMinutes: Double {
        get { defaults.object(forKey: "rotateMinutes") as? Double ?? 10 }
        set { defaults.set(newValue, forKey: "rotateMinutes"); scheduleRotation() }
    }

    var sizeFactor: CGFloat {
        get { CGFloat(defaults.object(forKey: "size") as? Double ?? 1) }
        set { defaults.set(Double(newValue), forKey: "size"); syncGnomes(rebuild: true) }
    }

    /// 0 silent, 1 rarely, 2 normal, 3 chatty.
    var chattiness: Int {
        get { defaults.object(forKey: "chattiness") as? Int ?? 2 }
        set { defaults.set(newValue, forKey: "chattiness") }
    }

    /// 0 calm, 1 normal, 2 hyper.
    var livelinessLevel: Int {
        get { defaults.object(forKey: "liveliness") as? Int ?? 1 }
        set { defaults.set(newValue, forKey: "liveliness") }
    }

    /// 0 moon, 1 earth, 2 jupiter.
    var gravityLevel: Int {
        get { defaults.object(forKey: "gravity") as? Int ?? 1 }
        set { defaults.set(newValue, forKey: "gravity") }
    }

    var greetings: Bool {
        get { defaults.object(forKey: "greetings") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "greetings") }
    }

    var fridayBeer: Bool {
        get { defaults.object(forKey: "fridayBeer") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "fridayBeer") }
    }

    var clickThrough: Bool {
        get { defaults.bool(forKey: "clickThrough") }
        set {
            defaults.set(newValue, forKey: "clickThrough")
            gnomes.forEach { $0.panel.ignoresMouseEvents = newValue }
        }
    }

    var hideFromCapture: Bool {
        get { defaults.object(forKey: "hideFromCapture") as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: "hideFromCapture")
            Overlay.hideFromCapture = newValue
            gnomes.forEach { $0.applyCaptureSetting() }
        }
    }

    var sayingsEnabled: Bool {
        get { chattiness > 0 }
        set { chattiness = newValue ? max(chattiness, 2) : 0 }
    }

    // MARK: GitLab settings

    var gitlabHost: String {
        get { defaults.string(forKey: "gitlabHost") ?? "gitlab.mittwald.it" }
        set {
            let h = newValue.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard h != gitlabHost, !h.isEmpty else { return }
            defaults.set(h, forKey: "gitlabHost")
            tokenCache = nil
            gitlabMe = gitlabToken == nil ? nil : gitlabMe
            restartGitLab()
        }
    }

    /// Username of the connected account, nil when not connected.
    private(set) var gitlabMe: String? {
        get { defaults.string(forKey: "gitlabMe") }
        set { defaults.set(newValue, forKey: "gitlabMe") }
    }

    var gitlabConnected: Bool { gitlabMe != nil && gitlabToken != nil }

    /// Keychain token, read once per host (each read of another build's item can prompt);
    /// DESK_GNOMES_TOKEN overrides it for development runs.
    private var tokenCache: (host: String, token: String?)?
    private var gitlabToken: String? {
        if let env = ProcessInfo.processInfo.environment["DESK_GNOMES_TOKEN"] { return env }
        if let c = tokenCache, c.host == gitlabHost { return c.token }
        let t = TokenStore.load(host: gitlabHost)
        tokenCache = (gitlabHost, t)
        return t
    }

    var gitlabEnabled: Bool {
        get { defaults.bool(forKey: "gitlabEnabled") }
        set { defaults.set(newValue, forKey: "gitlabEnabled"); restartGitLab() }
    }

    /// 0: only my own activity, 1: everyone in the cast.
    var gitlabScope: Int {
        get { defaults.object(forKey: "gitlabScope") as? Int ?? 1 }
        set { defaults.set(newValue, forKey: "gitlabScope"); restartGitLab() }
    }

    var bubbleLinks: Bool {
        get { defaults.object(forKey: "bubbleLinks") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "bubbleLinks") }
    }

    var gitlabTitles: Bool {
        get { defaults.object(forKey: "gitlabTitles") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "gitlabTitles") }
    }

    func gitlabKindEnabled(_ k: ActivityKind) -> Bool {
        !(defaults.stringArray(forKey: "gitlabOff") ?? []).contains(k.rawValue)
    }

    func setGitLabKind(_ k: ActivityKind, _ on: Bool) {
        var off = Set(defaults.stringArray(forKey: "gitlabOff") ?? [])
        if on { off.remove(k.rawValue) } else { off.insert(k.rawValue) }
        defaults.set(Array(off).sorted(), forKey: "gitlabOff")
    }

    /// Mapping set in the app; an empty string unlinks a character the pack links.
    private var gitlabOverrides: [String: String] {
        get { defaults.dictionary(forKey: "gitlabMap") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "gitlabMap") }
    }

    func gitlabUser(for skin: Skin) -> String? {
        if let o = gitlabOverrides[skin.id] { return o.isEmpty ? nil : o }
        return skin.gitlabUser
    }

    func gitlabUserSource(for skin: Skin) -> String? { skin.gitlabUser }

    func setGitLabUser(_ user: String?, for skinID: String) {
        var m = gitlabOverrides
        let u = (user ?? "").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "@", with: "")
        if let s = skins.first(where: { $0.id == skinID }), (s.gitlabUser ?? "") == u {
            m.removeValue(forKey: skinID)
        } else {
            m[skinID] = u
        }
        gitlabOverrides = m
        gitlabCandidates.removeValue(forKey: skinID)
        watcher?.setUsers(watchedUsers())
    }

    // MARK: GnomeHost

    var sayingInterval: ClosedRange<Double>? {
        switch chattiness {
        case 0: return nil
        case 1: return 180...480
        case 3: return 15...50
        default: return 45...180
        }
    }

    var liveliness: Double { [0.5, 1, 2][min(2, max(0, livelinessLevel))] }

    var gravity: CGFloat { [0.3, 1, 2.2][min(2, max(0, gravityLevel))] }

    func weight(of extra: Extra) -> Double {
        if fridayBeer, extra.name == "beer", Self.isBeerOClock() { return max(extra.weight, 1) * 6 }
        return extra.weight
    }

    func spawnBall(_ ball: Ball) {
        ball.panel.sharingType = Overlay.hideFromCapture ? .none : .readOnly
        balls.append(ball)
    }

    /// Friday from 15:00, local time.
    static func isBeerOClock(_ date: Date = Date()) -> Bool {
        let c = Calendar.current.dateComponents([.weekday, .hour], from: date)
        return c.weekday == 6 && (c.hour ?? 0) >= 15
    }

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = statusItem.button {
            b.image = NSImage(systemSymbolName: "figure.wave", accessibilityDescription: "Desk Gnomes")
            b.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        installEditMenu()
        world.refresh()
        reloadPacks()
        startExtraPending = startExtra != nil
        scheduleRotation()
        restartGitLab()
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.watcher?.setPaused(true) }
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.watcher?.setPaused(self.hidden)
            }
        }
        if demoAtStart { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.gitlabDemo() } }

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.world.refresh() }
        }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        if let snap = ProcessInfo.processInfo.environment["DESK_GNOMES_SNAPSHOT"] {
            // Development aid: render the settings window into a PNG (no screen-recording permission needed).
            showSettings()
            if let page = ProcessInfo.processInfo.environment["DESK_GNOMES_SNAPSHOT_PAGE"], let i = Int(page) { settings?.selectPage(i) }
            let delay = Double(ProcessInfo.processInfo.environment["DESK_GNOMES_SNAPSHOT_DELAY"] ?? "") ?? 1
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                self.settings?.refreshLive()
                guard let v = self.settings?.window?.contentView,
                      let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: snap))
            }
            return
        }
        DispatchQueue.main.async { self.firstRun() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    private func firstRun() {
        let path = Bundle.main.bundlePath
        if path.contains("/AppTranslocation/") || path.hasPrefix(NSHomeDirectory() + "/Downloads") {
            alert("Move Desk Gnomes to Applications",
                  "Desk Gnomes is running from your Downloads. Drag it into the Applications folder and open it from there, otherwise “Open at login” and updates won't work properly.")
        }
        if skins.isEmpty {
            showNoPacksHelp()
        } else if !defaults.bool(forKey: "welcomed") {
            defaults.set(true, forKey: "welcomed")
            showSettings()
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(0.1, now - last)
        last = now
        guard !hidden else { return }
        tickCount += 1
        // 0.5 ms per query: 15 times a second keeps gnomes on moving windows without lag.
        if tickCount % 2 == 0 { world.refresh() }
        for g in gnomes { g.tick(dt) }
        if gnomes.contains(where: \.isGone) {
            gnomes.removeAll(where: \.isGone)
            syncGnomes()
        }
        balls.removeAll { !$0.tick(CGFloat(dt), world: world, gravity: gravity) }

        if nextRotation > 0, now >= nextRotation {
            rotate()
            scheduleRotation()
        }
        if !pendingReactions.isEmpty { processReactions(now) }
        if greetings, now >= nextMeetCheck {
            nextMeetCheck = now + 1
            checkMeetings()
        }
        if startExtraPending, let name = startExtra, gnomes.allSatisfy({ $0.mode != .fall }) {
            startExtraPending = false
            for g in gnomes { g.playAction(name) }
        }
        if debug, now - lastDebug > 2 {
            lastDebug = now
            print("segments=\(world.segments.count) " + gnomes.map(\.debugDescription).joined(separator: " | "))
            fflush(stdout)
        }
    }

    // MARK: Cast and stage

    private var stage: [Gnome] { gnomes.filter { !$0.isLeaving } }

    func reloadPacks() {
        let r = PackLoader.loadAll(extra: extraPackDirs)
        skins = r.skins
        loadErrors = r.errors
        for e in r.errors { NSLog("desk-gnomes: %@", e) }
        // First start: everyone is in the cast. Later the stored cast is kept as is, including
        // characters of packs that are missing right now, so they come back with their pack.
        if defaults.stringArray(forKey: "active") == nil, !skins.isEmpty {
            defaults.set(skins.map(\.id), forKey: "active")
        }
        syncGnomes(rebuild: true)
        settings?.refresh()
    }

    private func castChanged() {
        watcher?.setUsers(watchedUsers())
        syncGnomes()
        settings?.refresh()
    }

    /// Bring the stage in line with cast and onScreen: drop gnomes no longer cast, fill up or thin out.
    private func syncGnomes(rebuild: Bool = false) {
        if rebuild {
            gnomes.forEach { $0.close() }
            gnomes = []
        }
        let cast = Set(activeIDs).intersection(skins.map(\.id))
        for g in stage where !cast.contains(g.skin.id) { hidden ? g.close() : g.leave() }
        gnomes.removeAll(where: \.isGone)
        var current = stage
        let target = min(onScreen, cast.count)
        while current.count > target, let g = current.last {
            hidden ? g.close() : g.leave()
            current.removeLast()
        }
        let busy = Set(gnomes.map(\.skin.id))
        let waiting = skins.filter { cast.contains($0.id) && !busy.contains($0.id) }.shuffled()
        for s in waiting.prefix(max(0, target - current.count)) {
            gnomes.append(spawn(s))
        }
        settings?.refresh()
    }

    /// Bring a specific character on stage now, sending someone else off if the stage is full.
    private func bringOn(_ id: String) {
        guard !stage.contains(where: { $0.skin.id == id }), let s = skins.first(where: { $0.id == id }) else { return }
        if stage.count >= onScreen, let out = stage.filter({ $0.isAvailable }).randomElement() ?? stage.randomElement() {
            out.leave()
        }
        gnomes.append(spawn(s))
        settings?.refresh()
    }

    private func scheduleRotation() {
        nextRotation = rotateMinutes > 0 ? CACurrentMediaTime() + rotateMinutes * 60 : 0
    }

    /// One gnome leaves, someone from the cast who is waiting comes in.
    private func rotate() {
        let busy = Set(gnomes.map(\.skin.id))
        let cast = Set(activeIDs)
        guard let next = skins.filter({ cast.contains($0.id) && !busy.contains($0.id) }).randomElement() else { return }
        guard let out = stage.filter({ $0.isAvailable }).randomElement() else { return }
        out.leave()
        gnomes.append(spawn(next))
        settings?.refresh()
    }

    private func spawn(_ skin: Skin) -> Gnome {
        let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let h = CGFloat(skin.frameH) * skin.scale * sizeFactor
        let margin = min(40, vf.width / 2 - 1)
        let p = CGPoint(x: CGFloat.random(in: (vf.minX + margin)...(vf.maxX - margin)), y: vf.maxY - h)
        let g = Gnome(skin: skin, world: world, host: self, at: p, sizeFactor: sizeFactor)
        g.panel.ignoresMouseEvents = clickThrough
        if hidden { g.setVisible(false) }
        return g
    }

    /// Two gnomes standing close together on the same surface sometimes wave at each other.
    private func checkMeetings() {
        let free = stage.filter { $0.isAvailable && $0.standsOn != nil }
        for (i, a) in free.enumerated() {
            for b in free[(i + 1)...] where a.standsOn == b.standsOn && abs(a.feet.x - b.feet.x) < 50 {
                guard Double.random(in: 0..<1) < 0.12 else { continue }
                let talk = sayingInterval != nil
                a.greet(towards: b.feet.x, talk: talk && !a.skin.sayings.isEmpty)
                b.greet(towards: a.feet.x, talk: false)
                return
            }
        }
    }

    // MARK: GitLab

    /// Without a main menu, ⌘C/⌘V/⌘A do nothing in text fields (needed to paste the token).
    private func installEditMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Desk Gnomes", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let winItem = NSMenuItem()
        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = win
        main.addItem(winItem)
        NSApp.mainMenu = main
    }

    /// GitLab usernames to watch: the linked people of the cast, or only me.
    private func watchedUsers() -> [String] {
        let cast = Set(activeIDs)
        let users = skins.filter { cast.contains($0.id) }.compactMap { gitlabUser(for: $0) }
        if gitlabScope == 0 { return users.filter { $0.lowercased() == gitlabMe?.lowercased() } }
        return users
    }

    func restartGitLab() {
        watcher?.stop()
        watcher = nil
        if gitlabMe == nil, let token = ProcessInfo.processInfo.environment["DESK_GNOMES_TOKEN"] {
            Task { @MainActor in
                if let me = try? await GitLabClient(host: self.gitlabHost, token: token).currentUser() {
                    self.gitlabMe = me
                    self.restartGitLab()
                }
            }
            return
        }
        guard gitlabEnabled, let me = gitlabMe, let token = gitlabToken else {
            gitlabState = gitlabConnected ? "Connected as \(gitlabMe ?? "?"), reactions off" : "Not connected"
            settings?.refresh()
            return
        }
        let w = GitLabWatcher(client: GitLabClient(host: gitlabHost, token: token))
        w.onActivity = { [weak self] a in self?.react(to: a) }
        w.onPoll = { [weak self] in
            self?.gitlabLastPoll = Date()
            self?.settings?.refreshLive()
        }
        w.onState = { [weak self] s in
            guard let self else { return }
            switch s {
            case .running: self.gitlabState = "Connected as \(me), watching \(self.watchedUsers().count) people"
            case .idle: self.gitlabState = "Connected as \(me)"
            case .failed(let msg): self.gitlabState = msg
            }
            self.settings?.refresh()
        }
        let users = watchedUsers()
        w.start(users: users)
        w.setPaused(hidden)
        watcher = w
        gitlabState = "Connected as \(me), watching \(users.count) people"
        settings?.refresh()
    }

    /// A GitLab activity arrived: bring the person's gnome out if needed and let it react.
    private func react(to a: Activity, force: Bool = false) {
        guard let skin = skins.first(where: { gitlabUser(for: $0)?.lowercased() == a.username.lowercased() }) else {
            _ = log(a, skinID: nil, "no character linked")
            return
        }
        deliver(a, to: skin.id, force: force)
    }

    private func log(_ a: Activity, skinID: String?, _ status: String) -> Int {
        logSeq += 1
        gitlabLog.insert(GitLabLogEntry(id: logSeq, time: Date(), username: a.username, skinID: skinID,
                                        kind: a.kind, text: a.detail, status: status, url: a.url), at: 0)
        if gitlabLog.count > 20 { gitlabLog.removeLast(gitlabLog.count - 20) }
        settings?.refreshLive()
        return logSeq
    }

    private func setLogStatus(_ id: Int, _ status: String) {
        guard let i = gitlabLog.firstIndex(where: { $0.id == id }) else { return }
        gitlabLog[i].status = status
        settings?.refreshLive()
    }

    private func deliver(_ a: Activity, to id: String, force: Bool = false) {
        if debug { print("gitlab: \(a.kind.rawValue) \(a.username) → \(id) “\(a.detail)”"); fflush(stdout) }
        guard let skin = skins.first(where: { $0.id == id }) else { return }
        if !force && !gitlabKindEnabled(a.kind) { _ = log(a, skinID: id, "switched off"); return }
        if hidden { _ = log(a, skinID: id, "paused"); return }
        let now = CACurrentMediaTime()
        // A burst keeps only its most important event; it waits for the person's cooldown.
        if !force, let p = pendingReactions[skin.id], p.0.kind.priority > a.kind.priority {
            _ = log(a, skinID: id, "skipped, \(p.0.kind.title.lowercased()) is queued")
            return
        }
        if let old = pendingReactions[skin.id] { setLogStatus(old.2, "replaced by \(a.kind.title.lowercased())") }
        let entry = log(a, skinID: id, force ? "demo, queued" : "queued")
        if force { demoEntries.insert(entry) }
        pendingReactions[skin.id] = (a, now + 300, entry)
        if force { lastReaction.removeValue(forKey: skin.id) }
        if !stage.contains(where: { $0.skin.id == skin.id }) { bringOn(skin.id) }
    }

    private func processReactions(_ now: Double) {
        // One reaction at a time, at least 15 s apart (demo: 2 s), most important first.
        guard now - lastAnyReaction >= 2 else { return }
        for (id, (_, deadline, entry)) in pendingReactions where now > deadline {
            pendingReactions.removeValue(forKey: id)
            setLogStatus(entry, "expired, gnome was busy")
        }
        for (id, (a, _, entry)) in pendingReactions.sorted(by: { $0.value.0.kind.priority > $1.value.0.kind.priority }) {
            // Per person: big things (merge, release, red pipeline) after 1 minute, the rest after 3.
            let demo = demoEntries.contains(entry)
            if !demo && now - lastAnyReaction < 15 { continue }
            let cooldown: Double = a.kind.priority >= 8 ? 60 : 180
            if !demo, let last = lastReaction[id], now - last < cooldown { continue }
            guard let g = stage.first(where: { $0.skin.id == id }), g.isGrounded, g.mode != .land else { continue }
            pendingReactions.removeValue(forKey: id)
            lastReaction[id] = now
            lastAnyReaction = now
            let action = a.kind.actions.first(where: { g.skin.extras[$0] != nil }) ?? (g.skin.extras["wave"] != nil ? "wave" : nil)
            if let action { g.playAction(action) }
            g.say(gitlabTitles ? a.detail : a.plain, url: a.url)
            setLogStatus(entry, (demo ? "demo, " : "") + (action.map { "played \($0)" } ?? "said it"))
            demoEntries.remove(entry)
            if debug { print("gitlab: \(g.skin.name) reacts to \(a.kind.rawValue)"); fflush(stdout) }
            return
        }
    }

    func connectGitLab() {
        let host = gitlabHost
        NSApp.activate(ignoringOtherApps: true)
        while true {
            let a = NSAlert()
            a.messageText = "Connect to \(host)"
            a.informativeText = """
            Desk Gnomes needs a personal access token with the scope read_api. \
            “Create Token…” opens GitLab with everything filled in: set an expiry date, click “Create token”, \
            copy it and paste it here. It is stored in your Keychain and only used to read activity.
            """
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
            field.placeholderString = "glpat-…"
            a.accessoryView = field
            a.addButton(withTitle: "Connect")
            a.addButton(withTitle: "Create Token…")
            a.addButton(withTitle: "Cancel")
            a.window.initialFirstResponder = field
            let r = a.runModal()
            if r == .alertSecondButtonReturn {
                if let u = GitLabClient.tokenPage(host: host) { NSWorkspace.shared.open(u) }
                continue
            }
            guard r == .alertFirstButtonReturn else { return }
            let token = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            gitlabState = "Checking token…"
            settings?.refresh()
            Task { @MainActor in
                do {
                    let me = try await GitLabClient(host: host, token: token).currentUser()
                    TokenStore.save(token, host: host)
                    self.tokenCache = (host, token)
                    self.gitlabMe = me
                    self.defaults.set(true, forKey: "gitlabEnabled")
                    self.restartGitLab()
                    if !self.skins.contains(where: { self.gitlabUser(for: $0) != nil }) {
                        self.findOnGitLab { _ in }
                    }
                } catch {
                    self.gitlabState = "Not connected"
                    self.settings?.refresh()
                    self.alert("Could not connect", error.localizedDescription)
                }
            }
            return
        }
    }

    func disconnectGitLab() {
        TokenStore.delete(host: gitlabHost)
        tokenCache = (gitlabHost, nil)
        gitlabMe = nil
        defaults.set(false, forKey: "gitlabEnabled")
        restartGitLab()
    }

    /// Fill in GitLab usernames for characters that have none yet.
    func findOnGitLab(progress: @escaping (String) -> Void) {
        guard let token = gitlabToken else { progress("Connect first."); return }
        let client = GitLabClient(host: gitlabHost, token: token)
        var known: [String: String] = [:]
        for s in skins { if let u = gitlabUser(for: s) { known[s.id] = u } }
        let todo = skins.filter { known[$0.id] == nil && gitlabOverrides[$0.id] == nil }
        if todo.isEmpty {
            progress(skins.isEmpty ? "No characters installed." : "Everyone is linked already. Clear a field to look that person up again.")
            return
        }
        Task { @MainActor in
            let r = await NameMatcher.match(todo, client: client, known: known, progress: progress)
            var m = self.gitlabOverrides
            for (id, u) in r.found { m[id] = u }
            self.gitlabOverrides = m
            self.gitlabCandidates = r.ambiguous
            self.watcher?.setUsers(self.watchedUsers())
            let open = todo.count - r.found.count
            progress("Linked \(r.found.count) of \(todo.count)." + (open > 0 ? " \(open) need a username from you." : ""))
            self.settings?.refresh()
        }
    }

    /// Plays a few made-up activities so people can see what GitLab reactions look like.
    @objc func gitlabDemo() {
        let linked = skins.filter { activeIDs.contains($0.id) }
        guard !linked.isEmpty else { return }
        // Made up, but the links go to this app's own project so clicking a bubble can be tried.
        let repo = Self.releasesURL.deletingLastPathComponent().deletingLastPathComponent()
        let samples: [(ActivityKind, String, URL)] = [
            (.merged, "desk-gnomes-mac!42 gemergt 🍺 Demo-Feature", repo.appendingPathComponent("-/merge_requests")),
            (.pipelineFailed, "Pipeline rot 💥 desk-gnomes-mac main", repo.appendingPathComponent("-/pipelines")),
            (.approved, "LGTM 👍 desk-gnomes-mac!42", repo.appendingPathComponent("-/merge_requests")),
            (.tag, "Release desk-gnomes-mac v1.0.0 🎸", Self.releasesURL),
            (.pipelineFixed, "Wieder grün ✅ desk-gnomes-mac main", repo.appendingPathComponent("-/pipelines")),
        ]
        for (i, (kind, text, url)) in samples.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 3) {
                guard let s = linked.randomElement() else { return }
                self.deliver(Activity(username: "", kind: kind, detail: text, plain: text, url: url), to: s.id, force: true)
            }
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        menu.addItem(.separator())

        if skins.isEmpty {
            menu.addItem(item("Install Character Pack…", #selector(installPackAction)))
        } else {
            let chars = NSMenuItem(title: "Bring On Stage", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let onStage = Set(stage.map(\.skin.id))
            let multiPack = Set(skins.map(\.pack)).count > 1
            for s in skins {
                let i = item(multiPack ? "\(s.displayName) (\(s.pack))" : s.displayName, #selector(bringOnAction(_:)))
                i.representedObject = s.id
                i.state = onStage.contains(s.id) ? .on : .off
                i.image = s.icon(size: 18)
                sub.addItem(i)
            }
            chars.submenu = sub
            menu.addItem(chars)
            let swap = item("Swap Someone Now", #selector(swapNow))
            swap.isEnabled = activeIDs.count > stage.count
            menu.addItem(swap)

            let names = Set(stage.flatMap { $0.skin.extras.keys }).sorted()
            if !names.isEmpty {
                let act = NSMenuItem(title: "Everybody…", action: nil, keyEquivalent: "")
                let asub = NSMenu()
                for n in names {
                    let i = item(n.capitalized, #selector(playAction(_:)))
                    i.representedObject = n
                    asub.addItem(i)
                }
                act.submenu = asub
                menu.addItem(act)
            }
            if stage.contains(where: { !$0.skin.sayings.isEmpty }) {
                menu.addItem(item("Say Something", #selector(saySomething)))
            }
            if !loadErrors.isEmpty {
                menu.addItem(item("Pack Errors (\(loadErrors.count))…", #selector(showErrors)))
            }
        }
        if gitlabConnected {
            let gl = item("GitLab Reactions", #selector(toggleGitLab))
            gl.state = gitlabEnabled ? .on : .off
            gl.toolTip = gitlabState
            menu.addItem(gl)
        }
        menu.addItem(.separator())
        let ct = item("Click Through Gnomes", #selector(toggleClickThrough))
        ct.state = clickThrough ? .on : .off
        menu.addItem(ct)
        let hide = item("Pause and Hide", #selector(toggleHidden), key: "h")
        hide.state = hidden ? .on : .off
        menu.addItem(hide)
        menu.addItem(.separator())
        menu.addItem(item("About Desk Gnomes", #selector(about)))
        menu.addItem(item("Quit Desk Gnomes", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func openSettings() { showSettings() }

    private func showSettings() {
        if settings == nil { settings = SettingsWindowController(model: self) }
        settings?.show()
    }

    var onStageIDs: Set<String> { Set(stage.map(\.skin.id)) }

    @objc private func bringOnAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        if let g = stage.first(where: { $0.skin.id == id }) {
            g.leave()
            return
        }
        if !activeIDs.contains(id) { defaults.set(activeIDs + [id], forKey: "active") }
        bringOn(id)
    }

    @objc private func swapNow() { rotate(); scheduleRotation() }

    @objc private func playAction(_ sender: NSMenuItem) {
        guard let n = sender.representedObject as? String else { return }
        stage.forEach { $0.playAction(n) }
    }

    @objc private func saySomething() {
        stage.filter { !$0.skin.sayings.isEmpty && $0.isGrounded }.randomElement()?.say()
    }

    @objc private func toggleGitLab() { gitlabEnabled.toggle(); settings?.refresh() }

    @objc private func toggleClickThrough() { clickThrough.toggle(); settings?.refresh() }

    @objc private func toggleHidden() {
        hidden.toggle()
        watcher?.setPaused(hidden)
        if hidden {
            for (_, (_, _, entry)) in pendingReactions { setLogStatus(entry, "dropped, gnomes hidden") }
            pendingReactions = [:]
        }
        gnomes.forEach { $0.setVisible(!hidden) }
        if hidden {
            balls.forEach { $0.close() }
            balls = []
        }
    }

    @objc private func installPackAction() { installPack() }

    func installPack() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose a character pack"
        panel.message = "Choose the pack you downloaded: the .zip file, or the folder if your browser unpacked it."
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip, .folder]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let name = try PackLoader.install(from: url)
            reloadPacks()
            let newIDs = skins.filter { $0.pack == name }.map(\.id)
            let missing = newIDs.filter { !activeIDs.contains($0) }
            if !missing.isEmpty { activeIDs = activeIDs + missing }
            alert("Pack “\(name)” installed",
                  "\(newIDs.count) characters joined the cast. In the settings you choose who takes turns, how many are out at once and more.")
            showSettings()
        } catch {
            alert("Could not install the pack", error.localizedDescription)
        }
    }

    func openPacksFolder() {
        try? FileManager.default.createDirectory(at: PackLoader.packsDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(PackLoader.packsDir)
    }

    @objc private func showErrors() {
        alert("Some pack files could not be read", loadErrors.joined(separator: "\n"))
    }

    var openAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    var canOpenAtLogin: Bool {
        let p = Bundle.main.bundlePath
        return Bundle.main.bundleURL.pathExtension == "app" && !p.contains("/AppTranslocation/")
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            alert("Could not change “Open at login”",
                  "\(error.localizedDescription)\n\nMove Desk Gnomes to the Applications folder and try again.")
        }
    }

    @objc private func about() {
        NSApp.activate(ignoringOtherApps: true)
        let credits = NSMutableAttributedString(string: "Pixel colleagues for your desktop.\nCharacters come from desk-gnomes packs.\n\nReleases and updates",
                                                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor])
        credits.addAttribute(.link, value: Self.releasesURL, range: (credits.string as NSString).range(of: "Releases and updates"))
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        credits.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: credits.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func showNoPacksHelp() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Welcome to Desk Gnomes!"
        a.informativeText = "The characters come in a pack you download separately, e.g. the mittwald pack from GitLab (Code → Download source code → zip). Then choose the downloaded file in the next step.\n\nYou can also do this later from the waving figure in the menu bar."
        a.addButton(withTitle: "Install Pack…")
        a.addButton(withTitle: "Open Download Page")
        a.addButton(withTitle: "Later")
        switch a.runModal() {
        case .alertFirstButtonReturn:
            installPack()
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(URL(string: "https://gitlab.mittwald.it/jkuettner/desk-gnomes-mittwald")!)
            showSettings()
        default:
            break
        }
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
