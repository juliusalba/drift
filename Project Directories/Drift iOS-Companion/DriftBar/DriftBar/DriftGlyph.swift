import AppKit

/// The Drift mark (issue #17): a D whose top stroke runs on past the stem, like a wake.
/// Drawn in code as a template image so it is sharp at every scale and takes the menu
/// bar's colour. Every state has the same size, so the status item never changes width.
///
/// Geometry, on a 256 grid (y down): top bar (20,52)-(128,80); outer bowl r 76 and inner
/// bowl r 48 around (128,128); stem x 76-104 from y 108 to 204. The running dot sits in
/// the open corner left of the stem.
enum DriftGlyph {
    enum State: Equatable { case idle, running, attention }

    private static var cache: [String: NSImage] = [:]

    static func image(_ state: State, pointSize: CGFloat = 18) -> NSImage {
        let key = "\(state)-\(pointSize)"
        if let img = cache[key] { return img }
        let size = NSSize(width: pointSize, height: pointSize)
        let img = NSImage(size: size, flipped: true) { rect in
            let s = rect.width / 256
            let t = NSAffineTransform()
            t.scale(by: s)
            t.translateX(by: 16, yBy: 0)   // centre the 20...204 wide drawing on the grid
            t.concat()
            NSColor.black.setFill()
            mark().fill()
            switch state {
            case .idle:
                break
            case .running:
                NSBezierPath(ovalIn: NSRect(x: 22, y: 154, width: 44, height: 44)).fill()
            case .attention:
                // A ring: reads as "look at me" without colour (template images are monochrome).
                let ring = NSBezierPath(ovalIn: NSRect(x: 18, y: 150, width: 52, height: 52))
                ring.appendOval(in: NSRect(x: 32, y: 164, width: 24, height: 24))
                ring.windingRule = .evenOdd
                ring.fill()
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Drift"
        cache[key] = img
        return img
    }

    private static func mark() -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 20, y: 52))
        p.line(to: NSPoint(x: 128, y: 52))
        // Outer bowl: from the top, round the right side, to the bottom.
        p.appendArc(withCenter: NSPoint(x: 128, y: 128), radius: 76, startAngle: 270, endAngle: 90, clockwise: false)
        p.line(to: NSPoint(x: 76, y: 204))
        p.line(to: NSPoint(x: 76, y: 108))
        p.line(to: NSPoint(x: 104, y: 108))
        p.line(to: NSPoint(x: 104, y: 176))
        p.line(to: NSPoint(x: 128, y: 176))
        // Inner bowl: back up the right side to the underside of the top bar.
        p.appendArc(withCenter: NSPoint(x: 128, y: 128), radius: 48, startAngle: 90, endAngle: 270, clockwise: true)
        p.line(to: NSPoint(x: 20, y: 80))
        p.close()
        return p
    }
}
