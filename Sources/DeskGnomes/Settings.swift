import AppKit

/// What the settings window reads and changes; implemented by AppDelegate.
@MainActor
protocol SettingsModel: AnyObject {
    var skins: [Skin] { get }
    var activeIDs: [String] { get set }
    var onStageIDs: Set<String> { get }
    var onScreen: Int { get set }
    var rotateMinutes: Double { get set }
    var sizeFactor: CGFloat { get set }
    var chattiness: Int { get set }
    var livelinessLevel: Int { get set }
    var gravityLevel: Int { get set }
    var greetings: Bool { get set }
    var fridayBeer: Bool { get set }
    var clickThrough: Bool { get set }
    var hideFromCapture: Bool { get set }
    var openAtLogin: Bool { get }
    var canOpenAtLogin: Bool { get }
    func setOpenAtLogin(_ on: Bool)
    func installPack()
    func openPacksFolder()
    func reloadPacks()

    var gitlabHost: String { get set }
    var gitlabConnected: Bool { get }
    var gitlabEnabled: Bool { get set }
    var gitlabScope: Int { get set }
    var gitlabTitles: Bool { get set }
    var bubbleLinks: Bool { get set }
    var catchUpMeetings: Bool { get set }
    func meetingDemo()
    var gitlabState: String { get }
    var gitlabCandidates: [String: [String]] { get }
    var gitlabLog: [GitLabLogEntry] { get }
    var gitlabLastPoll: Date? { get }
    func gitlabKindEnabled(_ k: ActivityKind) -> Bool
    func setGitLabKind(_ k: ActivityKind, _ on: Bool)
    func gitlabUser(for skin: Skin) -> String?
    func setGitLabUser(_ user: String?, for skinID: String)
    func connectGitLab()
    func disconnectGitLab()
    func findOnGitLab(progress: @escaping (String) -> Void)
    func gitlabDemo()

    var autoUpdate: Bool { get set }
    var updateStatus: String { get }
    var updateVersion: String? { get }
    var canUpdate: Bool { get }
    func checkForUpdates()
    func installUpdate()

    func saveSayings(_ file: SayingsFile, pack: String) throws -> URL
    func trySaying(_ text: String, skinID: String?)
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private weak var model: SettingsModel?
    private let grid = NSGridView()
    private var cells: [CharacterCell] = []
    private let countLabel = NSTextField(labelWithString: "")
    private let countSlider = NSSlider(value: 5, minValue: 1, maxValue: 19, target: nil, action: nil)
    private let countValue = NSTextField(labelWithString: "5")
    private let rotatePopup = NSPopUpButton()
    private let sizePopup = NSPopUpButton()
    private let livelyPopup = NSPopUpButton()
    private let chatPopup = NSPopUpButton()
    private let gravityPopup = NSPopUpButton()
    private let greetings = NSButton(checkboxWithTitle: "Wave and chat when they meet", target: nil, action: nil)
    private let beer = NSButton(checkboxWithTitle: "Beer o’clock on Friday afternoons 🍺", target: nil, action: nil)
    private let clickThrough = NSButton(checkboxWithTitle: "Click through gnomes", target: nil, action: nil)
    private let hideCapture = NSButton(checkboxWithTitle: "Hide in screenshots and screen sharing", target: nil, action: nil)
    private let login = NSButton(checkboxWithTitle: "Open at login", target: nil, action: nil)
    private let loginHint = NSTextField(wrappingLabelWithString: "Move Desk Gnomes to the Applications folder to use this.")
    private let emptyHint = NSTextField(wrappingLabelWithString: "No character pack installed yet. Download one, e.g. the mittwald pack from GitLab as .zip, and install it with the button below.")
    private let pageSwitch = NSSegmentedControl(labels: ["Desktop", "GitLab", "Sayings"], trackingMode: .selectOne, target: nil, action: nil)
    private var desktopPage = NSStackView()
    private var gitlabPage = NSStackView()
    private var sayingsPage: SayingsPage!
    private let autoUpdate = NSButton(checkboxWithTitle: "Update automatically", target: nil, action: nil)
    private let updateButton = NSButton(title: "Check Now", target: nil, action: nil)
    private let updateStatus = NSTextField(labelWithString: "")
    private let glHost = NSTextField(string: "")
    private let glStatus = NSTextField(wrappingLabelWithString: "")
    private let glConnect = NSButton(title: "Connect…", target: nil, action: nil)
    private let glEnabled = NSButton(checkboxWithTitle: "React to GitLab activity", target: nil, action: nil)
    private let glScope = NSPopUpButton()
    private let glTitles = NSButton(checkboxWithTitle: "Show names in bubbles", target: nil, action: nil)
    private var glKinds: [ActivityKind: NSButton] = [:]
    private let glLinks = NSButton(checkboxWithTitle: "Click a bubble to open it in GitLab", target: nil, action: nil)
    private let glMeetings = NSButton(checkboxWithTitle: "After a break, everyone catches up in a meeting 🗣", target: nil, action: nil)
    private var liveURLs: [URL?] = []
    private let glProgress = NSTextField(labelWithString: "")
    private let peopleStack = NSStackView()
    private let liveStatus = NSTextField(labelWithString: "")
    private let liveEmpty = NSTextField(labelWithString: "Nothing yet. Activity shows up here as it comes in, about a minute after it happens.")
    private var liveRows: [(row: NSStackView, time: NSTextField, icon: NSImageView, text: NSTextField, status: NSTextField)] = []
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    private var peopleIDs: [String] = []
    private var peopleFields: [String: NSTextField] = [:]
    static let sizes: [(String, CGFloat)] = [("Small", 0.5), ("Normal", 1), ("Large", 1.5), ("Huge", 2)]
    static let rotations: [(String, Double)] = [("Never", 0), ("2 minutes", 2), ("5 minutes", 5), ("10 minutes", 10),
                                                 ("30 minutes", 30), ("hour", 60)]

