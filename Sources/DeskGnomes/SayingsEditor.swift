import AppKit

/// Settings page for writing catchphrases: pick a character (or everyone), edit its lines,
/// try one out on the desktop. Every change is saved to the pack's sayings.toml right away.
@MainActor
final class SayingsPage: NSStackView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    /// A row of the left list: everyone in a pack (`skin` nil), or one character.
    private struct Who {
        let pack: String
        let skin: Skin?
        var key: String { skin?.id ?? "\(pack)/*" }
    }

    private weak var model: SettingsModel?
    private var whos: [Who] = []
    private var skinIDs: [String] = []
    private var files: [String: SayingsFile] = [:]
    private var fileErrors: [String: String] = [:]
    private var lines: [String] = []
    private let whoTable = NSTableView()
    private let lineTable = NSTableView()
    private let heading = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let addButton = NSButton(title: "Add Line", target: nil, action: nil)
    private let removeButton = NSButton(title: "Remove", target: nil, action: nil)
    private let sayButton = NSButton(title: "Say It 💬", target: nil, action: nil)
    private let showButton = NSButton(title: "Show File", target: nil, action: nil)

    init(model: SettingsModel) {
        self.model = model
        super.init(frame: .zero)
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        orientation = .vertical
        alignment = .leading
        spacing = 8

        let title = NSTextField(labelWithString: "What the characters say")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let explain = NSTextField(wrappingLabelWithString: "Pick someone, add their catchphrases and try them out with “Say It”: the character walks on and says the line. Lines under “Everyone” can come from any character. Changes are saved right away and the gnomes use them at once.")
        explain.textColor = .secondaryLabelColor
        explain.widthAnchor.constraint(equalToConstant: 640).isActive = true

        let whoColumn = NSTableColumn(identifier: .init("who"))
        whoColumn.width = 180
        whoTable.addTableColumn(whoColumn)
        whoTable.headerView = nil
        whoTable.rowHeight = 26
        whoTable.dataSource = self
        whoTable.delegate = self
        whoTable.allowsEmptySelection = false
        whoTable.style = .sourceList
        let whoScroll = scroll(whoTable, width: 200)

        let lineColumn = NSTableColumn(identifier: .init("line"))
        lineColumn.width = 400
        lineTable.addTableColumn(lineColumn)
        lineTable.headerView = nil
        lineTable.rowHeight = 24
        lineTable.usesAlternatingRowBackgroundColors = true
        lineTable.allowsMultipleSelection = true
        lineTable.dataSource = self
        lineTable.delegate = self
        lineTable.target = self
        lineTable.doubleAction = #selector(editClicked)
        let lineScroll = scroll(lineTable, width: 424)

        heading.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        for (b, a) in [(addButton, #selector(addLine)), (removeButton, #selector(removeLines)),
                       (sayButton, #selector(sayIt)), (showButton, #selector(showFile))] {
            b.target = self
            b.action = a
        }
        addButton.keyEquivalent = "\r"
        addButton.toolTip = "Add a line (Return). Double-click a line to change it."
        removeButton.toolTip = "Remove the selected lines"
        sayButton.toolTip = "The character says the selected line on the desktop now (a random one if none is selected)"
        let buttons = NSStackView(views: [addButton, removeButton, sayButton])
        buttons.spacing = 8
        let right = NSStackView(views: [heading, lineScroll, buttons])
        right.orientation = .vertical
        right.alignment = .leading
        right.spacing = 6

        let columns = NSStackView(views: [whoScroll, right])
        columns.alignment = .top
        columns.spacing = 16

        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.widthAnchor.constraint(equalToConstant: 540).isActive = true
        let footer = NSStackView(views: [status, showButton])
        footer.alignment = .centerY
        footer.spacing = 8

        for v in [title, explain, columns, footer] { addArrangedSubview(v) }
        setCustomSpacing(2, after: title)
        setCustomSpacing(12, after: explain)
    }

    private func scroll(_ table: NSTableView, width: CGFloat) -> NSScrollView {
        let s = NSScrollView()
        s.documentView = table
        s.hasVerticalScroller = true
        s.borderType = .bezelBorder
        s.translatesAutoresizingMaskIntoConstraints = false
        s.widthAnchor.constraint(equalToConstant: width).isActive = true
        s.heightAnchor.constraint(equalToConstant: 300).isActive = true
        return s
    }

    // MARK: Data

    /// Cheap check on every settings refresh: only a changed set of characters rebuilds the list.
    func refresh() {
        guard let model, model.skins.map(\.id) != skinIDs else { return }
        reloadFromDisk()
    }

    /// Read the sayings files again (they may have been edited by hand) and rebuild both lists.
    func reloadFromDisk() {
        guard let model else { return }
        let selected = whoTable.selectedRow >= 0 && whoTable.selectedRow < whos.count ? whos[whoTable.selectedRow].key : nil
        skinIDs = model.skins.map(\.id)
        files = [:]
        fileErrors = [:]
        whos = []
        var packs: [(String, URL)] = []
        for s in model.skins where !packs.contains(where: { $0.0 == s.pack }) { packs.append((s.pack, s.packDir)) }
        for (pack, dir) in packs {
            do {
                files[pack] = try SayingsFile.load(packDir: dir)
            } catch {
                fileErrors[pack] = error.localizedDescription
            }
            whos.append(Who(pack: pack, skin: nil))
            whos += model.skins.filter { $0.pack == pack }.map { Who(pack: pack, skin: $0) }
        }
        whoTable.reloadData()
        let row = whos.firstIndex { $0.key == selected } ?? (whos.count > 1 ? 1 : 0)
        if !whos.isEmpty { whoTable.selectRowIndexes([row], byExtendingSelection: false) }
        showLines()
    }

    private var current: Who? {
        let r = whoTable.selectedRow
        return r >= 0 && r < whos.count ? whos[r] : nil
    }

    private func linesOf(_ w: Who) -> [String] {
        guard let f = files[w.pack] else { return [] }
        return w.skin.map { f.characters[$0.name] ?? [] } ?? f.all
    }

    private func showLines() {
        guard let w = current else {
            lines = []
            lineTable.reloadData()
            heading.stringValue = ""
            status.stringValue = "No character pack installed."
            [addButton, removeButton, sayButton, showButton].forEach { $0.isEnabled = false }
            return
        }
        lines = linesOf(w)
        lineTable.reloadData()
        // What the character says besides its own lines: those for everyone and those of its groups.
        let shared = w.skin.flatMap { files[w.pack]?.sharedLines(for: $0.name).count } ?? 0
        let forEveryone = shared == 1 ? "one shared line" : "\(shared) shared lines"
        if let s = w.skin {
            heading.stringValue = lines.isEmpty
                ? "\(s.displayName) has no catchphrase yet. Add one!" + (shared > 0 ? " (Until then: \(forEveryone).)" : "")
                : "\(s.displayName)’s lines" + (shared > 0 ? ", plus \(forEveryone)" : "")
        } else {
            heading.stringValue = "Lines anyone may say"
        }
        let error = fileErrors[w.pack]
        addButton.isEnabled = error == nil
        sayButton.isEnabled = !(lines.isEmpty && (w.skin?.sayings.isEmpty ?? true))
        updateRemove()
        showButton.isEnabled = true
        if let error {
            status.stringValue = "Can't edit: \(error)"
            status.textColor = .systemRed
        } else if let dir = w.skin?.packDir ?? model?.skins.first(where: { $0.pack == w.pack })?.packDir {
            status.stringValue = "Saved in \(tilde(SayingsFile.url(packDir: dir).path))."
                + (PackLoader.isInstalled(dir) ? " Your lines stay when you install a newer version of the pack." : "")
                + " To share them, send the file to whoever looks after the pack."
            status.textColor = .secondaryLabelColor
        }
    }

    private func updateRemove() {
        removeButton.isEnabled = fileErrors[current?.pack ?? ""] == nil && !lineTable.selectedRowIndexes.isEmpty
    }

    private func tilde(_ p: String) -> String {
        let home = NSHomeDirectory()
        return p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
    }

    /// Write the current lines into the file and save it.
    private func commit() {
        guard let w = current, var f = files[w.pack], fileErrors[w.pack] == nil, let model else { return }
        let clean = lines.map { $0.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if let s = w.skin { f.characters[s.name] = clean } else { f.all = clean }
        do {
            _ = try model.saveSayings(f, pack: w.pack)
            files[w.pack] = f
        } catch {
            status.stringValue = "Could not save: \(error.localizedDescription)"
            status.textColor = .systemRed
            return
        }
        let selected = whoTable.selectedRowIndexes
        whoTable.reloadData()
        whoTable.selectRowIndexes(selected, byExtendingSelection: false)
        showLines()
    }

    // MARK: Actions

    @objc private func addLine() {
        guard current != nil else { return }
        window?.makeFirstResponder(nil)   // finish an edit in progress first
        lines.append("")
        lineTable.reloadData()
        let row = lines.count - 1
        lineTable.selectRowIndexes([row], byExtendingSelection: false)
        lineTable.scrollRowToVisible(row)
        lineTable.editColumn(0, row: row, with: nil, select: true)
    }

    @objc private func editClicked() {
        let row = lineTable.clickedRow
        guard row >= 0, row < lines.count, fileErrors[current?.pack ?? ""] == nil else { return }
        lineTable.editColumn(0, row: row, with: nil, select: true)
    }

    @objc private func removeLines() {
        window?.makeFirstResponder(nil)
        let rows = lineTable.selectedRowIndexes
        guard !rows.isEmpty else { return }
        lines = lines.enumerated().filter { !rows.contains($0.offset) }.map(\.element)
        commit()
    }

    @objc private func sayIt() {
        guard let w = current else { return }
        window?.makeFirstResponder(nil)
        let picked = lineTable.selectedRowIndexes.first.flatMap { $0 < lines.count ? lines[$0] : nil }
        let pool = lines.isEmpty ? (w.skin?.sayings ?? []) : lines
        guard let text = (picked?.isEmpty == false ? picked : nil) ?? pool.filter({ !$0.isEmpty }).randomElement() else { return }
        model?.trySaying(text, skinID: w.skin?.id)
    }

    @objc private func showFile() {
        guard let w = current, let dir = model?.skins.first(where: { $0.pack == w.pack })?.packDir else { return }
        let url = SayingsFile.url(packDir: dir)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(dir)
        }
    }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === whoTable ? whos.count : lines.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === whoTable {
            let w = whos[row]
            let cell = NSTableCellView()
            let icon = NSImageView()
            icon.image = w.skin?.icon(size: 20) ?? NSImage(systemSymbolName: "person.3.fill", accessibilityDescription: "Everyone")
            let multiPack = Set(whos.map(\.pack)).count > 1
            let name = NSTextField(labelWithString: w.skin?.displayName ?? (multiPack ? "Everyone · \(w.pack)" : "Everyone"))
            name.lineBreakMode = .byTruncatingTail
            if w.skin == nil { name.font = .boldSystemFont(ofSize: NSFont.systemFontSize) }
            let n = linesOf(w).count
            let count = NSTextField(labelWithString: n > 0 ? "\(n)" : "")
            count.textColor = .secondaryLabelColor
            count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            let row = NSStackView(views: [icon, name, count])
            row.spacing = 6
            row.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
            cell.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                row.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -6),
                row.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            cell.setAccessibilityLabel("\(name.stringValue), \(n) lines")
            return cell
        }
        let f = NSTextField(string: lines[row])
        f.isBordered = false
        f.drawsBackground = false
        f.isEditable = fileErrors[current?.pack ?? ""] == nil
        f.lineBreakMode = .byTruncatingTail
        f.placeholderString = "New catchphrase"
        f.delegate = self
        f.toolTip = lines[row]
        return f
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let t = notification.object as? NSTableView else { return }
        if t === whoTable { showLines() } else { updateRemove() }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let f = obj.object as? NSTextField else { return }
        let row = lineTable.row(for: f)
        guard row >= 0, row < lines.count else { return }
        let text = f.stringValue.trimmingCharacters(in: .whitespaces)
        if text == lines[row] && !text.isEmpty { return }
        lines[row] = text
        commit()
    }
}

