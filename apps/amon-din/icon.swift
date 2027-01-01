// Draws the app icon: `swift icon.swift <folder.iconset>`.
import AppKit

let out = CommandLine.arguments[1]
func png(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: a) }
    func fade(_ colors: [CGColor]) -> CGGradient { CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil)! }
    func shape(_ color: CGColor, _ pts: [(CGFloat, CGFloat)]) { c.setFillColor(color); c.addLines(between: pts.map { CGPoint(x: $0.0, y: $0.1) }); c.closePath(); c.fillPath() }

    c.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)); c.clip()
    c.drawLinearGradient(fade([rgb(0.94, 0.69, 0.58), rgb(0.30, 0.50, 0.53), rgb(0.07, 0.25, 0.31), rgb(0.03, 0.13, 0.18)]), start: CGPoint(x: 0, y: 260), end: CGPoint(x: 0, y: 924), options: [.drawsBeforeStartLocation])
    shape(rgb(0.24, 0.43, 0.47), [(100, 100), (100, 400), (230, 470), (330, 390), (480, 450), (640, 380), (800, 490), (924, 410), (924, 100)])
    shape(rgb(0.05, 0.17, 0.21), [(100, 100), (100, 230), (300, 330), (440, 480), (584, 480), (700, 350), (924, 240), (924, 100)])
    c.drawRadialGradient(fade([rgb(1, 0.5, 0.3, 0.75), rgb(1, 0.45, 0.28, 0)]), startCenter: CGPoint(x: 512, y: 620), startRadius: 10, endCenter: CGPoint(x: 512, y: 620), endRadius: 300, options: [])
    shape(rgb(0.02, 0.08, 0.11), [(420, 470), (440, 530), (584, 530), (604, 470)])
    func flame(_ w: CGFloat, _ h: CGFloat, _ color: CGColor) {
        let tip = CGPoint(x: 524, y: 530 + h)
        c.move(to: CGPoint(x: 512 - w, y: 530))
        c.addCurve(to: tip, control1: CGPoint(x: 512 - w * 1.6, y: 530 + h * 0.5), control2: CGPoint(x: tip.x - w * 0.3, y: 530 + h * 0.6))
        c.addCurve(to: CGPoint(x: 512 + w, y: 530), control1: CGPoint(x: tip.x + w * 0.3, y: 530 + h * 0.55), control2: CGPoint(x: 512 + w * 1.6, y: 530 + h * 0.5))
        c.setFillColor(color); c.fillPath()
    }
    flame(68, 290, rgb(1, 0.45, 0.28)); flame(38, 165, rgb(1, 0.90, 0.74))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try png(px).write(to: URL(filePath: "\(out)/icon_\(name).png"))
}
