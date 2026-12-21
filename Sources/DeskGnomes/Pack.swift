import AppKit

struct Anim {
    let row: Int
    let frames: Int
    let ms: Double
}

struct Prop {
    let kind: String
    /// 0-based frame index within the row at which the prop is released.
    let frame: Int
    /// Distance in points.
    let distance: ClosedRange<Double>
    /// Speed in points per second.
    let speed: Double
}

struct Extra {
    let name: String
    let row: Int
    let frames: Int
    let ms: Double
    let intro: Int
    let outro: Int
    let loops: ClosedRange<Int>
    let weight: Double
    /// "idle", "walk" or "edge".
    let when: String
    /// Side-view actions face right in the sheet and are mirrored when walking left.
    let sideView: Bool
    let prop: Prop?

    /// Frame indices to play: intro once, loop part repeated, outro once.
    func sequence() -> [Int] {
        let frames = max(1, frames)
        let intro = min(max(0, intro), frames)
        let outroStart = min(frames, max(intro, frames - max(0, outro)))
        let loopFrames = Array(intro..<outroStart)
        let n = Int.random(in: loops)
        var out = Array(0..<intro)
        for _ in 0..<max(1, n) { out += loopFrames }
        out += Array(outroStart..<frames)
        return out.isEmpty ? [0] : out
    }
}

final class Skin {
    let pack: String
    let name: String
    var id: String { "\(pack)/\(name)" }
    /// Name for menus and labels: "benny" → "Benny"; names with capitals stay as they are.
    var displayName: String { name == name.lowercased() ? name.prefix(1).uppercased() + name.dropFirst() : name }
    let frameW: Int
    let frameH: Int
    let anchorX: CGFloat
    let anchorY: CGFloat
    let scale: CGFloat
    private(set) var anims: [String: Anim] = [:]
    private(set) var extras: [String: Extra] = [:]
    /// Lines for speech bubbles: the pack's shared ones plus the character's own. The sayings editor updates them in place.
    var sayings: [String]
    /// The pack folder this character comes from.
    let packDir: URL
    /// GitLab username of the person behind the character (`gitlab = "..."` in skin.toml), if the pack says.
    let gitlabUser: String?
    private let sheet: CGImage
    private var cache: [Int: CGImage] = [:]