#if DEBUG
extension SayingsPage {
    /// DESK_GNOMES_SAYINGS_SELFTEST=1: drive the page like a user would (pick, add, type, remove, say) and print the results.
    func selfTest(done: @escaping () -> Void) {
        func log(_ s: String) { print("selftest: " + s); fflush(stdout) }
        guard let i = whos.firstIndex(where: { $0.skin?.name == "fatih" }) else { log("no fatih"); return done() }
        whoTable.selectRowIndexes([i], byExtendingSelection: false)
        log("selected \(heading.stringValue)")
        addLine()
        (window?.firstResponder as? NSTextView)?.insertText("Ich bin nicht \"Viktor\"!", replacementRange: NSRange(location: NSNotFound, length: 0))
        window?.makeFirstResponder(nil)
        log("after add: \(lines) skin=\(current?.skin?.sayings ?? [])")
        addLine()
        (window?.firstResponder as? NSTextView)?.insertText("Zweite Zeile", replacementRange: NSRange(location: NSNotFound, length: 0))
        window?.makeFirstResponder(nil)
        addLine()
        window?.makeFirstResponder(nil)   // left empty: dropped
        log("after 2 more: \(lines)")
        lineTable.selectRowIndexes([1], byExtendingSelection: false)
        removeLines()
        log("after remove: \(lines)")
        lineTable.selectRowIndexes([0], byExtendingSelection: false)
        sayIt()
        log("said it")
        whoTable.selectRowIndexes([0], byExtendingSelection: false)
        log("everyone: \(heading.stringValue) \(lines)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { done() }
    }
}
#endif
