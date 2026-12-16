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
        let outroStart = max(intro, frames - outro)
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
    let frameW: Int
    let frameH: Int
    let anchorX: CGFloat
    let anchorY: CGFloat
    let scale: CGFloat
    private(set) var anims: [String: Anim] = [:]
    private(set) var extras: [String: Extra] = [:]
    let sayings: [String]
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
        frameW = toml["frame_width"]?.int ?? 32
        frameH = toml["frame_height"]?.int ?? 32
        let anchor = toml["anchor"]?.array?.compactMap(\.double) ?? []
        anchorX = CGFloat(anchor.count > 0 ? anchor[0] : Double(frameW) / 2)
        anchorY = CGFloat(anchor.count > 1 ? anchor[1] : Double(frameH - 1))
        scale = CGFloat(toml["scale"]?.double ?? 2)
        self.sayings = sayings(name)

        let maxFrames = img.width / frameW
        for (k, v) in toml["animations"]?.table ?? [:] {
            guard let row = v["row"]?.int else { continue }
            anims[k] = Anim(row: row, frames: min(maxFrames, v["frames"]?.int ?? 1), ms: v["ms"]?.double ?? 150)
        }
        for (k, v) in toml["extras"]?.table ?? [:] {
            guard let row = v["row"]?.int else { continue }
            let loops: ClosedRange<Int>
            if let a = v["loops"]?.array?.compactMap(\.int), a.count == 2 {
                loops = min(a[0], a[1])...max(a[0], a[1])
            } else {
                let n = v["loops"]?.int ?? 1
                loops = n...n
            }
            var prop: Prop?
            if let p = v["prop"]?.table {
                let d = p["distance"]?.array?.compactMap(\.double) ?? [250, 450]
                prop = Prop(kind: p["kind"]?.string ?? "ball",
                            frame: p["frame"]?.int ?? 0,
                            distance: min(d.first ?? 250, d.last ?? 450)...max(d.first ?? 250, d.last ?? 450),
                            speed: p["speed"]?.double ?? 160)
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

    static func packDirs(extra: [URL]) -> [URL] {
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
        for dir in packDirs(extra: extra) {
            let name = packName(dir)
            if let enabled, !enabled.contains(name), !extra.contains(dir) { continue }
            let r = load(pack: dir, name: name)
            skins += r.skins
            errors += r.errors
        }
        return (skins, errors)
    }

    static func load(pack dir: URL, name: String) -> (skins: [Skin], errors: [String]) {
        var errors: [String] = []
        var common: [String] = []
        var perChar: [String: [String]] = [:]
        do {
            let s = try TOMLParser.parse(file: dir.appendingPathComponent("sayings.toml"))
            common = s["all"]?.array?.compactMap(\.string) ?? []
            for (k, v) in s["characters"]?.table ?? [:] { perChar[k] = v.array?.compactMap(\.string) ?? [] }
        } catch {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("sayings.toml").path) {
                errors.append("\(error)")
            }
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
                                      sayings: { (common + (perChar[$0] ?? [])).filter { !$0.isEmpty } },
                                      sideViews: sideViews))
            } catch {
                errors.append("\(error)")
            }
        }
        return (skins, errors)
    }

    /// Copy a pack folder (or a .zip containing one, e.g. a GitLab "Download source code" archive)
    /// into the packs directory. Returns the installed pack name.
    static func install(from source: URL) throws -> String {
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
        guard let packDir = findPack(in: dir, depth: 3) else {
            throw TOMLError(description: "\(source.lastPathComponent) contains no desk-gnomes pack (no skins folder)")
        }
        let name = packName(packDir)
        try fm.createDirectory(at: packsDir, withIntermediateDirectories: true)
        let dest = packsDir.appendingPathComponent(name)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.copyItem(at: packDir, to: dest)
        return name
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