    init(dir: URL, pack: String, sayings: (String) -> [String], sideViews: Set<String>) throws {
        let toml = try TOMLParser.parse(file: dir.appendingPathComponent("skin.toml"))
        let sheetURL = dir.appendingPathComponent("sheet.png")
        guard let src = CGImageSourceCreateWithURL(sheetURL as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { throw TOMLError(description: "\(sheetURL.path): cannot read image") }
        sheet = img
        self.pack = pack
        name = toml["name"]?.string ?? dir.lastPathComponent
        frameW = max(1, toml["frame_width"]?.int ?? 32)
        frameH = max(1, toml["frame_height"]?.int ?? 32)
        let anchor = toml["anchor"]?.array?.compactMap(\.double) ?? []
        anchorX = CGFloat(anchor.count > 0 ? anchor[0] : Double(frameW) / 2)
        anchorY = CGFloat(anchor.count > 1 ? anchor[1] : Double(frameH - 1))
        scale = CGFloat(min(8, max(1, toml["scale"]?.double ?? 2)))
        self.sayings = sayings(name)
        packDir = dir.deletingLastPathComponent().deletingLastPathComponent()
        gitlabUser = toml["gitlab"]?.string.flatMap { $0.isEmpty ? nil : $0 }

        let maxFrames = img.width / frameW
        for (k, v) in toml["animations"]?.table ?? [:] {
            guard let row = v["row"]?.int else { continue }
            anims[k] = Anim(row: row, frames: min(maxFrames, v["frames"]?.int ?? 1), ms: v["ms"]?.double ?? 150)
        }
        for (k, v) in toml["extras"]?.table ?? [:] {
            guard let row = v["row"]?.int else { continue }
            let loops: ClosedRange<Int>
            if let a = v["loops"]?.array?.compactMap(\.int), a.count == 2 {
                loops = max(1, min(a[0], a[1]))...max(1, a[0], a[1])
            } else {
                let n = max(1, v["loops"]?.int ?? 1)
                loops = n...n
            }
            var prop: Prop?
            if let p = v["prop"]?.table {
                let d = (p["distance"]?.array?.compactMap(\.double) ?? [250, 450]).map { min(5000, max(0, $0)) }
                let lo = d.first ?? 250, hi = d.last ?? 450
                prop = Prop(kind: p["kind"]?.string ?? "ball",
                            frame: p["frame"]?.int ?? 0,
                            distance: min(lo, hi)...max(lo, hi),
                            speed: min(2000, max(10, p["speed"]?.double ?? 160)))
            }
            let when = v["when"]?.string ?? "idle"
            extras[k] = Extra(name: k, row: row,
                              frames: min(maxFrames, v["frames"]?.int ?? 4),
                              ms: v["ms"]?.double ?? 150,
                              intro: v["intro"]?.int ?? 0,
                              outro: v["outro"]?.int ?? 0,
                              loops: loops,
                              weight: v["weight"]?.double ?? 1,
                              when: when,
                              sideView: sideViews.contains(k) || when == "walk" || when == "edge",
                              prop: prop)
        }
    }

    func frame(row: Int, index: Int) -> CGImage? {
        let key = row * 1000 + index
        if let c = cache[key] { return c }
        let rect = CGRect(x: index * frameW, y: row * frameH, width: frameW, height: frameH)
        guard rect.maxX <= CGFloat(sheet.width), rect.maxY <= CGFloat(sheet.height),
              let img = sheet.cropping(to: rect) else { return nil }
        cache[key] = img
        return img
    }

    /// First frame of the idle animation, for menus.
    func icon(size: CGFloat) -> NSImage? {
        guard let img = frame(row: anims["idle"]?.row ?? 0, index: 0) else { return nil }
        let out = NSImage(size: NSSize(width: size, height: size))
        out.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .none
        NSGraphicsContext.current?.cgContext.draw(img, in: CGRect(x: 0, y: 0, width: size, height: size))
        out.unlockFocus()
        return out
    }
}

enum PackLoader {
    static var configDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/desk-gnomes")
    }

    static var packsDir: URL { configDir.appendingPathComponent("packs") }

    /// Pack names enabled in config.toml, or nil for all (`packs = "all"` or no config).
    static func enabledPacks() -> Set<String>? {
        let url = configDir.appendingPathComponent("config.toml")
        guard let toml = try? TOMLParser.parse(file: url), let packs = toml["packs"] else { return nil }
        if let list = packs.array { return Set(list.compactMap(\.string)) }
        return nil
    }

    private static func packDirs(extra: [URL]) -> [URL] {
        let fm = FileManager.default
        var dirs = (try? fm.contentsOfDirectory(at: packsDir, includingPropertiesForKeys: nil))?
            .filter { isPack($0) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        dirs += extra
        return dirs
    }

    static func isPack(_ dir: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("skins").path, isDirectory: &isDir) && isDir.boolValue
    }

    static func packName(_ dir: URL) -> String {
        let toml = try? TOMLParser.parse(file: dir.appendingPathComponent("pack.toml"))
        return toml?["name"]?.string ?? dir.lastPathComponent
    }

    static func loadAll(extra: [URL]) -> (skins: [Skin], errors: [String]) {
        let enabled = enabledPacks()
        var skins: [Skin] = []
        var errors: [String] = []
        var seen: Set<String> = []
        // --pack folders first, so a folder given on the command line wins over an installed copy.
        for dir in extra + packDirs(extra: []) {
            let name = packName(dir)
            if let enabled, !enabled.contains(name), !extra.contains(dir) { continue }
            let r = load(pack: dir, name: name)
            for s in r.skins where !seen.contains(s.id) {
                seen.insert(s.id)
                skins.append(s)
            }
            errors += r.errors
        }
        return (skins, errors)
    }

