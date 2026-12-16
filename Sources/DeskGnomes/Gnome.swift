import AppKit

protocol GnomeHost: AnyObject {
    var sayingsEnabled: Bool { get }
    func spawnBall(_ ball: Ball)
}

final class Gnome {
    enum Mode { case idle, walk, sit, extra, fall, drag, land, climb, hang }

    let skin: Skin
    private unowned let world: World
    private weak var host: GnomeHost?
    private(set) var mode: Mode = .fall

    /// Feet position in global Cocoa coordinates.
    private var x: CGFloat
    private var y: CGFloat
    private var vx: CGFloat = 0
    private var vy: CGFloat = 0
    private var dir: CGFloat = 1

    // Animation playback.
    private var row = 0
    private var seq: [Int] = [0]
    private var seqIdx = 0
    private var frameMs = 100.0
    private var frameAcc = 0.0
    private var looping = true
    private var onEnd: (() -> Void)?

    // Behaviour.
    private var modeTime = 0.0
    private var supportWID: Int?
    private var supportOffset: CGFloat = 0
    private var walkingOff = false
    private var wallSide: CGFloat = 0
    private var extra: Extra?
    private var propFired = false
    private var sayingIn = Double.random(in: 15...90)

    // Mouse.
    private var downAt: CGPoint?
    private var grab = CGPoint.zero
    private var dragging = false
    private var samples: [(t: Double, p: CGPoint)] = []

    let panel: NSPanel
    private let view: SpriteView
    private var bubble: Bubble?

    private var px: CGFloat { skin.scale }
    private var w: CGFloat { CGFloat(skin.frameW) * px }
    private var h: CGFloat { CGFloat(skin.frameH) * px }
    private var halfBody: CGFloat { 7 * px }
    private var footOffset: CGFloat { (CGFloat(skin.frameH) - 1 - skin.anchorY) * px }
    private var walkSpeed: CGFloat { 20 * px }
    private var climbSpeed: CGFloat { 14 * px }

    var debugDescription: String { "\(skin.name) \(mode) x=\(Int(x)) y=\(Int(y)) wid=\(supportWID ?? 0) row=\(row)" }

    var isGrounded: Bool { [.idle, .walk, .sit, .extra, .land].contains(mode) }

    init(skin: Skin, world: World, host: GnomeHost, at p: CGPoint) {
        self.skin = skin
        self.world = world
        self.host = host
        x = p.x
        y = p.y
        let size = NSSize(width: CGFloat(skin.frameW) * skin.scale, height: CGFloat(skin.frameH) * skin.scale)
        panel = makeOverlayPanel(size: size)
        view = SpriteView(frame: NSRect(origin: .zero, size: size))
        panel.contentView = view
        view.gnome = self
        startFall(vx: 0, vy: 0)
        place()
        panel.orderFrontRegardless()
    }

    func close() {
        bubble?.close()
        panel.orderOut(nil)
    }

