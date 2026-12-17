import AppKit

enum EndKind {
    /// Something blocks the way: a screen edge or a window in front. Turn around (or climb).
    case wall
    /// The surface ends with a drop: the gnome may walk off and fall.
    case edge
    /// The surface continues on another screen.
    case open
}

/// A horizontal line gnomes can stand on, in global Cocoa coordinates (origin bottom left).
struct Segment {
    var x0: CGFloat
    var x1: CGFloat
    var y: CGFloat
    /// Window number, or a negative id for a screen floor.
    var wid: Int
    var leftKind: EndKind
    var rightKind: EndKind
    /// Left edge of the window the segment belongs to, so gnomes ride along when it moves.
    var winMinX: CGFloat

    func contains(_ x: CGFloat, tolerance: CGFloat = 0) -> Bool {
        x >= x0 - tolerance && x <= x1 + tolerance
    }
}

/// Screen floors and the visible top edges of other apps' windows.
@MainActor
final class World {
    private(set) var segments: [Segment] = []
    private(set) var screens: [CGRect] = []   // full frames
    private(set) var visible: [CGRect] = []   // walkable: below the menu bar, down to the screen's bottom edge
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let dock = DockProbe()

    func refresh() {
        let all = NSScreen.screens
        screens = all.map(\.frame)
        let raw = all.map(\.visibleFrame)
        guard let primaryH = all.first?.frame.maxY else { visible = raw; segments = []; return }

        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var rects: [(wid: Int, rect: CGRect)] = []
        for w in info {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? Int32, pid != ownPID,
                  let wid = w[kCGWindowNumber as String] as? Int,
                  let bd = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: bd)
            else { continue }
            if let a = w[kCGWindowAlpha as String] as? Double, a < 0.1 { continue }
            if r.width < 120 || r.height < 60 { continue }
            // CoreGraphics uses a top-left origin on the primary screen.
            rects.append((wid, CGRect(x: r.minX, y: primaryH - r.maxY, width: r.width, height: r.height)))
        }
        // visibleFrame keeps the Dock's strip even while a full-screen app hides the Dock.
        let fullScreen = Self.fullScreenIndices(screens: screens, visible: raw, windows: rects.map(\.rect))
        // The Dock's presence shows in visibleFrame: the strip it reserves. (Its windows are not in the
        // window list on every macOS version.) Gnomes may use the parts of the strip beside a bottom Dock.
        visible = raw.enumerated().map { idx, vf in
            let f = screens[idx]
            if fullScreen.contains(idx) { return CGRect(x: f.minX, y: f.minY, width: f.width, height: vf.maxY - f.minY) }
            if vf.minX > f.minX + 1 || vf.maxX < f.maxX - 1 { return vf }   // Dock at the side
            return CGRect(x: f.minX, y: f.minY, width: f.width, height: vf.maxY - f.minY)
        }

        var segs: [Segment] = []
        for (idx, vf) in visible.enumerated() {
            let f = screens[idx]
            // Walk over to a touching screen only if its floor is level or lower; a higher floor is a wall.
            func neighbor(_ touches: (CGRect) -> Bool) -> EndKind {
                for (j, g) in screens.enumerated() where j != idx && touches(g) && g.maxY > vf.minY && g.minY <= vf.minY {
                    if visible[j].minY <= vf.minY + 1 { return .open }
                }
                return .wall
            }
            let left = neighbor { abs($0.maxX - f.minX) < 2 }
            let right = neighbor { abs($0.minX - f.maxX) < 2 }
            func floor(_ x0: CGFloat, _ x1: CGFloat, y: CGFloat, _ l: EndKind, _ r: EndKind) -> Segment {
                Segment(x0: x0, x1: x1, y: y, wid: -(idx + 1), leftKind: l, rightKind: r, winMinX: x0)
            }
            let dockTop = fullScreen.contains(idx) ? vf.minY : raw[idx].minY
            guard dockTop > vf.minY + 8 else {
                segs.append(floor(vf.minX, vf.maxX, y: vf.minY, left, right))
                continue
            }
            // A bottom Dock is centred: floor on both sides of it, and its top is a platform.
            let half = dock.estimatedLength() / 2
            let d0 = f.midX - half, d1 = f.midX + half
            if d0 - vf.minX < 64 {
                segs.append(floor(vf.minX, vf.maxX, y: dockTop, left, right))   // the Dock fills the screen
            } else {
                segs.append(floor(vf.minX, d0, y: vf.minY, left, .wall))
                segs.append(floor(d1, vf.maxX, y: vf.minY, .wall, right))
                segs.append(Segment(x0: d0, x1: d1, y: dockTop, wid: -(1001 + idx),
                                    leftKind: .edge, rightKind: .edge, winMinX: d0))
            }
        }

