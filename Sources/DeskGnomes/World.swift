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
    private(set) var visible: [CGRect] = []   // without menu bar and Dock
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    func refresh() {
        let all = NSScreen.screens
        screens = all.map(\.frame)
        visible = all.map(\.visibleFrame)
        guard let primaryH = all.first?.frame.maxY else { segments = []; return }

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
            segs.append(Segment(x0: vf.minX, x1: vf.maxX, y: vf.minY, wid: -(idx + 1),
                                leftKind: left, rightKind: right, winMinX: vf.minX))
        }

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

    var lowestFloor: CGFloat { visible.map(\.minY).min() ?? 0 }
}
