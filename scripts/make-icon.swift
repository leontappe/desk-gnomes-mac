// Draws the app icon (a generic pixel gnome) into an .iconset directory.
// usage: swift scripts/make-icon.swift build/AppIcon.iconset
import AppKit

let art = [
    "................",
    ".......RR.......",
    "......RRRR......",
    ".....RRRRRR.....",
    "....RRRRRRRR....",
    "...RRRRRRRRRR...",
    "...SSSSSSSSSS...",
    "...SSKSSSSKSS...",
    "...SSSSSSSSSS...",
    "...WWWSSSSWWW...",
    "...WWWWWWWWWW...",
    "..BWWWWWWWWWWB..",
    "..BBWWWWWWWWBB..",
    "..SBBBWWWWBBBS..",
    "....BBBBBBBB....",
    "....DD....DD....",
]
let colors: [Character: NSColor] = [
    "R": NSColor(srgbRed: 0.85, green: 0.16, blue: 0.18, alpha: 1),
    "S": NSColor(srgbRed: 0.98, green: 0.78, blue: 0.62, alpha: 1),
    "K": NSColor(srgbRed: 0.12, green: 0.12, blue: 0.16, alpha: 1),
    "W": NSColor(srgbRed: 0.95, green: 0.95, blue: 0.95, alpha: 1),
    "B": NSColor(srgbRed: 0.16, green: 0.36, blue: 0.70, alpha: 1),
    "D": NSColor(srgbRed: 0.30, green: 0.20, blue: 0.14, alpha: 1),
]

func render(_ size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(size)
    let bg = NSBezierPath(roundedRect: NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8),
                          xRadius: s * 0.18, yRadius: s * 0.18)
    NSColor(srgbRed: 0.93, green: 0.96, blue: 0.90, alpha: 1).setFill()
    bg.fill()
    let cell = s * 0.8 / 16
    for (r, line) in art.enumerated() {
        for (c, ch) in line.enumerated() {
            guard let col = colors[ch] else { continue }
            col.setFill()
            NSRect(x: s * 0.1 + CGFloat(c) * cell, y: s * 0.9 - CGFloat(r + 1) * cell, width: cell + 0.5, height: cell + 0.5).fill()
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: dir.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: dir.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