        // The list is ordered front to back: cut each window's top edge where a window in front covers it.
        for (k, (wid, r)) in rects.enumerated() {
            let top = r.maxY
            // Need head room below the menu bar, and the edge must be on some screen.
            guard visible.contains(where: { top >= $0.minY + 20 && top <= $0.maxY - 40 && r.maxX > $0.minX && r.minX < $0.maxX }) else { continue }
            var parts = [Segment(x0: r.minX, x1: r.maxX, y: top, wid: wid, leftKind: .edge, rightKind: .edge, winMinX: r.minX)]
            for front in rects[..<k] where front.rect.minY < top && front.rect.maxY > top + 1 {
                parts = Self.subtract(parts, front.rect.minX, front.rect.maxX)
                if parts.isEmpty { break }
            }
            segs += parts.filter { $0.x1 - $0.x0 >= 32 }
        }
        segments = segs
    }

    /// Screens showing a full-screen app: a window covers the whole width, from the bottom edge up to
    /// (at least) the menu bar. A zoomed window stops above the Dock, so it does not count, and with the
    /// Dock hidden there is no Dock floor to drop anyway. On screens with a notch, full-screen windows
    /// end below it, i.e. about where the menu bar ends.
    nonisolated static func fullScreenIndices(screens: [CGRect], visible: [CGRect], windows: [CGRect]) -> Set<Int> {
        var out: Set<Int> = []
        for (i, f) in screens.enumerated() where i < visible.count {
            if windows.contains(where: { $0.minX <= f.minX + 1 && $0.maxX >= f.maxX - 1
                                         && $0.minY <= f.minY + 1 && $0.maxY >= visible[i].maxY - 4 }) {
                out.insert(i)
            }
        }
        return out
    }

    private static func subtract(_ parts: [Segment], _ a: CGFloat, _ b: CGFloat) -> [Segment] {
        var out: [Segment] = []
        for p in parts {
            if b <= p.x0 || a >= p.x1 { out.append(p); continue }
            if a > p.x0 {
                var l = p
                l.x1 = a
                l.rightKind = .wall
                out.append(l)
            }
            if b < p.x1 {
                var r = p
                r.x0 = b
                r.leftKind = .wall
                out.append(r)
            }
        }
        return out
    }

    /// Visible frame of the screen containing the point, or the nearest one.
    func visibleFrame(at p: CGPoint) -> CGRect {
        if let i = screens.firstIndex(where: { $0.contains(p) }) { return visible[i] }
        var best = visible.first ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var bestD = CGFloat.infinity
        for (i, f) in screens.enumerated() {
            let dx = max(f.minX - p.x, 0, p.x - f.maxX)
            let dy = max(f.minY - p.y, 0, p.y - f.maxY)
            let d = dx * dx + dy * dy
            if d < bestD { bestD = d; best = visible[i] }
        }
        return best
    }

    func segments(of wid: Int) -> [Segment] { segments.filter { $0.wid == wid } }

    /// The highest surface crossed when moving down from y0 to y1 at x.
    func landing(x: CGFloat, from y0: CGFloat, to y1: CGFloat) -> Segment? {
        var best: Segment?
        for s in segments where s.contains(x) && y0 >= s.y - 0.5 && y1 <= s.y {
            if best == nil || s.y > best!.y { best = s }
        }
        return best
    }

    /// Any surface at (about) this height under x, other than `excluding`.
    func surface(at x: CGFloat, y: CGFloat, excluding: Segment? = nil) -> Segment? {
        segments.first { s in
            abs(s.y - y) < 3 && s.contains(x) && !(excluding.map { $0.wid == s.wid && $0.x0 == s.x0 } ?? false)
        }
    }

    /// The screen floor (or Dock) under x on the screen with this walkable frame.
    func floor(x: CGFloat, in vf: CGRect) -> Segment? {
        segments.filter { $0.wid < 0 && $0.contains(x) && $0.y >= vf.minY - 1 && $0.y < vf.midY }
            .max { $0.y < $1.y }
    }

    var lowestFloor: CGFloat { visible.map(\.minY).min() ?? 0 }
}

/// What can be told about the Dock without Accessibility access.
@MainActor
final class DockProbe {
    private var length: CGFloat = 0
    private var measured = Date.distantPast

    /// Rough length of the Dock along the screen edge, from its settings and the running apps.
    func estimatedLength() -> CGFloat {
        if Date().timeIntervalSince(measured) < 2 { return length }
        measured = Date()
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        func value(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, domain) }
        func tiles(_ key: String) -> [[String: Any]] { value(key) as? [[String: Any]] ?? [] }
        func ids(_ list: [[String: Any]]) -> Set<String> {
            Set(list.compactMap { ($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String })
        }
        let tile = CGFloat((value("tilesize") as? NSNumber)?.doubleValue ?? 48)
        let apps = tiles("persistent-apps")
        let pinned = ids(apps).union(["com.apple.finder"])
        let running = Set(NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier)).subtracting(pinned)
        // Unpinned running apps, topped up to three with recently used ones.
        var extra = running.count
        if (value("show-recents") as? Bool) ?? true {
            extra = max(extra, min(3, running.union(ids(tiles("recent-apps")).subtracting(pinned)).count))
        }
        let count = CGFloat(1 + apps.count + extra + tiles("persistent-others").count + 1)   // plus Finder and Trash
        let separators: CGFloat = extra > 0 ? 2 : 1
        length = count * tile * 1.12 + separators * tile * 0.35 + tile * 0.3
        return length
    }
}
