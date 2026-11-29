import AppKit

enum MenuBarIcon {
    /// Crisp vector Antigravity glyph rendered as a macOS template image.
    static func makeTemplateImage(size: CGFloat = 15) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            let scale = rect.width / 100.0
            let path = NSBezierPath()
            func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                NSPoint(x: x * scale, y: y * scale)
            }
            path.move(to: pt(85.2843, 88.0301))
            path.curve(to: pt(90.7389, 82.5755), controlPoint1: pt(90.1329, 91.6664), controlPoint2: pt(97.4057, 89.2422))
            path.curve(to: pt(50.1329, 9.84827), controlPoint1: pt(70.7389, 63.1816), controlPoint2: pt(74.9813, 9.84827))
            path.curve(to: pt(9.52673, 82.5755), controlPoint1: pt(25.2843, 9.84827), controlPoint2: pt(29.5267, 63.1816))
            path.curve(to: pt(14.9813, 88.0301), controlPoint1: pt(2.25402, 89.8483), controlPoint2: pt(10.1328, 91.6664))
            path.curve(to: pt(50.1329, 52.8786), controlPoint1: pt(33.7692, 75.3028), controlPoint2: pt(32.5571, 52.8786))
            path.curve(to: pt(85.2843, 88.0301), controlPoint1: pt(67.7086, 52.8786), controlPoint2: pt(66.4965, 75.3028))
            path.close()

            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
