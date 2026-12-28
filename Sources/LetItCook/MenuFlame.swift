import AppKit

@MainActor
enum MenuFlame {
    static let filled = image(filled: true)
    static let outline = image(filled: false)

    private static func image(filled: Bool) -> NSImage {
        let image = NSImage(size: MenuBarIcon.size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }

            // AppIcon's three tips and terminal prompt, redrawn for a 16-point menu item.
            let flame = CGMutablePath()
            func curve(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat, _ y: CGFloat) {
                flame.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
            }
            flame.move(to: CGPoint(x: 8, y: 17))
            curve(3.75, 17, 1, 14.5, 1, 10.75)
            curve(1, 7.1, 3.5, 6, 3.2, 3.6)
            curve(3.15, 3.25, 3.45, 3.1, 3.8, 3.3)
            curve(5, 4.1, 5.45, 5.1, 5.65, 6.5)
            curve(7.1, 5.1, 8.2, 3.45, 7.35, 1.45)
            curve(7.25, 1.1, 7.5, 0.8, 7.9, 1)
            curve(10.1, 2, 12.7, 4.4, 11.45, 7.9)
            curve(12.15, 7.65, 12.95, 6.9, 13.3, 6)
            curve(13.45, 5.7, 13.8, 5.6, 14.05, 6)
            curve(14.75, 7.2, 15.1, 8.9, 15, 10.65)
            curve(14.7, 14.4, 12, 17, 8, 17)
            flame.closeSubpath()

            let prompt = CGMutablePath()
            prompt.move(to: CGPoint(x: 4.5, y: 9.5))
            prompt.addLine(to: CGPoint(x: 6.9, y: 11.5))
            prompt.addLine(to: CGPoint(x: 4.5, y: 13.5))
            prompt.move(to: CGPoint(x: 9.6, y: 13.5))
            prompt.addLine(to: CGPoint(x: 12, y: 13.5))
            let mark = prompt.copy(strokingWithWidth: 1.65, lineCap: .round, lineJoin: .round, miterLimit: 1)

            if filled {
                // A stroked chevron overlaps at its join. Subtract it as one cutout.
                context.addPath(flame.subtracting(mark))
                context.fillPath()
            } else {
                // Inset the outline by half its stroke to keep both states the same size.
                context.translateBy(x: 0.64, y: 0.72)
                context.scaleBy(x: 0.92, y: 0.92)
                context.setLineWidth(1.35)
                context.setLineJoin(.round)
                context.addPath(flame)
                context.strokePath()
                context.translateBy(x: 0.8, y: 1.4)
                context.scaleBy(x: 0.87, y: 0.87)
                context.addPath(mark)
                context.fillPath()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
