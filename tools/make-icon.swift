// Draws the Hevi icon (red rounded square, yellow mic: Vietnamese flag colors) into Resources/AppIcon.icns.
// Usage (after ./build.sh, which writes .build/overlay.yaml if needed):
//   swiftc tools/make-icon.swift -o .build/make-icon && .build/make-icon .build/AppIcon.iconset && iconutil -c icns .build/AppIcon.iconset -o Resources/AppIcon.icns
import AppKit

func render(_ px: Int) -> Data {
    let s = CGFloat(px), rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // macOS icon grid: 824/1024 body, ~185/1024 corner radius
    let body = NSRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
    let path = NSBezierPath(roundedRect: body, xRadius: s * 185 / 1024, yRadius: s * 185 / 1024)
    // Flat fill, no gradient/shadow: flat colors compress far better in PNG.
    NSColor(red: 0.85, green: 0.15, blue: 0.11, alpha: 1).setFill()
    path.fill()
    let yellow = NSColor(red: 1, green: 0.80, blue: 0, alpha: 1)
    let config = NSImage.SymbolConfiguration(pointSize: s * 430 / 1024, weight: .semibold).applying(.init(paletteColors: [yellow]))
    let mic = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)!.withSymbolConfiguration(config)!
    mic.draw(in: NSRect(x: (s - mic.size.width) / 2, y: (s - mic.size.height) / 2, width: mic.size.width, height: mic.size.height))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try! render(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try! render(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
