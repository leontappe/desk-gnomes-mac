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
              --count N       show N random characters (default: last selection, else 5)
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
                FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
                exit(1)
            }
        }
        let app = NSApplication.shared
        let delegate = AppDelegate(args: args)
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, GnomeHost {
    private let world = World()
    private var skins: [Skin] = []
    private var loadErrors: [String] = []
    private var gnomes: [Gnome] = []
    private var balls: [Ball] = []
    private var timer: Timer?
    private var last = CACurrentMediaTime()
    private var worldAge = 1.0
    private var statusItem: NSStatusItem!
    private let defaults = UserDefaults.standard
    private let debug = ProcessInfo.processInfo.environment["DESK_GNOMES_DEBUG"] != nil
    private var lastDebug = 0.0

    private var extraPackDirs: [URL] = []
    private var countArg: Int?
    private var startExtra: String?
    private var startExtraPending = false

    init(args: [String]) {
        var it = args.makeIterator()
        while let a = it.next() {
            switch a {
            case "--pack": if let v = it.next() { extraPackDirs.append(URL(fileURLWithPath: (v as NSString).expandingTildeInPath)) }
            case "--count": if let v = it.next() { countArg = Int(v) }
            case "--extra": startExtra = it.next()
            default: break
            }
        }
        super.init()
    }

    // MARK: Settings

    var sayingsEnabled: Bool {
        get { defaults.object(forKey: "sayings") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "sayings") }
    }

    private var clickThrough: Bool {
        get { defaults.bool(forKey: "clickThrough") }
        set { defaults.set(newValue, forKey: "clickThrough") }
    }

    private var hidden = false

    private var activeIDs: [String] {
        get { defaults.stringArray(forKey: "active") ?? [] }
        set { defaults.set(newValue, forKey: "active") }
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
        reloadPacks(resetSelection: countArg != nil)
        startExtraPending = startExtra != nil

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.world.refresh() }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        if skins.isEmpty { showNoPacksHelp() }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(0.1, now - last)
        last = now
        guard !hidden else { return }
        worldAge += dt
        if worldAge >= 0.25 {
            world.refresh()
            worldAge = 0
        }
        for g in gnomes { g.tick(dt) }
        if debug, now - lastDebug > 2 {
            lastDebug = now
            print("segments=\(world.segments.count) " + gnomes.map(\.debugDescription).joined(separator: " | "))
            fflush(stdout)
        }
        balls.removeAll { !$0.tick(CGFloat(dt), world: world) }
        if startExtraPending, let name = startExtra, gnomes.allSatisfy({ $0.mode != .fall }) {
            startExtraPending = false
            for g in gnomes { g.playAction(name) }
        }
    }

    func spawnBall(_ ball: Ball) {
        balls.append(ball)
    }

    // MARK: Gnomes

    private func reloadPacks(resetSelection: Bool = false) {
        let r = PackLoader.loadAll(extra: extraPackDirs)
        skins = r.skins
        loadErrors = r.errors
        for e in r.errors { NSLog("desk-gnomes: %@", e) }
        let known = Set(skins.map(\.id))
        var active = activeIDs.filter { known.contains($0) }
        if resetSelection || defaults.stringArray(forKey: "active") == nil || (active.isEmpty && !skins.isEmpty && activeIDs.isEmpty) {
            active = Array(skins.shuffled().prefix(countArg ?? 5)).map(\.id)
        }
        activeIDs = active
        syncGnomes(rebuild: true)
    }

    private func syncGnomes(rebuild: Bool = false) {
        if rebuild {
            gnomes.forEach { $0.close() }
            gnomes = []
        }
        let want = Set(activeIDs)
        gnomes.removeAll { g in
            if want.contains(g.skin.id) { return false }
            g.close()
            return true
        }
        let have = Set(gnomes.map(\.skin.id))
        for s in skins where want.contains(s.id) && !have.contains(s.id) {
            gnomes.append(spawn(s))
        }
    }

    private func spawn(_ skin: Skin) -> Gnome {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        let h = CGFloat(skin.frameH) * skin.scale
        let p = CGPoint(x: CGFloat.random(in: (vf.minX + 40)...(vf.maxX - 40)), y: vf.maxY - h)
        let g = Gnome(skin: skin, world: world, host: self, at: p)
        g.panel.ignoresMouseEvents = clickThrough
        if hidden { g.setVisible(false) }
        return g
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if skins.isEmpty {
            let none = NSMenuItem(title: "No character packs installed", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        } else {
            let chars = NSMenuItem(title: "Characters", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let active = Set(activeIDs)
            let multiPack = Set(skins.map(\.pack)).count > 1
            for s in skins {
                let item = NSMenuItem(title: multiPack ? "\(s.name) (\(s.pack))" : s.name,
                                      action: #selector(toggleCharacter(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = s.id
                item.state = active.contains(s.id) ? .on : .off
                item.image = s.icon(size: 18)
                sub.addItem(item)
            }
            sub.addItem(.separator())
            sub.addItem(item("Show All", #selector(showAll)))
            sub.addItem(item("Random 5", #selector(randomFive)))
            sub.addItem(item("Hide All", #selector(hideAll)))
            chars.submenu = sub
            menu.addItem(chars)

            let names = Set(gnomes.flatMap { $0.skin.extras.keys }).sorted()
            if !names.isEmpty {
                let act = NSMenuItem(title: "Play Action", action: nil, keyEquivalent: "")
                let asub = NSMenu()
                for n in names {
                    let i = item(n, #selector(playAction(_:)))
                    i.representedObject = n
                    asub.addItem(i)
                }
                act.submenu = asub
                menu.addItem(act)
            }
            menu.addItem(item("Say Something", #selector(saySomething)))
            menu.addItem(.separator())
        }

        let say = item("Speech Bubbles", #selector(toggleSayings))
        say.state = sayingsEnabled ? .on : .off
        menu.addItem(say)
        let ct = item("Click Through Gnomes", #selector(toggleClickThrough))
        ct.state = clickThrough ? .on : .off
        menu.addItem(ct)
        let hide = item("Pause and Hide", #selector(toggleHidden))
        hide.state = hidden ? .on : .off
        menu.addItem(hide)
        menu.addItem(.separator())

        menu.addItem(item("Install Character Pack…", #selector(installPack)))
        menu.addItem(item("Show Packs Folder", #selector(openPacksFolder)))
        menu.addItem(item("Reload Packs", #selector(reload)))
        if !loadErrors.isEmpty {
            let e = item("Pack Errors (\(loadErrors.count))…", #selector(showErrors))
            menu.addItem(e)
        }
        menu.addItem(.separator())
        let login = item("Open at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        login.isEnabled = Bundle.main.bundleURL.pathExtension == "app"
        menu.addItem(login)
        menu.addItem(item("Quit Desk Gnomes", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func toggleCharacter(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        var a = activeIDs
        if let i = a.firstIndex(of: id) { a.remove(at: i) } else { a.append(id) }
        activeIDs = a
        syncGnomes()
    }

    @objc private func showAll() { activeIDs = skins.map(\.id); syncGnomes() }
    @objc private func hideAll() { activeIDs = []; syncGnomes() }
    @objc private func randomFive() { activeIDs = Array(skins.shuffled().prefix(5)).map(\.id); syncGnomes() }

    @objc private func playAction(_ sender: NSMenuItem) {
        guard let n = sender.representedObject as? String else { return }
        gnomes.forEach { $0.playAction(n) }
    }

    @objc private func saySomething() {
        gnomes.filter { !$0.skin.sayings.isEmpty }.randomElement()?.say()
    }

    @objc private func toggleSayings() { sayingsEnabled.toggle() }

    @objc private func toggleClickThrough() {
        clickThrough.toggle()
        gnomes.forEach { $0.panel.ignoresMouseEvents = clickThrough }
    }

    @objc private func toggleHidden() {
        hidden.toggle()
        gnomes.forEach { $0.setVisible(!hidden) }
        if hidden { balls.forEach { $0.close() }; balls = [] }
    }

    @objc private func installPack() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose a character pack (folder or .zip)"
        panel.message = "Choose a desk-gnomes pack folder or the .zip you downloaded from GitLab."
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip, .folder]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let name = try PackLoader.install(from: url)
            reloadPacks()
            let newIDs = skins.filter { $0.pack == name }.map(\.id)
            if Set(activeIDs).isDisjoint(with: newIDs) {
                activeIDs += Array(newIDs.shuffled().prefix(5))
                syncGnomes()
            }
            alert("Pack “\(name)” installed", "\(newIDs.count) characters. Choose who is on your desktop under Characters in the menu bar icon.")
        } catch {
            alert("Could not install the pack", "\(error)")
        }
    }

    @objc private func openPacksFolder() {
        try? FileManager.default.createDirectory(at: PackLoader.packsDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(PackLoader.packsDir)
    }

    @objc private func reload() { reloadPacks() }

    @objc private func showErrors() {
        alert("Some pack files could not be read", loadErrors.joined(separator: "\n"))
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            alert("Could not change Open at Login", "\(error.localizedDescription)\n\nMove Desk Gnomes to the Applications folder and try again.")
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func showNoPacksHelp() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "No character pack installed yet"
        a.informativeText = "Desk Gnomes needs a character pack. Download one (for example as .zip from GitLab) and choose it in the next step. You can do this later from the menu bar icon."
        a.addButton(withTitle: "Install Pack…")
        a.addButton(withTitle: "Later")
        if a.runModal() == .alertFirstButtonReturn { installPack() }
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
