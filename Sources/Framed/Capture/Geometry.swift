import CoreGraphics

extension CGRect {
    /// The rect spanned by two arbitrary corner points.
    init(corners a: CGPoint, _ b: CGPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}

enum Geometry {
    /// The area dragged from `start` to `end`: optionally a square, and optionally grown from its
    /// center rather than a corner. Shrinks to fit `bounds` without losing its shape.
    static func selection(from start: CGPoint, to end: CGPoint, square: Bool, fromCenter: Bool, within bounds: CGRect) -> CGRect {
        var dx = end.x - start.x, dy = end.y - start.y
        func room(_ delta: CGFloat, _ origin: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            if fromCenter { return min(origin - low, high - origin) }
            return delta < 0 ? origin - low : high - origin
        }
        let roomX = room(dx, start.x, bounds.minX, bounds.maxX), roomY = room(dy, start.y, bounds.minY, bounds.maxY)
        if square {
            let side = min(max(abs(dx), abs(dy)), roomX, roomY)
            dx = dx < 0 ? -side : side
            dy = dy < 0 ? -side : side
        } else {
            dx = min(max(dx, -roomX), roomX)
            dy = min(max(dy, -roomY), roomY)
        }
        let opposite = fromCenter ? CGPoint(x: start.x - dx, y: start.y - dy) : start
        return CGRect(corners: opposite, CGPoint(x: start.x + dx, y: start.y + dy))
    }

    /// Converts between CoreGraphics global space (origin top-left of the primary display, y down)
    /// and Cocoa global space (origin bottom-left, y up). The conversion is its own inverse.
    static func flipped(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Maps a rect in a y-up view showing `imageSize` pixels stretched over `viewSize` points
    /// to the matching (top-left origin) pixel rect, snapped outward to whole pixels.
    static func pixelRect(forViewRect r: CGRect, viewSize: CGSize, imageSize: CGSize) -> CGRect {
        let sx = imageSize.width / viewSize.width
        let sy = imageSize.height / viewSize.height
        return CGRect(x: r.minX * sx, y: (viewSize.height - r.maxY) * sy, width: r.width * sx, height: r.height * sy)
            .integral
            .intersection(CGRect(origin: .zero, size: imageSize))
    }
}