    static func load(pack dir: URL, name: String) -> (skins: [Skin], errors: [String]) {
        var errors: [String] = []
        var sayings = SayingsFile()
        do {
            sayings = try SayingsFile.load(packDir: dir)
            for g in sayings.unknownGroups() {
                errors.append("\(SayingsFile.url(packDir: dir).path): \(g) is not a group in pack.toml; its lines are not used")
            }
        } catch {
            errors.append("\(error)")
        }
        var sideViews: Set<String> = []
        if let actions = try? TOMLParser.parse(file: dir.appendingPathComponent("actions.toml")) {
            for (k, v) in actions where v["view"]?.string == "side" { sideViews.insert(k) }
        }
        let skinsDir = dir.appendingPathComponent("skins")
        let subdirs = (try? FileManager.default.contentsOfDirectory(at: skinsDir, includingPropertiesForKeys: nil)) ?? []
        var skins: [Skin] = []
        for sub in subdirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard FileManager.default.fileExists(atPath: sub.appendingPathComponent("skin.toml").path) else { continue }
            do {
                skins.append(try Skin(dir: sub, pack: name,
                                      sayings: { sayings.lines(for: $0) },
                                      sideViews: sideViews))
            } catch {
                errors.append("\(error)")
            }
        }
        return (skins, errors)
    }

    /// Copy a pack folder (or a .zip containing one, e.g. a GitLab "Download source code" archive)
    /// into the packs directory. Returns the installed pack name.
    static func install(from source: URL) throws -> (name: String, keptSayings: Int) {
        let fm = FileManager.default
        var dir = source
        var tmp: URL?
        defer { if let tmp { try? fm.removeItem(at: tmp) } }
        if source.pathExtension.lowercased() == "zip" {
            let t = fm.temporaryDirectory.appendingPathComponent("desk-gnomes-\(UUID().uuidString)")
            try fm.createDirectory(at: t, withIntermediateDirectories: true)
            tmp = t
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", source.path, t.path]
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw TOMLError(description: "could not unpack \(source.lastPathComponent)") }
            dir = t
        }
        let packsRoot = packsDir.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        if source.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(packsRoot) {
            throw TOMLError(description: "this pack is already installed. To update it, choose the newly downloaded copy instead.")
        }
        guard let packDir = findPack(in: dir, depth: 3) else {
            throw TOMLError(description: "\(source.lastPathComponent) contains no desk-gnomes pack (no skins folder)")
        }
        if let e = fm.enumerator(at: packDir, includingPropertiesForKeys: [.isSymbolicLinkKey]) {
            for case let u as URL in e where (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                throw TOMLError(description: "the pack contains a symbolic link (\(u.lastPathComponent)); refusing to install it")
            }
        }
        let name = packName(packDir)
        guard isSafeName(name) else {
            throw TOMLError(description: "the pack name “\(name)” may only contain letters, digits, “.”, “_” and “-”")
        }
        try fm.createDirectory(at: packsDir, withIntermediateDirectories: true)
        let dest = packsDir.appendingPathComponent(name, isDirectory: true)
        guard dest.standardizedFileURL.deletingLastPathComponent().path == packsDir.standardizedFileURL.path else {
            throw TOMLError(description: "invalid pack name “\(name)”")
        }
        // Copy next to the target first, so a failed copy never leaves the old pack deleted.
        let staging = packsDir.appendingPathComponent(".installing-\(UUID().uuidString)", isDirectory: true)
        try fm.copyItem(at: packDir, to: staging)
        let kept: Int
        do {
            // Losing the own lines is better than failing the update over an unreadable copy.
            kept = (try? keepOwnSayings(in: staging, pack: name)) ?? 0
            if fm.fileExists(atPath: dest.path) {
                _ = try fm.replaceItemAt(dest, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: dest)
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        return (name, kept)
    }

    /// Where the sayings editor keeps a copy of each pack's sayings.toml, so a pack update does not lose them.
    static var ownSayingsDir: URL { configDir.appendingPathComponent("own-sayings") }

    static func isInstalled(_ dir: URL) -> Bool {
        dir.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent().path
            == packsDir.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func rememberSayings(_ file: SayingsFile, pack: String) throws {
        guard isSafeName(pack) else { return }
        try FileManager.default.createDirectory(at: ownSayingsDir, withIntermediateDirectories: true)
        try file.render().write(to: ownSayingsDir.appendingPathComponent("\(pack).toml"), atomically: true, encoding: .utf8)
    }

    /// Add the lines written in the sayings editor that the new copy of the pack lacks. Returns how many.
    private static func keepOwnSayings(in dir: URL, pack: String) throws -> Int {
        let own = ownSayingsDir.appendingPathComponent("\(pack).toml")
        guard FileManager.default.fileExists(atPath: own.path) else { return 0 }
        let mine = try SayingsFile.load(file: own)
        var file = try SayingsFile.load(packDir: dir)
        let added = file.merge(mine)
        if added > 0 { try file.save(packDir: dir) }
        return added
    }

    /// Pack names become folder names under packsDir: no path separators, no "." or "..".
    static func isSafeName(_ name: String) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return !name.isEmpty && name.count <= 64 && name != "." && name != ".."
            && !name.hasPrefix(".") && name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func findPack(in dir: URL, depth: Int) -> URL? {
        if isPack(dir) { return dir }
        guard depth > 0 else { return nil }
        let subs = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for s in subs where s.lastPathComponent != "__MACOSX" && s.hasDirectoryPath {
            if let found = findPack(in: s, depth: depth - 1) { return found }
        }
        return nil
    }
}

/// A pack's sayings.toml, as the sayings editor reads and writes it: `all` for everyone and one list per character.
struct SayingsFile: Equatable {
    /// The comment lines at the top of the file, kept as they are.
    var header: [String] = ["# Sayings shown in a speech bubble now and then.",
                            "# [all] is shared by every character; [characters] adds per character."]
    var all: [String] = []
    var characters: [String: [String]] = [:]
    /// `[[shared]]` blocks: lines for some characters. `who` is a selector: "all", a name, "@group"
    /// (pack.toml `[groups]`), and "!name" / "!@group" to leave someone out.
    /// Read-only here: the editor does not change them, and `render` writes `sharedText`.
    var shared: [Shared] = []
    /// The [[shared]] blocks exactly as the file has them, so saving leaves their layout, comments and keys alone.
    var sharedText = ""
    /// The same for [[shared]] blocks that come after another table (after [characters]); they stay there.
    var sharedTail = ""
    /// `[groups]` of the pack's pack.toml, for "@group" in `who`. Not part of sayings.toml.
    var groups: [String: [String]] = [:]

    struct Shared: Equatable {
        var who: [String]
        var says: [String]
    }

    /// Whether the selector `who` picks the character `name`.
    func selects(_ who: [String], _ name: String) -> Bool {
        func hit(_ sel: String) -> Bool {
            if sel == "all" { return true }
            if sel.hasPrefix("@") { return groups[String(sel.dropFirst())]?.contains(name) ?? false }
            return sel == name
        }
        let out = who.filter { $0.hasPrefix("!") }.map { String($0.dropFirst()) }
        return who.contains { !$0.hasPrefix("!") && hit($0) } && !out.contains(where: hit)
    }

    /// "@group" names used in a `who` that pack.toml does not define (a typo, or pack.toml is unreadable).
    func unknownGroups() -> [String] {
        let used = shared.flatMap(\.who).map { $0.hasPrefix("!") ? String($0.dropFirst()) : $0 }
        return Set(used.filter { $0.hasPrefix("@") && groups[String($0.dropFirst())] == nil }).sorted()
    }

    static func url(packDir: URL) -> URL { packDir.appendingPathComponent("sayings.toml") }

    /// The pack's file, or an empty one if the pack has none.
    static func load(packDir: URL) throws -> SayingsFile {
        let u = url(packDir: packDir)
        guard FileManager.default.fileExists(atPath: u.path) else { return SayingsFile() }
        var f = try load(file: u)
        if let pack = try? TOMLParser.parse(file: packDir.appendingPathComponent("pack.toml")) {
            for (k, v) in pack["groups"]?.table ?? [:] { f.groups[k] = v.array?.compactMap(\.string) ?? [] }
        }
        return f
    }

    static func load(file: URL) throws -> SayingsFile {
        let text = try String(contentsOf: file, encoding: .utf8)
        let toml: [String: TOMLValue]
        do { toml = try TOMLParser.parse(text) } catch let e as TOMLError {
            throw TOMLError(description: "\(file.path): \(e.description)")
        }
        var f = SayingsFile()
        f.header = Array(text.components(separatedBy: "\n").prefix { $0.hasPrefix("#") })
        f.all = toml["all"]?.array?.compactMap(\.string) ?? []
        for (k, v) in toml["characters"]?.table ?? [:] { f.characters[k] = v.array?.compactMap(\.string) ?? [] }
        for v in toml["shared"]?.array ?? [] {
            f.shared.append(Shared(who: v["who"]?.array?.compactMap(\.string) ?? [],
                                   says: v["says"]?.array?.compactMap(\.string) ?? []))
        }
        // The lines from each "[[" header up to the next "[table]" header. Headers may be indented.
        var inBlock = false, afterTable = false
        var kept: [String] = [], tail: [String] = []
        for l in text.components(separatedBy: "\n") {
            let t = l.drop { $0 == " " || $0 == "\t" }
            if t.hasPrefix("[") {
                inBlock = t.hasPrefix("[[")
                if !inBlock { afterTable = true }
            }
            if inBlock { if afterTable { tail.append(l) } else { kept.append(l) } }
        }
        f.sharedText = kept.joined(separator: "\n").trimmingCharacters(in: .newlines)
        f.sharedTail = tail.joined(separator: "\n").trimmingCharacters(in: .newlines)
        return f
    }

    /// What a character says: the lines for everyone, those of its [[shared]] blocks, then its own.
    func lines(for name: String) -> [String] { sharedLines(for: name) + (characters[name] ?? []).filter { !$0.isEmpty } }

    /// The lines a character has without its own: those for everyone and those of its [[shared]] blocks.
    func sharedLines(for name: String) -> [String] {
        (all + shared.filter { selects($0.who, name) }.flatMap(\.says)).filter { !$0.isEmpty }
    }

    /// The file in the layout the mittwald pack uses, characters in alphabetical order.
    func render() -> String {
        var out = header.map { $0 + "\n" }.joined()
        out += "all = [\n" + all.map { "    \(Self.quote($0)),\n" }.joined() + "]\n\n"
        if !sharedText.isEmpty { out += sharedText + "\n\n" }
        out += "[characters]\n"
        for k in characters.keys.sorted() {
            out += "\(Self.key(k)) = [" + (characters[k] ?? []).map(Self.quote).joined(separator: ", ") + "]\n"
        }
        if !sharedTail.isEmpty { out += "\n" + sharedTail + "\n" }
        return out
    }

    @discardableResult
    func save(packDir: URL) throws -> URL {
        let u = Self.url(packDir: packDir)
        try render().write(to: u, atomically: true, encoding: .utf8)
        return u
    }

    /// Add the lines of `other` that are missing here, keeping their order. Returns how many were added.
    mutating func merge(_ other: SayingsFile) -> Int {
        var added = 0
        for l in other.all where !all.contains(l) { all.append(l); added += 1 }
        for (k, ls) in other.characters {
            var mine = characters[k] ?? []
            let moved = sharedLines(for: k)   // the pack may have moved a line into `all` or a [[shared]] block
            for l in ls where !mine.contains(l) && !moved.contains(l) { mine.append(l); added += 1 }
            characters[k] = mine
        }
        return added
    }

    static func quote(_ s: String) -> String {
        var o = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": o += "\\\""
            case "\\": o += "\\\\"
            case "\n": o += "\\n"
            case "\t": o += "\\t"
            default:
                if u.value < 0x20 || u.value == 0x7F { o += String(format: "\\u%04X", u.value) } else { o.unicodeScalars.append(u) }
            }
        }
        return o + "\""
    }

    private static func key(_ k: String) -> String {
        let bare = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        return !k.isEmpty && k.unicodeScalars.allSatisfy { bare.contains($0) } ? k : quote(k)
    }
}