    init(model: SettingsModel) {
        self.model = model
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                         styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
        w.title = "Desk Gnomes"
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        build()
        refresh()
        w.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func build() {
        guard let content = window?.contentView else { return }

        let intro = NSTextField(wrappingLabelWithString: "Desk Gnomes runs in the menu bar (the waving figure). Open the app again to get back to this window.")
        intro.textColor = .secondaryLabelColor

        let charsTitle = sectionTitle("The cast: who takes turns on your desktop")
        let charsHint = NSTextField(labelWithString: "Click to add or remove. The green dot marks who is out right now.")
        charsHint.textColor = .secondaryLabelColor
        charsHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        grid.rowSpacing = 6
        grid.columnSpacing = 6
        let all = button("All", #selector(selectAllCharacters))
        let none = button("None", #selector(selectNone))
        let random = button("Random 5", #selector(selectRandom))
        countLabel.textColor = .secondaryLabelColor
        let charButtons = NSStackView(views: [all, none, random, countLabel])
        charButtons.spacing = 8

        let optTitle = sectionTitle("Options")
        countSlider.target = self
        countSlider.action = #selector(countChanged)
        countSlider.isContinuous = true
        countSlider.widthAnchor.constraint(equalToConstant: 150).isActive = true
        countValue.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let countRow = NSStackView(views: [countSlider, countValue])
        countRow.spacing = 8
        fill(rotatePopup, Self.rotations.map { $0.0 == "hour" ? "1 hour" : $0.0 })
        fill(sizePopup, Self.sizes.map(\.0))
        fill(livelyPopup, ["Calm 😴", "Normal", "Hyper ⚡️"])
        fill(chatPopup, ["Silent", "Rarely", "Normal", "Chatty 💬"])
        fill(gravityPopup, ["Moon 🌙", "Earth 🌍", "Jupiter 🪐"])
        let form = NSGridView(views: [
            [label("On screen at once:"), countRow],
            [label("Swap someone every:"), rotatePopup],
            [label("Size:"), sizePopup],
            [label("Liveliness:"), livelyPopup],
            [label("Chattiness:"), chatPopup],
            [label("Gravity:"), gravityPopup],
        ])
        form.rowSpacing = 8
        form.columnSpacing = 8
        form.column(at: 0).xPlacement = .trailing
        form.rowAlignment = .firstBaseline
        for b in [greetings, beer, clickThrough, hideCapture, login] {
            b.target = self
            b.action = #selector(optionChanged(_:))
        }
        let captureHint = NSTextField(wrappingLabelWithString: "Not every app respects this: use “Pause and Hide” in the menu bar before presenting.")
        captureHint.textColor = .secondaryLabelColor
        captureHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        loginHint.textColor = .secondaryLabelColor
        loginHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        emptyHint.textColor = .secondaryLabelColor

        let packTitle = sectionTitle("Character packs")
        let packButtons = NSStackView(views: [
            button("Install Pack…", #selector(install)),
            button("Show Packs Folder", #selector(showFolder)),
            button("Reload", #selector(reload)),
        ])
        packButtons.spacing = 8

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        autoUpdate.target = self
        autoUpdate.action = #selector(autoUpdateChanged)
        autoUpdate.toolTip = "Looks for a new version on GitHub every few hours and installs it, unless a meeting is going on or the gnomes are paused."
        updateButton.target = self
        updateButton.action = #selector(updateClicked)
        updateButton.controlSize = .small
        updateStatus.textColor = .secondaryLabelColor
        updateStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        updateStatus.lineBreakMode = .byTruncatingTail
        let footer = NSStackView(views: [
            NSTextField(labelWithString: "Version \(version)"),
            autoUpdate, updateButton, updateStatus,
            linkButton("Releases", AppDelegate.releasesURL),
        ])
        footer.spacing = 12
        footer.setCustomSpacing(6, after: updateButton)
        (footer.views.first as? NSTextField)?.textColor = .secondaryLabelColor

        let checks = NSStackView(views: [greetings, beer, clickThrough, hideCapture, captureHint, login, loginHint])
        checks.orientation = .vertical
        checks.alignment = .leading
        checks.spacing = 8
        checks.setCustomSpacing(2, after: hideCapture)
        checks.setCustomSpacing(2, after: login)
        let options = NSStackView(views: [form, checks])
        options.alignment = .top
        options.spacing = 24

        desktopPage = NSStackView(views: [
            charsTitle, charsHint, emptyHint, grid, charButtons,
            optTitle, options,
            packTitle, packButtons,
        ])
        desktopPage.orientation = .vertical
        desktopPage.alignment = .leading
        desktopPage.spacing = 8
        desktopPage.setCustomSpacing(16, after: charButtons)
        desktopPage.setCustomSpacing(2, after: charsTitle)
        desktopPage.setCustomSpacing(18, after: options)
        gitlabPage = buildGitLabPage()
        sayingsPage = SayingsPage(model: model!)

        pageSwitch.target = self
        pageSwitch.action = #selector(pageChanged)
        pageSwitch.selectedSegment = 0
        let switchRow = NSStackView(views: [pageSwitch])
        let stack = NSStackView(views: [intro, switchRow, desktopPage, gitlabPage, sayingsPage, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(12, after: intro)
        stack.setCustomSpacing(16, after: switchRow)
        stack.setCustomSpacing(18, after: desktopPage)
        stack.setCustomSpacing(18, after: gitlabPage)
        stack.setCustomSpacing(18, after: sayingsPage)
        gitlabPage.isHidden = true
        sayingsPage.isHidden = true
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            intro.widthAnchor.constraint(equalToConstant: 640),
            switchRow.widthAnchor.constraint(equalTo: intro.widthAnchor),
            captureHint.widthAnchor.constraint(equalToConstant: 270),
            loginHint.widthAnchor.constraint(equalToConstant: 270),
            emptyHint.widthAnchor.constraint(equalToConstant: 640),
        ])
    }

    /// Rebuild the character grid and option states from the model.
    func refresh() {
        guard let model else { return }
        let ids = model.skins.map(\.id)
        if ids != cells.map(\.id) { rebuildGrid(model.skins) }
        let active = Set(model.activeIDs)
        let onStage = model.onStageIDs
        for c in cells {
            c.selected = active.contains(c.id)
            c.onStage = onStage.contains(c.id)
        }
        let castCount = active.intersection(ids).count
        countLabel.stringValue = model.skins.isEmpty ? "" : "\(castCount) of \(ids.count) in the cast"
        emptyHint.isHidden = !model.skins.isEmpty
        grid.isHidden = model.skins.isEmpty
        countSlider.maxValue = Double(max(2, ids.count))
        countSlider.numberOfTickMarks = 0
        countSlider.integerValue = model.onScreen
        updateCountLabel(model.onScreen, cast: castCount)
        rotatePopup.selectItem(at: Self.rotations.firstIndex { $0.1 == model.rotateMinutes } ?? 3)
        rotatePopup.isEnabled = castCount > model.onScreen
        sizePopup.selectItem(at: Self.sizes.firstIndex { abs($0.1 - model.sizeFactor) < 0.01 } ?? 1)
        livelyPopup.selectItem(at: min(2, max(0, model.livelinessLevel)))
        chatPopup.selectItem(at: min(3, max(0, model.chattiness)))
        gravityPopup.selectItem(at: min(2, max(0, model.gravityLevel)))
        greetings.state = model.greetings ? .on : .off
        beer.state = model.fridayBeer ? .on : .off
        clickThrough.state = model.clickThrough ? .on : .off
        hideCapture.state = model.hideFromCapture ? .on : .off
        refreshGitLab(model)
        refreshLive()
        if !sayingsPage.isHidden { sayingsPage.refresh() }
        autoUpdate.state = model.autoUpdate ? .on : .off
        autoUpdate.isHidden = !model.canUpdate
        updateButton.isHidden = !model.canUpdate
        updateButton.title = model.updateVersion.map { "Install \($0)" } ?? "Check Now"
        updateStatus.stringValue = model.updateStatus
        login.state = model.openAtLogin ? .on : .off
        login.isEnabled = model.canOpenAtLogin
        loginHint.isHidden = model.canOpenAtLogin
        window?.layoutIfNeeded()
        if let w = window, let size = w.contentView?.fittingSize {
            var f = w.frame
            let newH = w.frameRect(forContentRect: NSRect(origin: .zero, size: size)).height
            f.origin.y += f.height - newH
            f.size = NSSize(width: w.frameRect(forContentRect: NSRect(origin: .zero, size: size)).width, height: newH)
            w.setFrame(f, display: true)
        }
    }

    // MARK: GitLab page

    private func buildGitLabPage() -> NSStackView {
        let title = sectionTitle("Gnomes react to what their people do on GitLab")
        let explain = NSTextField(wrappingLabelWithString: "A merged merge request means beer, a red pipeline headbanging, a release the guitar. Desk Gnomes asks GitLab about once a minute with your own read-only token; nothing else leaves your Mac.")
        explain.textColor = .secondaryLabelColor
        explain.widthAnchor.constraint(equalToConstant: 640).isActive = true

        glHost.placeholderString = "gitlab.example.com"
        glHost.target = self
        glHost.action = #selector(hostChanged)
        glHost.widthAnchor.constraint(equalToConstant: 200).isActive = true
        glConnect.target = self
        glConnect.action = #selector(connectClicked)
        glStatus.textColor = .secondaryLabelColor
        glStatus.widthAnchor.constraint(equalToConstant: 300).isActive = true
        let serverRow = NSStackView(views: [label("Server:"), glHost, glConnect, glStatus])
        serverRow.spacing = 8

        glEnabled.target = self
        glEnabled.action = #selector(glOptionChanged(_:))
        glTitles.target = self
        glTitles.action = #selector(glOptionChanged(_:))
        glLinks.target = self
        glLinks.action = #selector(glOptionChanged(_:))
        let bubbleRow = NSStackView(views: [glTitles, glLinks])
        bubbleRow.spacing = 20
        glMeetings.target = self
        glMeetings.action = #selector(glOptionChanged(_:))
        glMeetings.toolTip = "When the Mac was asleep or the gnomes paused for 5 minutes or more, what happened meanwhile is told in one meeting instead of one reaction after another."
        let meetingRow = NSStackView(views: [glMeetings, button("Try a Meeting", #selector(meetingDemoClicked))])
        meetingRow.spacing = 12
        glScope.removeAllItems()
        glScope.addItems(withTitles: ["only my own activity", "everyone in the cast"])
        glScope.target = self
        glScope.action = #selector(glScopeChanged)
        let scopeRow = NSStackView(views: [glEnabled, label("for"), glScope])
        scopeRow.spacing = 6

        var rows: [[NSView]] = []
        var row: [NSView] = []
        for k in ActivityKind.allCases {
            let b = NSButton(checkboxWithTitle: "\(k.title) → \(k.actions.first ?? "")", target: self, action: #selector(kindChanged(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(k.rawValue)
            glKinds[k] = b
            row.append(b)
            if row.count == 2 { rows.append(row); row = [] }
        }
        if !row.isEmpty { rows.append(row + [NSGridCell.emptyContentView]) }
        let kinds = NSGridView(views: rows)
        kinds.rowSpacing = 4
        kinds.columnSpacing = 24

        let peopleTitle = sectionTitle("Who is who on GitLab")
        let find = button("Find on GitLab", #selector(findClicked))
        let demo = button("Try It", #selector(demoClicked))
        glProgress.textColor = .secondaryLabelColor
        let peopleButtons = NSStackView(views: [find, demo, glProgress])
        peopleButtons.spacing = 8

        peopleStack.orientation = .vertical
        peopleStack.alignment = .leading
        peopleStack.spacing = 4
        peopleStack.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        peopleStack.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(peopleStack)
        let scroll = NSScrollView()
        scroll.documentView = doc
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 640),
            scroll.heightAnchor.constraint(equalToConstant: 128),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            peopleStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            peopleStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            peopleStack.topAnchor.constraint(equalTo: doc.topAnchor),
            peopleStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])

        let liveTitle = sectionTitle("Live")
        liveStatus.textColor = .secondaryLabelColor
        liveStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        liveEmpty.textColor = .tertiaryLabelColor
        var liveViews: [NSView] = []
        for _ in 0..<5 {
            let time = NSTextField(labelWithString: "")
            time.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            time.textColor = .secondaryLabelColor
            time.widthAnchor.constraint(equalToConstant: 58).isActive = true
            let icon = NSImageView()
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingTail
            text.widthAnchor.constraint(equalToConstant: 380).isActive = true
            text.heightAnchor.constraint(equalToConstant: 20).isActive = true
            let status = NSTextField(labelWithString: "")
            status.lineBreakMode = .byTruncatingTail
            status.textColor = .secondaryLabelColor
            status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            status.widthAnchor.constraint(equalToConstant: 160).isActive = true
            let row = NSStackView(views: [time, icon, text, status])
            row.spacing = 6
            let index = liveRows.count
            row.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(liveRowClicked(_:))))
            row.identifier = NSUserInterfaceItemIdentifier("live-\(index)")
            liveRows.append((row, time, icon, text, status))
            liveViews.append(row)
        }
        let live = NSStackView(views: liveViews)
        live.orientation = .vertical
        live.alignment = .leading
        live.spacing = 3

        let page = NSStackView(views: [title, explain, serverRow, scopeRow, kinds, bubbleRow, meetingRow, liveTitle, liveStatus, live,
                                       peopleTitle, peopleButtons, scroll])
        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = 8
        page.setCustomSpacing(2, after: title)
        page.setCustomSpacing(12, after: explain)
        page.setCustomSpacing(10, after: scopeRow)
        page.setCustomSpacing(6, after: bubbleRow)
        page.setCustomSpacing(16, after: meetingRow)
        page.setCustomSpacing(2, after: liveTitle)
        page.setCustomSpacing(16, after: live)
        return page
    }

    private func refreshGitLab(_ model: SettingsModel) {
        if window?.firstResponder !== glHost.currentEditor() { glHost.stringValue = model.gitlabHost }
        glStatus.stringValue = model.gitlabState
        glConnect.title = model.gitlabConnected ? "Disconnect" : "Connect…"
        glEnabled.isEnabled = model.gitlabConnected
        glEnabled.state = model.gitlabEnabled && model.gitlabConnected ? .on : .off
        glScope.isEnabled = model.gitlabConnected
        glScope.selectItem(at: min(1, max(0, model.gitlabScope)))
        glTitles.state = model.gitlabTitles ? .on : .off
        glLinks.state = model.bubbleLinks ? .on : .off
        glMeetings.state = model.catchUpMeetings ? .on : .off
        for (k, b) in glKinds { b.state = model.gitlabKindEnabled(k) ? .on : .off }

        let ids = model.skins.map(\.id)
        if ids != peopleIDs { rebuildPeople(model.skins) }
        for s in model.skins {
            guard let f = peopleFields[s.id] else { continue }
            if window?.firstResponder !== f.currentEditor() { f.stringValue = model.gitlabUser(for: s) ?? "" }
            if let c = model.gitlabCandidates[s.id], !c.isEmpty {
                f.placeholderString = "maybe " + c.prefix(3).joined(separator: ", ")
            } else {
                f.placeholderString = "GitLab username"
            }
        }
    }

    /// Only the live part of the GitLab page; cheap enough to run on every poll.
    func refreshLive() {
        guard let model, window?.isVisible == true, !gitlabPage.isHidden else { return }
        let last = model.gitlabLastPoll.map { "Last check \(Self.clock.string(from: $0)) · " } ?? ""
        liveStatus.stringValue = last + model.gitlabState
        // Rows keep their space even when empty, so the window never needs to grow.
        let entries = Array(model.gitlabLog.prefix(liveRows.count))
        liveURLs = entries.map(\.url)
        for (i, r) in liveRows.enumerated() {
            guard i < entries.count else {
                r.time.stringValue = ""
                r.icon.image = nil
                r.status.stringValue = ""
                r.text.toolTip = nil
                r.text.attributedStringValue = NSAttributedString(
                    string: i == 0 ? liveEmpty.stringValue : " ",
                    attributes: [.foregroundColor: NSColor.tertiaryLabelColor, .font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
                continue
            }
            let e = entries[i]
            let skin = e.skinID.flatMap { id in model.skins.first { $0.id == id } }
            r.time.stringValue = Self.clock.string(from: e.time)
            r.icon.image = skin?.icon(size: 20)
            let who = skin?.displayName ?? e.username
            let line = NSMutableAttributedString(string: who, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)])
            line.append(NSAttributedString(string: "  " + e.text, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]))
            r.text.attributedStringValue = line
            r.text.toolTip = "\(e.username): \(e.kind.title), \(e.text)" + (e.url.map { "\nClick to open \($0.absoluteString)" } ?? "")
            r.status.stringValue = e.status
            r.status.toolTip = e.status
            r.status.textColor = e.status.contains("played") || e.status.hasSuffix("said it") ? .systemGreen : .secondaryLabelColor
        }
    }

    private func rebuildPeople(_ skins: [Skin]) {
        peopleStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        peopleFields = [:]
        peopleIDs = skins.map(\.id)
        let multiPack = Set(skins.map(\.pack)).count > 1
        for s in skins {
            let icon = NSImageView(image: s.icon(size: 22) ?? NSImage())
            icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
            let name = NSTextField(labelWithString: multiPack ? "\(s.displayName) · \(s.pack)" : s.displayName)
            name.widthAnchor.constraint(equalToConstant: 140).isActive = true
            let f = NSTextField(string: "")
            f.placeholderString = "GitLab username"
            f.widthAnchor.constraint(equalToConstant: 180).isActive = true
            f.cell?.sendsActionOnEndEditing = true
            f.target = self
            f.action = #selector(personChanged(_:))
            f.identifier = NSUserInterfaceItemIdentifier(s.id)
            peopleFields[s.id] = f
            let hint = NSTextField(labelWithString: s.gitlabUser != nil ? "from the pack" : "")
            hint.textColor = .tertiaryLabelColor
            hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            let r = NSStackView(views: [icon, name, f, hint])
            r.spacing = 8
            peopleStack.addArrangedSubview(r)
        }
    }

    #if DEBUG
    func sayingsSelfTest(done: @escaping () -> Void) { sayingsPage.selfTest(done: done) }
    #endif

    func selectPage(_ i: Int) {
        pageSwitch.selectedSegment = i
        pageChanged()
    }

    @objc private func liveRowClicked(_ g: NSClickGestureRecognizer) {
        guard let id = g.view?.identifier?.rawValue, let i = Int(id.dropFirst(5)), i < liveURLs.count,
              let url = liveURLs[i] else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func pageChanged() {
        desktopPage.isHidden = pageSwitch.selectedSegment != 0
        gitlabPage.isHidden = pageSwitch.selectedSegment != 1
        let wasHidden = sayingsPage.isHidden
        sayingsPage.isHidden = pageSwitch.selectedSegment != 2
        if wasHidden && !sayingsPage.isHidden { sayingsPage.reloadFromDisk() }
        refresh()
    }

    @objc private func hostChanged() { model?.gitlabHost = glHost.stringValue; refresh() }

    @objc private func connectClicked() {
        guard let model else { return }
        if model.gitlabConnected { model.disconnectGitLab() } else { model.connectGitLab() }
        refresh()
    }

    @objc private func glOptionChanged(_ sender: NSButton) {
        guard let model else { return }
        if sender === glEnabled { model.gitlabEnabled = sender.state == .on }
        if sender === glTitles { model.gitlabTitles = sender.state == .on }
        if sender === glLinks { model.bubbleLinks = sender.state == .on }
        if sender === glMeetings { model.catchUpMeetings = sender.state == .on }
        refresh()
    }

    @objc private func glScopeChanged() { model?.gitlabScope = glScope.indexOfSelectedItem; refresh() }

    @objc private func kindChanged(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let k = ActivityKind(rawValue: raw) else { return }
        model?.setGitLabKind(k, sender.state == .on)
    }

    @objc private func personChanged(_ sender: NSTextField) {
        guard let id = sender.identifier?.rawValue, let model,
              let skin = model.skins.first(where: { $0.id == id }) else { return }
        let v = sender.stringValue.trimmingCharacters(in: .whitespaces)
        guard v != (model.gitlabUser(for: skin) ?? "") else { return }
        model.setGitLabUser(v, for: id)
    }

    @objc private func findClicked() {
        model?.findOnGitLab { [weak self] msg in
            self?.glProgress.stringValue = msg
            self?.refresh()
        }
    }

    @objc private func demoClicked() { model?.gitlabDemo() }
    @objc private func meetingDemoClicked() { model?.meetingDemo() }

    private func rebuildGrid(_ skins: [Skin]) {
        while grid.numberOfRows > 0 { grid.removeRow(at: 0) }
        cells = skins.map { s in
            let multiPack = Set(skins.map(\.pack)).count > 1
            let c = CharacterCell(id: s.id, name: multiPack ? "\(s.displayName) · \(s.pack)" : s.displayName, image: s.icon(size: 40))
            c.onToggle = { [weak self] in self?.toggle(s.id) }
            return c
        }
        let columns = 8
        var row: [NSView] = []
        for c in cells {
            row.append(c)
            if row.count == columns { grid.addRow(with: row); row = [] }
        }
        if !row.isEmpty {
            while row.count < columns { row.append(NSGridCell.emptyContentView) }
            grid.addRow(with: row)
        }
    }

    private func toggle(_ id: String) {
        guard let model else { return }
        var a = model.activeIDs
        if let i = a.firstIndex(of: id) { a.remove(at: i) } else { a.append(id) }
        model.activeIDs = a
        refresh()
    }

    @objc private func selectAllCharacters() { model?.activeIDs = model?.skins.map(\.id) ?? []; refresh() }
    @objc private func selectNone() { model?.activeIDs = []; refresh() }
    @objc private func selectRandom() { model?.activeIDs = Array((model?.skins ?? []).shuffled().prefix(5)).map(\.id); refresh() }

    private func updateCountLabel(_ n: Int, cast: Int) {
        countValue.stringValue = n > cast && cast > 0 ? "\(n) (all \(cast) of the cast)" : "\(n)"
    }

    @objc private func countChanged() {
        guard let model else { return }
        let n = countSlider.integerValue
        if n != model.onScreen { model.onScreen = n }
        let cast = Set(model.activeIDs).intersection(model.skins.map(\.id)).count
        updateCountLabel(n, cast: cast)
        rotatePopup.isEnabled = cast > n
    }

    @objc private func popupChanged(_ sender: NSPopUpButton) {
        guard let model else { return }
        let i = max(0, sender.indexOfSelectedItem)
        switch sender {
        case rotatePopup: model.rotateMinutes = Self.rotations[i].1
        case sizePopup: model.sizeFactor = Self.sizes[i].1
        case livelyPopup: model.livelinessLevel = i
        case chatPopup: model.chattiness = i
        case gravityPopup: model.gravityLevel = i
        default: break
        }
    }

    private func fill(_ p: NSPopUpButton, _ titles: [String]) {
        p.removeAllItems()
        p.addItems(withTitles: titles)
        p.target = self
        p.action = #selector(popupChanged(_:))
    }

    private func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }

    @objc private func optionChanged(_ sender: NSButton) {
        guard let model else { return }
        let on = sender.state == .on
        switch sender {
        case greetings: model.greetings = on
        case beer: model.fridayBeer = on
        case clickThrough: model.clickThrough = on
        case hideCapture: model.hideFromCapture = on
        case login: model.setOpenAtLogin(on)
        default: break
        }
        refresh()
    }

    @objc private func autoUpdateChanged() { model?.autoUpdate = autoUpdate.state == .on }

    @objc private func updateClicked() {
        guard let model else { return }
        if model.updateVersion != nil { model.installUpdate() } else { model.checkForUpdates() }
    }

    @objc private func install() { model?.installPack(); refresh() }
    @objc private func showFolder() { model?.openPacksFolder() }
    @objc private func reload() { model?.reloadPacks(); refresh() }

    private func sectionTitle(_ s: String) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        return t
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }

    private func linkButton(_ title: String, _ url: URL) -> NSButton {
        let b = NSButton(title: title, target: self, action: #selector(openLink(_:)))
        b.isBordered = false
        b.contentTintColor = .linkColor
        b.toolTip = url.absoluteString
        b.identifier = NSUserInterfaceItemIdentifier(url.absoluteString)
        return b
    }

    @objc private func openLink(_ sender: NSButton) {
        if let s = sender.identifier?.rawValue, let url = URL(string: s) { NSWorkspace.shared.open(url) }
    }
}

/// A character tile: sprite and name, highlighted when the character is shown. Click toggles.
private final class CharacterCell: NSView {
    let id: String
    var onToggle: (() -> Void)?
    var onStage = false { didSet { if onStage != oldValue { needsDisplay = true } } }
    var selected = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(selected)
            label.textColor = selected ? .labelColor : .secondaryLabelColor
            imageView.alphaValue = selected ? 1 : 0.45
        }
    }
    private let imageView = NSImageView()
    private let label: NSTextField

    init(id: String, name: String, image: NSImage?) {
        self.id = id
        label = NSTextField(labelWithString: name)
        super.init(frame: .zero)
        imageView.image = image
        imageView.imageScaling = .scaleNone
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for v in [imageView, label] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 75),
            heightAnchor.constraint(equalToConstant: 64),
            imageView.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 40),
            imageView.heightAnchor.constraint(equalToConstant: 40),
            label.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 2),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(name)
        toolTip = "Click to show or hide \(name)"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let p = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        if selected {
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            p.fill()
            NSColor.controlAccentColor.setStroke()
            p.lineWidth = 2
            p.stroke()
        } else {
            NSColor.quaternaryLabelColor.setStroke()
            p.lineWidth = 1
            p.stroke()
        }
        if onStage {
            let dot = NSBezierPath(ovalIn: NSRect(x: bounds.maxX - 14, y: bounds.maxY - 14, width: 8, height: 8))
            NSColor.systemGreen.setFill()
            dot.fill()
        }
    }

    override func mouseDown(with event: NSEvent) { onToggle?() }
    override func accessibilityPerformPress() -> Bool { onToggle?(); return true }
}


private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
