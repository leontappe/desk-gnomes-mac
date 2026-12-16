import AppKit
import ServiceManagement

@main
enum Main {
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

        world.refresh()
        reloadPacks()
        startExtraPending = startExtra != nil
        scheduleRotation()

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.world.refresh() }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        if let snap = ProcessInfo.processInfo.environment["DESK_GNOMES_SNAPSHOT"] {
            // Development aid: render the settings window into a PNG (no screen-recording permission needed).
            showSettings()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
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

    @objc private func toggleClickThrough() { clickThrough.toggle(); settings?.refresh() }

    @objc private func toggleHidden() {
        hidden.toggle()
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
