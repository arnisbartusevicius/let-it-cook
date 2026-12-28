import AppKit

let source = URL(fileURLWithPath: "Resources/AppIcon.icon/Assets/Flame.svg")
guard let image = NSImage(contentsOf: source), CommandLine.arguments.count == 2 else {
    fatalError("Expected \(source.lastPathComponent) and an output path")
}
let background = NSGradient(starting: .white,
                            ending: NSColor(srgbRed: 0.937, green: 0.941, blue: 0.961, alpha: 1))!

let directory = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).iconset")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: directory) }

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        let unit = CGFloat(pixels) / 1024
        let tile = NSRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
        let edge = NSBezierPath(roundedRect: tile, xRadius: 186 * unit, yRadius: 186 * unit)
        background.draw(in: edge, angle: -90)
        NSColor.black.withAlphaComponent(0.10).setStroke()
        edge.lineWidth = 3 * unit
        edge.stroke()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -19 * unit)
        shadow.shadowBlurRadius = 30 * unit
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
        shadow.set()
        image.draw(in: tile)
        NSGraphicsContext.restoreGraphicsState()

        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name))
    }
}

let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", directory.path, "-o", CommandLine.arguments[1]]
try tool.run()
tool.waitUntilExit()
guard tool.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
