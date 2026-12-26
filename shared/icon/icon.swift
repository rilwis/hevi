// Draws mac/Resources/AppIcon.icns, win/icon.ico and the tray icons in win/icons. mac/build.sh runs it when one is missing.
// The mic is drawn by hand: SF Symbols may not be used in app icons, or outside Apple's systems.
import AppKit

private let red = NSColor(deviceRed: 0.85, green: 0.15, blue: 0.11, alpha: 1)
private let yellow = NSColor(deviceRed: 1, green: 0.80, blue: 0, alpha: 1)

@main
enum Icon {
    enum Shape { case mic, dots, bang }

    static func main() throws {
        // Type code and pixel size: 16, 32, 128, 256 and 512 pt, at 1x where macOS uses it and at 2x for Retina.
        let icns: [(String, Int)] = [
            ("ic11", 32), ("ic12", 64), ("ic07", 128), ("ic13", 256), ("ic08", 256), ("ic14", 512), ("ic09", 512), ("ic10", 1024),
        ]
        var body = Data()
        for (type, px) in icns {
            let png = draw(px, margin: 25, red, yellow, .mic)
            body += Data(type.utf8) + big(png.count + 8) + png
        }
        try (Data("icns".utf8) + big(body.count + 8) + body).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

        // Windows icons fill their square.
        try ico([16, 24, 32, 48, 256], red, yellow, .mic, CommandLine.arguments[2])
        let tray = [16, 20, 24, 32, 48], folder = CommandLine.arguments[3]
        try ico(tray, NSColor(deviceRed: 0.3, green: 0.3, blue: 0.33, alpha: 1), .white, .mic, folder + "/ready.ico")
        try ico(tray, red, .white, .mic, folder + "/recording.ico")
        try ico(tray, NSColor(deviceRed: 0.1, green: 0.42, blue: 0.8, alpha: 1), .white, .dots, folder + "/busy.ico")
        try ico(tray, NSColor(deviceRed: 1, green: 0.75, blue: 0, alpha: 1), .black, .bang, folder + "/error.ico")
    }

    static func ico(_ sizes: [Int], _ tile: NSColor, _ color: NSColor, _ shape: Shape, _ path: String) throws {
        let images = sizes.map { draw($0, margin: 0, tile, color, shape) }
        var ico = little(0, 1, sizes.count), offset = 6 + 16 * sizes.count
        for (px, png) in zip(sizes, images) {
            ico += Data([UInt8(px % 256), UInt8(px % 256), 0, 0]) + little(1, 32, png.count & 0xFFFF, png.count >> 16, offset & 0xFFFF, offset >> 16)
            offset += png.count
        }
        try images.reduce(ico, +).write(to: URL(fileURLWithPath: path))
    }

    static func big(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
    static func little(_ words: Int...) -> Data { words.reduce(Data()) { $0 + withUnsafeBytes(of: UInt16($1).littleEndian) { Data($0) } } }

    /// The margin is on a 256 × 256 canvas: macOS wants one around the tile. The tile itself is a 32 × 32 grid.
    static func draw(_ px: Int, margin: CGFloat, _ tile: NSColor, _ color: NSColor, _ shape: Shape) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let grid = NSAffineTransform()
        grid.scale(by: CGFloat(px) / 256)
        grid.translateX(by: margin, yBy: margin)
        grid.scale(by: (256 - 2 * margin) / 32)
        grid.concat()
        tile.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 32, height: 32), xRadius: 7, yRadius: 7).fill()
        color.set()
        switch shape {
        case .mic:
            NSBezierPath(roundedRect: NSRect(x: 12, y: 13, width: 8, height: 14), xRadius: 4, yRadius: 4).fill()
            let stand = NSBezierPath()
            stand.lineWidth = 2.4
            stand.lineCapStyle = .round
            stand.move(to: NSPoint(x: 8.5, y: 17))
            stand.appendArc(withCenter: NSPoint(x: 16, y: 17), radius: 7.5, startAngle: 180, endAngle: 360)
            stand.move(to: NSPoint(x: 16, y: 9.5))
            stand.line(to: NSPoint(x: 16, y: 5.5))
            stand.move(to: NSPoint(x: 11.5, y: 5.5))
            stand.line(to: NSPoint(x: 20.5, y: 5.5))
            stand.stroke()
        case .dots:
            for x in [5.5, 13.5, 21.5] { NSBezierPath(ovalIn: NSRect(x: x, y: 13.5, width: 5, height: 5)).fill() }
        case .bang:
            NSBezierPath(roundedRect: NSRect(x: 14, y: 13, width: 4, height: 13), xRadius: 2, yRadius: 2).fill()
            NSBezierPath(ovalIn: NSRect(x: 13.7, y: 6, width: 4.6, height: 4.6)).fill()
        }
        return rep.representation(using: .png, properties: [:])!
    }
}
