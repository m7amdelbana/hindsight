// Draws Hindsight's app icon and writes Resources/AppIcon.icns and docs/icon.png.
// Usage: swift scripts/make-icon.swift   (from the repository root)
import AppKit

let size: CGFloat = 1024
let fileManager = FileManager.default
let root = URL(fileURLWithPath: fileManager.currentDirectoryPath)
let work = fileManager.temporaryDirectory.appendingPathComponent("hindsight-icon-\(UUID().uuidString)")
let iconset = work.appendingPathComponent("AppIcon.iconset")
try fileManager.createDirectory(at: iconset, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

/// A speech bubble: a rounded rectangle with a tail at its bottom left (or right).
func bubble(_ rect: NSRect, radius: CGFloat, tailOnLeft: Bool) -> [NSBezierPath] {
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    let tail = NSBezierPath()
    if tailOnLeft {
        tail.move(to: NSPoint(x: rect.minX + 70, y: rect.minY + 10))
        tail.line(to: NSPoint(x: rect.minX + 40, y: rect.minY - 78))
        tail.line(to: NSPoint(x: rect.minX + 170, y: rect.minY + 10))
    } else {
        tail.move(to: NSPoint(x: rect.maxX - 70, y: rect.minY + 10))
        tail.line(to: NSPoint(x: rect.maxX - 40, y: rect.minY - 78))
        tail.line(to: NSPoint(x: rect.maxX - 170, y: rect.minY + 10))
    }
    tail.close()
    return [path, tail]
}

/// Fills the bubble's parts as one shape, so a shadow or transparency applies once.
func fill(_ parts: [NSBezierPath], with fillColor: NSColor, in context: CGContext) {
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    fillColor.withAlphaComponent(1).setFill()
    parts.forEach { $0.fill() }
    context.endTransparencyLayer()
}

func drawIcon() -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let context = NSGraphicsContext.current!.cgContext

    // Background tile (Apple's grid: 824 pt tile centred in 1024 with a soft shadow).
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.28).cgColor)
    color(0x1C3F7A).setFill()
    tilePath.fill()
    context.restoreGState()

    context.saveGState()
    tilePath.addClip()
    NSGradient(colors: [color(0x2BB3A8), color(0x1F6FA8), color(0x2A2C7E)], atLocations: [0, 0.5, 1], colorSpace: .sRGB)!
        .draw(in: tile, angle: -60)
    NSGradient(colors: [color(0xFFFFFF, 0.20), color(0xFFFFFF, 0)])!
        .draw(in: NSRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
    context.restoreGState()

    // The earlier message, behind.
    let back = NSRect(x: 214, y: 486, width: 430, height: 280)
    context.saveGState()
    context.setAlpha(0.30)
    fill(bubble(back, radius: 70, tailOnLeft: true), with: color(0xFFFFFF), in: context)
    context.restoreGState()
    // Two lines of text in it.
    color(0xFFFFFF, 0.55).setFill()
    NSBezierPath(roundedRect: NSRect(x: back.minX + 60, y: back.maxY - 92, width: 250, height: 26), xRadius: 13, yRadius: 13).fill()
    NSBezierPath(roundedRect: NSRect(x: back.minX + 60, y: back.maxY - 140, width: 170, height: 26), xRadius: 13, yRadius: 13).fill()

    // The reply, in front.
    let front = NSRect(x: 352, y: 232, width: 470, height: 390)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: color(0x0B1440, 0.40).cgColor)
    fill(bubble(front, radius: 84, tailOnLeft: false), with: color(0xFFFFFF), in: context)
    context.restoreGState()

    // A clock with an arrow turning back: looking back over the conversation.
    let center = NSPoint(x: front.midX, y: front.midY + 4)
    let radius: CGFloat = 112
    let ink = color(0x1F5FA0)
    let arc = NSBezierPath()
    arc.appendArc(withCenter: center, radius: radius, startAngle: 150, endAngle: 150 - 290, clockwise: true)
    arc.lineWidth = 34
    arc.lineCapStyle = .round
    ink.setStroke()
    arc.stroke()

    // Arrowhead at the start of the arc, pointing back (counter-clockwise).
    let startAngle: CGFloat = 150 * .pi / 180
    let tip = NSPoint(x: center.x + radius * cos(startAngle), y: center.y + radius * sin(startAngle))
    let tangent = NSPoint(x: sin(startAngle), y: -cos(startAngle)) // direction of travel when going back
    let normal = NSPoint(x: cos(startAngle), y: sin(startAngle))
    let head = NSBezierPath()
    head.move(to: NSPoint(x: tip.x + tangent.x * 58, y: tip.y + tangent.y * 58))
    head.line(to: NSPoint(x: tip.x + normal.x * 52 - tangent.x * 22, y: tip.y + normal.y * 52 - tangent.y * 22))
    head.line(to: NSPoint(x: tip.x - normal.x * 52 - tangent.x * 22, y: tip.y - normal.y * 52 - tangent.y * 22))
    head.close()
    ink.setFill()
    head.fill()

    // Clock hands.
    let hands = NSBezierPath()
    hands.move(to: NSPoint(x: center.x, y: center.y + 66))
    hands.line(to: center)
    hands.line(to: NSPoint(x: center.x + 50, y: center.y - 30))
    hands.lineWidth = 30
    hands.lineCapStyle = .round
    hands.lineJoinStyle = .round
    color(0x2BB3A8).setStroke()
    hands.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let master = drawIcon()
let masterImage = NSImage(size: NSSize(width: size, height: size))
masterImage.addRepresentation(master)

func writePNG(pixels: Int, name: String) throws {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    masterImage.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
}

for base in [16, 32, 128, 256, 512] {
    try writePNG(pixels: base, name: "icon_\(base)x\(base).png")
    try writePNG(pixels: base * 2, name: "icon_\(base)x\(base)@2x.png")
}
try fileManager.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
try master.representation(using: .png, properties: [:])!
    .write(to: root.appendingPathComponent("docs/icon.png"))

let output = root.appendingPathComponent("Resources/AppIcon.icns")
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try process.run()
process.waitUntilExit()
try? fileManager.removeItem(at: work)
print(process.terminationStatus == 0 ? "Wrote \(output.path)" : "iconutil failed")
