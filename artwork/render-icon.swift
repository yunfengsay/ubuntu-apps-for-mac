// swift artwork/render-icon.swift <output.iconset> && iconutil -c icns <output.iconset>
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
func drawIcon(_ size: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
    let context = NSGraphicsContext.current!.cgContext
    context.scaleBy(x: CGFloat(size) / 128, y: CGFloat(size) / 128)
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }
    func tile(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }
    let tileShape = tile(NSRect(x: 7, y: 7, width: 114, height: 114), 26)
    NSGradient(starting: color(0.98,0.50,0.24), ending: color(0.72,0.22,0.15))!.draw(in: tileShape, angle: 300)
    let back = tile(NSRect(x: 26, y: 48, width: 70, height: 46), 9)
    color(0.98,0.70,0.49).setFill()
    back.fill()
    let face = tile(NSRect(x: 32, y: 34, width: 71, height: 48), 10)
    color(1.0,0.96,0.88).setFill()
    face.fill()
    let prompt = NSBezierPath()
    prompt.move(to: NSPoint(x: 46, y: 65))
    prompt.line(to: NSPoint(x: 54, y: 57))
    prompt.line(to: NSPoint(x: 46, y: 49))
    prompt.move(to: NSPoint(x: 62, y: 49))
    prompt.line(to: NSPoint(x: 75, y: 49))
    prompt.lineWidth = 4.5
    prompt.lineCapStyle = .round
    prompt.lineJoinStyle = .round
    color(0.52,0.17,0.15).setStroke()
    prompt.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}
for side in [16,32,128,256,512] {
    for scale in [1,2] {
        let suffix = scale == 2 ? "@2x" : ""
        try drawIcon(side * scale).write(to: output.appendingPathComponent("icon_\(side)x\(side)\(suffix).png"))
    }
}
