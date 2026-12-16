import AppKit

@MainActor
enum Overlay {
    /// Keep gnome windows out of screenshots, recordings and screen sharing.
    static var hideFromCapture = true
}

/// Borderless, transparent, non-activating panel shown on all Spaces above normal windows.
@MainActor
func makeOverlayPanel(size: NSSize) -> NSPanel {
    let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                    styleMask: [.borderless, .nonactivatingPanel],
                    backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false
    p.level = .floating
    p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    p.isReleasedWhenClosed = false
    p.hidesOnDeactivate = false
    p.becomesKeyOnlyIfNeeded = true
    p.sharingType = Overlay.hideFromCapture ? .none : .readOnly
    return p
}

final class SpriteView: NSView {
    var image: CGImage? { didSet { if image !== oldValue { needsDisplay = true } } }
    var mirrored = false { didSet { if mirrored != oldValue { needsDisplay = true } } }
    weak var gnome: Gnome?

    override func draw(_ dirtyRect: NSRect) {
        guard let image, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .none
        if mirrored {
            ctx.translateBy(x: bounds.width, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
        ctx.draw(image, in: bounds)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { gnome?.mouseDown() }
    override func mouseDragged(with event: NSEvent) { gnome?.mouseDragged() }
    override func mouseUp(with event: NSEvent) { gnome?.mouseUp() }
}

/// Speech bubble above a gnome.
@MainActor
final class Bubble {
    let panel: NSPanel
    var remaining: Double
    private static let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let pad: CGFloat = 7
    private static let tail: CGFloat = 7

    /// With a URL the bubble is clickable and opens it.
    init(text: String, seconds: Double, url: URL? = nil) {
        remaining = seconds
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.black]
        let str = NSMutableAttributedString(string: text, attributes: attrs)
        if url != nil {
            str.append(NSAttributedString(string: " ↗", attributes: [.font: Self.font, .foregroundColor: NSColor.systemBlue]))
        }
        let bounds = str.boundingRect(with: NSSize(width: 220, height: 400), options: [.usesLineFragmentOrigin])
        let size = NSSize(width: ceil(bounds.width) + 2 * Self.pad, height: ceil(bounds.height) + 2 * Self.pad + Self.tail)
        panel = makeOverlayPanel(size: size)
        panel.ignoresMouseEvents = url == nil
        let view = BubbleView(text: str, pad: Self.pad, tail: Self.tail)
        if let url {
            view.toolTip = url.absoluteString
            view.onClick = { [weak self] in
                NSWorkspace.shared.open(url)
                self?.remaining = 0
            }
        }
        panel.contentView = view
    }

    func follow(centerX: CGFloat, top: CGFloat, within screen: CGRect) {
        let s = panel.frame.size
        var x = centerX - s.width / 2
        x = min(max(x, screen.minX + 2), screen.maxX - s.width - 2)
        let y = min(top, screen.maxY - s.height)
        let o = NSPoint(x: round(x), y: round(y))
        if panel.frame.origin != o { panel.setFrameOrigin(o) }
        (panel.contentView as? BubbleView)?.tailX = centerX - x
    }

    func close() { panel.close() }
}

private final class BubbleView: NSView {
    let text: NSAttributedString
    let pad: CGFloat
    let tail: CGFloat
    var tailX: CGFloat = 0 { didSet { if abs(tailX - oldValue) > 0.5 { needsDisplay = true } } }
    var onClick: (() -> Void)? {
        didSet {
            trackingAreas.forEach(removeTrackingArea)
            if onClick != nil {
                addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect],
                                               owner: self, userInfo: nil))
            }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func cursorUpdate(with event: NSEvent) {
        if onClick != nil { NSCursor.pointingHand.set() } else { super.cursorUpdate(with: event) }
    }

    init(text: NSAttributedString, pad: CGFloat, tail: CGFloat) {
        self.text = text
        self.pad = pad
        self.tail = tail
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let body = NSRect(x: 1, y: tail, width: bounds.width - 2, height: bounds.height - tail - 1)
        let path = NSBezierPath(roundedRect: body, xRadius: 6, yRadius: 6)
        let tx = min(max(tailX, body.minX + 10), body.maxX - 10)
        let t = NSBezierPath()
        t.move(to: NSPoint(x: tx - 5, y: tail + 1))
        t.line(to: NSPoint(x: tx, y: 1))
        t.line(to: NSPoint(x: tx + 5, y: tail + 1))
        t.close()
        path.append(t)
        NSColor.white.setFill()
        path.fill()
        NSColor.black.setStroke()
        path.lineWidth = 1.5
        path.stroke()
        NSColor.white.setFill()
        NSRect(x: tx - 4, y: tail - 0.5, width: 8, height: 2.5).fill()
        text.draw(with: NSRect(x: pad, y: tail + pad, width: bounds.width - 2 * pad, height: bounds.height - tail - 2 * pad),
                  options: [.usesLineFragmentOrigin])
    }
}

/// A small rolling ball released by an action prop.
@MainActor
final class Ball {
    let panel: NSPanel
    private var x: CGFloat
    private var y: CGFloat
    private var vx: CGFloat
    private var vy: CGFloat = 0
    private var remaining: CGFloat
    private var grounded = true
    private var fade: Double?
    private let r: CGFloat