    func setVisible(_ visible: Bool) {
        if visible { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
        if !visible { bubble?.close(); bubble = nil }
    }

    // MARK: Animation

    private func play(row: Int, frames: [Int], ms: Double, loop: Bool, then: (() -> Void)? = nil) {
        self.row = row
        seq = frames.isEmpty ? [0] : frames
        seqIdx = 0
        frameMs = max(16, ms)
        frameAcc = 0
        looping = loop
        onEnd = then
        showFrame()
    }

    private func playAnim(_ name: String, loop: Bool = true, then: (() -> Void)? = nil) {
        guard let a = skin.anims[name] ?? skin.anims["idle"] else {
            play(row: 0, frames: [0], ms: 500, loop: loop, then: then)
            return
        }
        play(row: a.row, frames: Array(0..<max(1, a.frames)), ms: a.ms, loop: loop, then: then)
    }

    private func advance(_ dt: Double) {
        frameAcc += dt * 1000
        while frameAcc >= frameMs {
            frameAcc -= frameMs
            if seqIdx + 1 < seq.count {
                seqIdx += 1
            } else if looping {
                seqIdx = 0
            } else {
                let cb = onEnd
                onEnd = nil
                frameAcc = 0
                cb?()
                return
            }
            showFrame()
        }
    }

    private func showFrame() {
        let f = seq[min(seqIdx, seq.count - 1)]
        view.image = skin.frame(row: row, index: f)
        if let e = extra, let p = e.prop, !propFired, row == e.row, f == p.frame {
            propFired = true
            let mirror: CGFloat = e.sideView ? dir : 1
            host?.spawnBall(Ball(x: x + mirror * halfBody, y: y, dir: mirror, prop: p, pixel: px))
        }
    }

    // MARK: Modes

    private func startIdle() {
        mode = .idle
        extra = nil
        view.mirrored = false
        modeTime = Double.random(in: 2...6)
        playAnim("idle")
    }

    private func startWalk(_ d: CGFloat, duration: Double? = nil) {
        mode = .walk
        extra = nil
        dir = d
        walkingOff = false
        view.mirrored = d < 0
        modeTime = duration ?? Double.random(in: 3...12)
        playAnim("walk")
    }

    private func startSit() {
        mode = .sit
        view.mirrored = false
        modeTime = Double.random(in: 6...20)
        playAnim("sit")
    }

    func startExtra(_ e: Extra, then: (() -> Void)? = nil) {
        mode = .extra
        extra = e
        propFired = false
        view.mirrored = e.sideView && dir < 0
        play(row: e.row, frames: e.sequence(), ms: e.ms, loop: false) { [weak self] in
            guard let self else { return }
            self.extra = nil
            if let then { then() } else { self.startIdle() }
        }
    }

    private func startFall(vx: CGFloat, vy: CGFloat) {
        mode = .fall
        extra = nil
        supportWID = nil
        self.vx = vx
        self.vy = vy
        view.mirrored = false
        playAnim(skin.anims["fall"] != nil ? "fall" : "idle")
    }

    private func land(on s: Segment) {
        attach(s)
        vx = 0
        vy = 0
        view.mirrored = false
        if skin.anims["land"] != nil {
            mode = .land
            playAnim("land", loop: false) { [weak self] in self?.startIdle() }
        } else {
            startIdle()
        }
    }

    private func startClimb(side: CGFloat, wallX: CGFloat) {
        mode = .climb
        supportWID = nil
        wallSide = side
        view.mirrored = side > 0
        let ax = side > 0 ? CGFloat(skin.frameW) - skin.anchorX : skin.anchorX
        x = side > 0 ? wallX - w + ax * px : wallX + ax * px
        modeTime = Double.random(in: 4...20)
        playAnim("climb")
    }

    private func startHang(ceiling: CGFloat) {
        mode = .hang
        view.mirrored = false
        y = ceiling - h + footOffset
        dir = -wallSide
        x += dir * halfBody
        modeTime = Double.random(in: 2...7)
        playAnim("hang")
    }

    private func attach(_ s: Segment) {
        y = s.y
        supportWID = s.wid
        supportOffset = x - s.winMinX
    }

    private func pickWeighted(_ list: [Extra]) -> Extra? {
        let total = list.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        var r = Double.random(in: 0..<total)
        for e in list {
            r -= e.weight
            if r < 0 { return e }
        }
        return list.last
    }

    private func extras(when: String) -> [Extra] {
        skin.extras.values.filter { $0.when == when && $0.weight > 0 }.sorted { $0.name < $1.name }
    }

    private func decide() {
        let r = Double.random(in: 0..<1)
        if r < 0.45 {
            startWalk(Bool.random() ? 1 : -1)
        } else if r < 0.70, let e = pickWeighted(extras(when: "idle")) {
            startExtra(e)
        } else if r < 0.80, skin.anims["sit"] != nil {
            startSit()
        } else {
            startIdle()
        }
    }

    /// Play a named action now (menu / command line), if the gnome stands somewhere.
    func playAction(_ name: String) {
        guard isGrounded, let e = skin.extras[name] else { return }
        startExtra(e)
    }

    // MARK: Tick

    func tick(_ dt: Double) {
        advance(dt)
        let fdt = CGFloat(dt)
        switch mode {
        case .idle, .sit:
            guard ride() else { startFall(vx: 0, vy: 0); break }
            modeTime -= dt
            if modeTime <= 0 { decide() }
        case .extra, .land:
            if !ride() { startFall(vx: 0, vy: 0) }
        case .walk:
            guard ride() else { startFall(vx: 0, vy: 0); break }
            updateWalk(dt)
        case .fall:
            updateFall(fdt)
        case .climb:
            let vf = world.visibleFrame(at: CGPoint(x: x, y: y + h / 2))
            y += climbSpeed * fdt
            modeTime -= dt
            if y - footOffset + h >= vf.maxY {
                if skin.anims["hang"] != nil { startHang(ceiling: vf.maxY) } else { startFall(vx: -wallSide * 60, vy: 0) }
            } else if modeTime <= 0 {
                startFall(vx: -wallSide * 60, vy: 0)
            }
        case .hang:
            let vf = world.visibleFrame(at: CGPoint(x: x, y: y + h / 2))
            x += dir * 8 * px * fdt
            x = min(max(x, vf.minX + halfBody), vf.maxX - halfBody)
            y = vf.maxY - h + footOffset
            modeTime -= dt
            if modeTime <= 0 { startFall(vx: 0, vy: 0) }
        case .drag:
            break
        }
        updateSaying(dt)
        place()
    }

    /// Follow the window (or floor) the gnome stands on. False when the support is gone.
    private func ride() -> Bool {
        guard let wid = supportWID else { return false }
        let parts = world.segments(of: wid)
        guard let first = parts.first else { return false }
        let nx = wid < 0 ? x : first.winMinX + supportOffset
        guard let s = parts.first(where: { $0.contains(nx, tolerance: 3) }) else { return false }
        x = nx
        y = s.y
        return true
    }

    private func currentSegment() -> Segment? {
        guard let wid = supportWID else { return nil }
        return world.segments(of: wid).first { $0.contains(x, tolerance: 3) }
    }

    private func updateWalk(_ dt: Double) {
        guard let seg = currentSegment() else { startFall(vx: 0, vy: 0); return }
        let nx = x + dir * walkSpeed * CGFloat(dt)
        let kind = dir < 0 ? seg.leftKind : seg.rightKind
        let end = dir < 0 ? seg.x0 : seg.x1
        let toEnd = (end - nx) * dir

        switch kind {
        case .wall:
            if toEnd <= halfBody { atWall(seg, end); return }
        case .edge:
            if walkingOff {
                if toEnd < -2 { x = nx; startFall(vx: dir * walkSpeed, vy: 0); return }
            } else if toEnd <= halfBody / 2 {
                atEdge()
                return
            }
        case .open:
            if toEnd < 0 {
                x = nx
                if let next = world.surface(at: nx, y: y, excluding: seg) {
                    attach(next)
                } else {
                    startFall(vx: dir * walkSpeed, vy: 0)
                }
                return
            }
        }
        x = nx
        supportOffset = x - seg.winMinX
        modeTime -= dt
        if modeTime <= 0 && !walkingOff {
            startIdle()
        } else if !walkingOff, Double.random(in: 0..<1) < dt * 0.03, let trip = pickWeighted(extras(when: "walk")) {
            let left = modeTime
            let d = dir
            startExtra(trip) { [weak self] in self?.startWalk(d, duration: left) }
        }
    }

    private func turnAround() {
        startWalk(-dir, duration: max(modeTime, Double.random(in: 2...6)))
    }

    private func peekThenTurn() -> Bool {
        guard let peek = pickWeighted(extras(when: "edge")) else { return false }
        startExtra(peek) { [weak self] in self?.turnAround() }
        return true
    }

    private func atEdge() {
        let r = Double.random(in: 0..<1)
        if r < 0.35 {
            walkingOff = true
        } else if r < 0.7, peekThenTurn() {
            return
        } else {
            turnAround()
        }
    }

    private func atWall(_ seg: Segment, _ end: CGFloat) {
        let r = Double.random(in: 0..<1)
        if seg.wid < 0, r < 0.35, skin.anims["climb"] != nil {
            startClimb(side: dir, wallX: end)
        } else if r < 0.55, peekThenTurn() {
            return
        } else {
            turnAround()
        }
    }

    private func updateFall(_ dt: CGFloat) {
        vy = max(vy - 1600 * dt, -1800)
        var nx = x + vx * dt
        var ny = y + vy * dt
        let vf = world.visibleFrame(at: CGPoint(x: nx, y: ny + h / 2))
        if nx < vf.minX + halfBody { nx = vf.minX + halfBody; vx = -vx * 0.4 }
        if nx > vf.maxX - halfBody { nx = vf.maxX - halfBody; vx = -vx * 0.4 }
        if ny - footOffset + h > vf.maxY { ny = vf.maxY - h + footOffset; vy = min(vy, 0) }
        vx *= pow(0.6, dt)
        if vy <= 0, let s = world.landing(x: nx, from: y, to: ny) {
            x = nx
            land(on: s)
            return
        }
        x = nx
        y = ny
        if y < world.lowestFloor - 200 {
            // Fell through a gap between screens: drop in again from the top.
            let f = world.visibleFrame(at: CGPoint(x: x, y: 0))
            x = min(max(x, f.minX + halfBody), f.maxX - halfBody)
            y = f.maxY - h
            vx = 0
            vy = 0
        }
    }

    // MARK: Sayings

    private func updateSaying(_ dt: Double) {
        if let b = bubble {
            b.remaining -= dt
            if b.remaining <= 0 { b.close(); bubble = nil }
            return
        }
        guard host?.sayingsEnabled ?? false, !skin.sayings.isEmpty, isGrounded else { return }
        sayingIn -= dt
        if sayingIn <= 0 {
            say()
        }
    }

    func say(_ text: String? = nil) {
        guard let t = text ?? skin.sayings.randomElement() else { return }
        bubble?.close()
        let b = Bubble(text: t, seconds: 4 + Double(t.count) * 0.05)
        bubble = b
        sayingIn = Double.random(in: 45...180)
        place()
        b.panel.orderFrontRegardless()
    }

    // MARK: Window placement

    private func place() {
        let ax = view.mirrored ? CGFloat(skin.frameW) - skin.anchorX : skin.anchorX
        let o = NSPoint(x: round(x - ax * px), y: round(y - footOffset))
        if panel.frame.origin != o { panel.setFrameOrigin(o) }
        if let b = bubble {
            b.follow(centerX: x, top: o.y + h - 2 * px, within: world.visibleFrame(at: CGPoint(x: x, y: y + 1)))
        }
    }

    // MARK: Mouse

    func mouseDown() {
        let m = NSEvent.mouseLocation
        downAt = m
        grab = CGPoint(x: m.x - x, y: m.y - y)
        dragging = false
        samples = [(CACurrentMediaTime(), m)]
    }

    func mouseDragged() {
        let m = NSEvent.mouseLocation
        if !dragging {
            guard let d = downAt, hypot(m.x - d.x, m.y - d.y) > 3 else { return }
            dragging = true
            mode = .drag
            extra = nil
            supportWID = nil
            view.mirrored = false
            playAnim(skin.anims["drag"] != nil ? "drag" : "fall")
        }
        x = m.x - grab.x
        y = m.y - grab.y
        let now = CACurrentMediaTime()
        samples.append((now, m))
        samples.removeAll { now - $0.t > 0.12 }
        place()
    }

    func mouseUp() {
        defer { downAt = nil; dragging = false }
        guard dragging else {
            // A click: say something, or wave.
            if !skin.sayings.isEmpty {
                say()
            } else if isGrounded, let wave = skin.extras["wave"] {
                startExtra(wave)
            }
            return
        }
        var v = CGPoint.zero
        if let a = samples.first, let b = samples.last, b.t - a.t > 0.01 {
            v = CGPoint(x: (b.p.x - a.p.x) / CGFloat(b.t - a.t), y: (b.p.y - a.p.y) / CGFloat(b.t - a.t))
        }
        startFall(vx: max(-1500, min(1500, v.x)), vy: max(-1500, min(1500, v.y)))
    }
}