    init(x: CGFloat, y: CGFloat, dir: CGFloat, prop: Prop, pixel: CGFloat) {
        self.x = x
        self.y = y
        vx = dir * CGFloat(prop.speed)
        remaining = CGFloat(Double.random(in: prop.distance))
        r = 1.5 * pixel
        panel = makeOverlayPanel(size: NSSize(width: 2 * r, height: 2 * r))
        panel.ignoresMouseEvents = true
        panel.contentView = BallView(frame: NSRect(x: 0, y: 0, width: 2 * r, height: 2 * r))
        place()
        panel.orderFrontRegardless()
    }

    /// Returns false when the ball is gone.
    func tick(_ dt: CGFloat, world: World, gravity: CGFloat) -> Bool {
        if let f = fade {
            let nf = f - Double(dt)
            if nf <= 0 { panel.close(); return false }
            fade = nf
            panel.alphaValue = CGFloat(nf)
            return true
        }
        let vf = world.visibleFrame(at: CGPoint(x: x, y: y + 1))
        if grounded {
            let step = vx * dt
            let seg = world.surface(at: x, y: y)
            x += step
            remaining -= abs(step)
            // Bounce off whatever blocks the surface, e.g. the side of the Dock.
            if let seg, seg.leftKind == .wall, x - r < seg.x0 { x = seg.x0 + r; vx = abs(vx) * 0.5 }
            if let seg, seg.rightKind == .wall, x + r > seg.x1 { x = seg.x1 - r; vx = -abs(vx) * 0.5 }
            if x - r < vf.minX || x + r > vf.maxX {
                x = min(max(x, vf.minX + r), vf.maxX - r)
                vx = -vx * 0.5
            }
            if world.surface(at: x, y: y) == nil { grounded = false }
            if remaining <= 0 { fade = 1.2 }
        } else {
            vy -= 1600 * gravity * dt
            let ny = y + vy * dt
            x += vx * dt
            if let s = world.landing(x: x, from: y, to: ny) {
                y = s.y
                vy = 0
                grounded = true
            } else {
                y = ny
            }
            if y < world.lowestFloor - 50 { panel.close(); return false }
        }
        place()
        return true
    }

    private func place() {
        panel.setFrameOrigin(NSPoint(x: round(x - r), y: round(y)))
    }

    func close() { panel.close() }
}

private final class BallView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        NSColor(calibratedRed: 0.95, green: 0.5, blue: 0.1, alpha: 1).setFill()
        p.fill()
        NSColor(calibratedWhite: 0.15, alpha: 1).setStroke()
        p.lineWidth = 1
        p.stroke()
    }
}
