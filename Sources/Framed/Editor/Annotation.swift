import AppKit

enum Tool: String, CaseIterable, Identifiable {
    case select, arrow, rect, text, pen, highlighter, pixelate, step, crop

    var id: Self { self }

    var title: String {
        switch self {
        case .select: "Select"
        case .arrow: "Arrow"
        case .rect: "Rectangle"
        case .text: "Text"
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .pixelate: "Pixelate"
        case .step: "Numbered Step"
        case .crop: "Crop"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .rect: "rectangle"
        case .text: "textformat"
        case .pen: "scribble"
        case .highlighter: "highlighter"
        case .pixelate: "checkerboard.rectangle"
        case .step: "1.circle"
        case .crop: "crop"
        }
    }

    /// Single-key shortcut in the editor.
    var key: Character {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .rect: "r"
        case .text: "t"
        case .pen: "p"
        case .highlighter: "h"
        case .pixelate: "b"
        case .step: "n"
        case .crop: "c"
        }
    }

    /// Whether the tool draws markup that has a color and size.
    var isStyled: Bool { ![.select, .pixelate, .crop].contains(self) }

    /// Whether what was just drawn stays selected, to be adjusted without switching tools. Not the
    /// freehand ones: their next stroke often starts right on top of the last.
    var selectsNewAnnotations: Bool { [.arrow, .rect, .pixelate, .step].contains(self) }
}

/// What a tool draws, for the tools that can draw more than one thing.
enum Variant: CaseIterable, Identifiable {
    case arrow, line, rectangle, ellipse, spotlight, plain, label, pixelate, cover

    var id: Self { self }
    var title: String {
        switch self {
        case .arrow: "Arrow"
        case .line: "Line"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .spotlight: "Spotlight"
        case .plain: "Plain text"
        case .label: "Label"
        case .pixelate: "Pixelate"
        case .cover: "Cover"
        }
    }
    /// Tooltip, for the ones whose icon doesn't say it all.
    var hint: String {
        switch self {
        case .cover: "Solid block: nothing underneath can be recovered"
        case .spotlight: "Spotlight: dims everything around it"
        default: title
        }
    }
    var symbol: String {
        switch self {
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .spotlight: "light.max"
        case .plain: "textformat"
        case .label: "character.textbox"
        case .pixelate: "checkerboard.rectangle"
        case .cover: "rectangle.fill"
        }
    }
    var tool: Tool {
        switch self {
        case .arrow, .line: .arrow
        case .rectangle, .ellipse, .spotlight: .rect
        case .plain, .label: .text
        case .pixelate, .cover: .pixelate
        }
    }
}

extension Annotation.Kind {
    /// The variant this was drawn as, if its tool has any.
    var variant: Variant? {
        switch self {
        case .arrow: .arrow
        case .line: .line
        case .rect: .rectangle
        case .ellipse: .ellipse
        case .pixelate: .pixelate
        case .cover: .cover
        case .spotlight: .spotlight
        case .text: .plain
        case .label: .label
        case .pen, .highlighter, .step: nil
        }
    }

    /// The same thing drawn as another variant of its tool.
    func converted(to variant: Variant) -> Annotation.Kind {
        switch (self, variant) {
        case (.line(let a, let b), .arrow): .arrow(from: a, to: b)
        case (.arrow(let a, let b), .line): .line(from: a, to: b)
        case (.ellipse(let r), .rectangle), (.spotlight(let r), .rectangle): .rect(r)
        case (.rect(let r), .ellipse), (.spotlight(let r), .ellipse): .ellipse(r)
        case (.rect(let r), .spotlight), (.ellipse(let r), .spotlight): .spotlight(r)
        case (.text(let p, let s), .label): .label(origin: p, string: s)
        case (.label(let p, let s), .plain): .text(origin: p, string: s)
        case (.cover(let r), .pixelate): .pixelate(r)
        case (.pixelate(let r), .cover): .cover(r)
        default: self
        }
    }
}

/// Thin / medium / bold. Scales stroke width, text size and step badge size.
enum StrokeSize: Int, CaseIterable, Identifiable, Codable {
    case thin, medium, bold
    var id: Self { self }
    var factor: CGFloat { [0.6, 1, 1.6][rawValue] }
    var title: String { ["Thin", "Medium", "Bold"][rawValue] }
}

/// A markup element. All geometry is in image points with a top-left origin.
struct Annotation: Identifiable {
    enum Kind: Codable {
        case arrow(from: CGPoint, to: CGPoint)
        case line(from: CGPoint, to: CGPoint)
        case rect(CGRect)
        case ellipse(CGRect)
        case pen([CGPoint])
        case highlighter([CGPoint])
        case pixelate(CGRect)
        /// A solid block, for text that must not be recoverable.
        case cover(CGRect)
        case step(center: CGPoint, number: Int)
        case text(origin: CGPoint, string: String)
        /// Text on a block of its color, readable over anything.
        case label(origin: CGPoint, string: String)
        /// Stays bright while the rest of the picture is dimmed.
        case spotlight(CGRect)

        /// Whether color and size mean anything for this kind.
        var isStyled: Bool {
            switch self {
            case .pixelate, .cover, .spotlight: false
            default: true
            }
        }

        /// What a text or label says, and where.
        var text: (origin: CGPoint, string: String)? {
            switch self {
            case .text(let origin, let string), .label(let origin, let string): (origin, string)
            default: nil
            }
        }
    }

    static let palette: [NSColor] = [.systemRed, Theme.terracotta, .systemYellow, .systemGreen, .systemBlue, .systemPurple, .white, .black]
    static let paletteNames = ["Red", "Terracotta", "Yellow", "Green", "Blue", "Purple", "White", "Black"]

    let id = UUID()
    var kind: Kind
    var color: NSColor
    var size: StrokeSize = .medium

    // MARK: Metrics

    var lineWidth: CGFloat {
        let base: CGFloat = switch kind {
        case .arrow: 6
        case .highlighter: 20
        default: 4
        }
        return base * size.factor
    }

    var stepRadius: CGFloat { 15 * (1 + (size.factor - 1) * 0.6) }

    static func font(for size: StrokeSize) -> NSFont {
        .systemFont(ofSize: 24 * size.factor, weight: .bold)
    }

    var textAttributes: [NSAttributedString.Key: Any] { textAttributes(shadowScale: 1) }

    func textAttributes(shadowScale: CGFloat) -> [NSAttributedString.Key: Any] {
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 3 * shadowScale
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        return [.font: Self.font(for: size), .foregroundColor: color, .shadow: shadow]
    }

    /// Whether a just-drawn annotation is big enough to keep (filters accidental clicks).
    var isMeaningful: Bool {
        switch kind {
        case .arrow(let a, let b), .line(let a, let b): hypot(b.x - a.x, b.y - a.y) >= 6
        case .rect(let r), .ellipse(let r), .pixelate(let r), .cover(let r), .spotlight(let r): r.width >= 3 && r.height >= 3
        case .pen(let pts), .highlighter(let pts): pts.count >= 2
        case .step: true
        case .text(_, let s), .label(_, let s): !s.isEmpty
        }
    }

    // MARK: Selection geometry

    /// Area covered on screen, used for the selection outline.
    var bounds: CGRect {
        switch kind {
        case .arrow(let a, let b): CGRect(corners: a, b).insetBy(dx: -lineWidth, dy: -lineWidth)
        case .line(let a, let b): CGRect(corners: a, b).insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        case .rect(let r), .ellipse(let r): r.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        case .pixelate(let r), .cover(let r), .spotlight(let r): r
        case .pen(let pts), .highlighter(let pts): Self.boundingBox(pts).insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        case .step(let c, _): CGRect(x: c.x - stepRadius, y: c.y - stepRadius, width: stepRadius * 2, height: stepRadius * 2)
        case .text(let origin, let string): CGRect(origin: origin, size: NSAttributedString(string: string, attributes: textAttributes).size())
        case .label(let origin, let string):
            CGRect(origin: origin, size: NSAttributedString(string: string, attributes: textAttributes).size())
                .insetBy(dx: -labelPadding.width, dy: -labelPadding.height)
        }
    }

    /// The room a label's block leaves around its text.
    private var labelPadding: CGSize { CGSize(width: 10 * size.factor, height: 4 * size.factor) }

    /// Whether `p` touches the annotation. Rectangles are hit on their outline only,
    /// so markup inside them stays clickable.
    func contains(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        switch kind {
        case .arrow(let a, let b):
            return Self.distance(p, toSegment: a, b) <= lineWidth + tolerance
        case .line(let a, let b):
            return Self.distance(p, toSegment: a, b) <= lineWidth / 2 + tolerance
        case .rect(let r), .spotlight(let r):
            let outer = r.insetBy(dx: -(lineWidth / 2 + tolerance), dy: -(lineWidth / 2 + tolerance))
            let inner = r.insetBy(dx: lineWidth / 2 + tolerance, dy: lineWidth / 2 + tolerance)
            return outer.contains(p) && (inner.isNull || !inner.contains(p))
        case .ellipse(let r):
            let reach = lineWidth / 2 + tolerance
            func isInside(_ box: CGRect) -> Bool {
                guard !box.isNull, box.width > 0, box.height > 0 else { return false }
                let x = (p.x - box.midX) / (box.width / 2), y = (p.y - box.midY) / (box.height / 2)
                return x * x + y * y <= 1
            }
            return isInside(r.insetBy(dx: -reach, dy: -reach)) && !isInside(r.insetBy(dx: reach, dy: reach))
        case .pen(let pts), .highlighter(let pts):
            return zip(pts, pts.dropFirst()).contains { Self.distance(p, toSegment: $0, $1) <= lineWidth / 2 + tolerance }
        case .pixelate, .cover, .step, .text, .label:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        }
    }

    func offsetBy(dx: CGFloat, dy: CGFloat) -> Annotation {
        func move(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + dx, y: p.y + dy) }
        var copy = self
        copy.kind = switch kind {
        case .arrow(let a, let b): .arrow(from: move(a), to: move(b))
        case .line(let a, let b): .line(from: move(a), to: move(b))
        case .rect(let r): .rect(r.offsetBy(dx: dx, dy: dy))
        case .ellipse(let r): .ellipse(r.offsetBy(dx: dx, dy: dy))
        case .pixelate(let r): .pixelate(r.offsetBy(dx: dx, dy: dy))
        case .cover(let r): .cover(r.offsetBy(dx: dx, dy: dy))
        case .pen(let pts): .pen(pts.map(move))
        case .highlighter(let pts): .highlighter(pts.map(move))
        case .step(let c, let n): .step(center: move(c), number: n)
        case .text(let o, let s): .text(origin: move(o), string: s)
        case .label(let o, let s): .label(origin: move(o), string: s)
        case .spotlight(let r): .spotlight(r.offsetBy(dx: dx, dy: dy))
        }
        return copy
    }

    /// Draggable points: arrow endpoints, or rectangle corners (clockwise from top-left).
    var handles: [CGPoint] {
        switch kind {
        case .arrow(let a, let b), .line(let a, let b): [a, b]
        case .rect(let r), .ellipse(let r), .pixelate(let r), .cover(let r), .spotlight(let r):
            [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        default: []
        }
    }

    /// Returns a copy with handle `index` (from `handles`) dragged to `p`. `constrained` (Shift)
    /// snaps arrows to 45° steps and keeps rectangles square.
    func movingHandle(_ index: Int, to p: CGPoint, constrained: Bool = false) -> Annotation {
        var copy = self
        func box() -> CGRect {
            let opposite = handles[(index + 2) % 4]
            return CGRect(corners: opposite, constrained ? Self.squared(p, from: opposite) : p)
        }
        switch kind {
        case .arrow(let a, let b), .line(let a, let b):
            let end = constrained ? Self.snapped(p, from: index == 0 ? b : a) : p
            let (from, to) = index == 0 ? (end, b) : (a, end)
            if case .line = kind { copy.kind = .line(from: from, to: to) } else { copy.kind = .arrow(from: from, to: to) }
        case .rect: copy.kind = .rect(box())
        case .ellipse: copy.kind = .ellipse(box())
        case .pixelate: copy.kind = .pixelate(box())
        case .cover: copy.kind = .cover(box())
        case .spotlight: copy.kind = .spotlight(box())
        default: break
        }
        return copy
    }

    /// `p` moved to the nearest multiple of 45° around `origin`.
    static func snapped(_ p: CGPoint, from origin: CGPoint) -> CGPoint {
        let dx = p.x - origin.x, dy = p.y - origin.y
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * .pi / 4
        let length = dx * cos(angle) + dy * sin(angle) // projected, so the end stays under the mouse
        return CGPoint(x: origin.x + cos(angle) * length, y: origin.y + sin(angle) * length)
    }

    /// `p` moved so that it spans a square with `origin`.
    static func squared(_ p: CGPoint, from origin: CGPoint) -> CGPoint {
        let dx = p.x - origin.x, dy = p.y - origin.y
        let side = min(abs(dx), abs(dy))
        return CGPoint(x: origin.x + (dx < 0 ? -side : side), y: origin.y + (dy < 0 ? -side : side))
    }

    private static func boundingBox(_ pts: [CGPoint]) -> CGRect {
        guard let first = pts.first else { return .null }
        return pts.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

/// Colors are stored by their place in the palette, which every annotation color comes from.
extension Annotation: Codable {
    private enum CodingKeys: CodingKey { case kind, color, size }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let index = try values.decode(Int.self, forKey: .color)
        self.init(kind: try values.decode(Kind.self, forKey: .kind),
                  color: Self.palette.indices.contains(index) ? Self.palette[index] : Self.palette[0],
                  size: try values.decode(StrokeSize.self, forKey: .size))
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(kind, forKey: .kind)
        try values.encode(Self.palette.firstIndex(of: color) ?? 0, forKey: .color)
        try values.encode(size, forKey: .size)
    }
}

/// Draws annotations into a context whose coordinate space is y-down (flipped)
/// and whose current NSGraphicsContext is flipped too (needed for text). Shadows ignore the
/// context's scale, so `shadowScale` gives them the same size on screen and in the exported file.
enum AnnotationRenderer {
    static func draw(_ annotation: Annotation, in ctx: CGContext, pixelated: @autoclosure () -> CGImage?, imageBounds: CGRect, shadowScale: CGFloat = 1) {
        let color = annotation.color.cgColor
        let softShadow = NSColor.black.withAlphaComponent(0.3).cgColor
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch annotation.kind {
        case .arrow(let from, let to):
            ctx.setShadow(offset: CGSize(width: 0, height: -shadowScale), blur: 3 * shadowScale, color: softShadow)
            ctx.addPath(arrowPath(from: from, to: to, width: annotation.lineWidth))
            ctx.setFillColor(color)
            ctx.fillPath()

        case .line(let from, let to):
            ctx.setShadow(offset: CGSize(width: 0, height: -shadowScale), blur: 3 * shadowScale, color: softShadow)
            stroke([from, to], in: ctx, color: color, width: annotation.lineWidth)

        case .ellipse(let rect):
            ctx.setShadow(offset: CGSize(width: 0, height: -shadowScale), blur: 3 * shadowScale, color: softShadow)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(annotation.lineWidth)
            ctx.strokeEllipse(in: rect)

        case .rect(let rect):
            ctx.setShadow(offset: CGSize(width: 0, height: -shadowScale), blur: 3 * shadowScale, color: softShadow)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.setStrokeColor(color)
            ctx.setLineWidth(annotation.lineWidth)
            ctx.strokePath()

        case .pen(let points):
            stroke(points, in: ctx, color: color, width: annotation.lineWidth)

        case .highlighter(let points):
            // Multiply makes markers look natural, but would make white (and near-white) invisible.
            ctx.setBlendMode(isLight(annotation.color, threshold: 0.9) ? .normal : .multiply)
            stroke(points, in: ctx, color: annotation.color.withAlphaComponent(0.4).cgColor, width: annotation.lineWidth)

        case .pixelate(let rect):
            guard let pixelated = pixelated() else { return }
            ctx.clip(to: rect)
            drawImage(pixelated, in: imageBounds, ctx: ctx)

        case .cover(let rect):
            ctx.setFillColor(Theme.inkDeep.cgColor)
            ctx.fill(rect)

        case .step(let center, let number):
            let radius = annotation.stepRadius
            let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            ctx.setShadow(offset: CGSize(width: 0, height: -shadowScale), blur: 3 * shadowScale, color: NSColor.black.withAlphaComponent(0.35).cgColor)
            ctx.setFillColor(color)
            ctx.fillEllipse(in: circle)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setStrokeColor(.white)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: circle.insetBy(dx: 1, dy: 1))
            let label = NSAttributedString(string: "\(number)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: radius * 1.05, weight: .bold),
                .foregroundColor: contrastingTextColor(for: annotation.color),
            ])
            let size = label.size()
            label.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))

        case .text(let origin, let string):
            NSAttributedString(string: string, attributes: annotation.textAttributes(shadowScale: shadowScale)).draw(at: origin)

        case .label(let origin, let string):
            drawBlock(of: annotation, in: ctx, shadowScale: shadowScale)
            NSAttributedString(string: string, attributes: [.font: Annotation.font(for: annotation.size),
                                                            .foregroundColor: contrastingTextColor(for: annotation.color)]).draw(at: origin)

        case .spotlight:
            break // drawn for all of them together, by `dim`
        }
    }

    /// The colored block a label's text sits on.
    static func drawBlock(of label: Annotation, in ctx: CGContext, shadowScale: CGFloat) {
        let block = label.bounds, radius = min(7 * label.size.factor, block.height / 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -shadowScale), blur: 3 * shadowScale, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        ctx.addPath(CGPath(roundedRect: block, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setFillColor(label.color.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
    }

    /// Darkens `area`, except under the spotlights.
    static func dim(_ area: CGRect, around spotlights: [CGRect], in ctx: CGContext) {
        ctx.saveGState()
        ctx.clip(to: area)
        ctx.setBlendMode(.sourceAtop) // see-through corners of window captures stay clear
        ctx.beginTransparencyLayer(in: area, auxiliaryInfo: nil)
        ctx.setBlendMode(.normal)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        ctx.fill(area)
        ctx.setBlendMode(.clear)
        for spotlight in spotlights {
            let radius = min(6, spotlight.width / 2, spotlight.height / 2)
            ctx.addPath(CGPath(roundedRect: spotlight, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// Filled, tapered arrow whose tip lands exactly on `to`.
    static func arrowPath(from start: CGPoint, to end: CGPoint, width w: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return path }
        let u = CGPoint(x: dx / length, y: dy / length)      // along the arrow
        let n = CGPoint(x: -u.y, y: u.x)                     // perpendicular
        let headLength = min(length, w * 4)
        let headHalf = w * 2.2
        let base = CGPoint(x: end.x - u.x * headLength, y: end.y - u.y * headLength)
        func offset(_ p: CGPoint, _ d: CGFloat) -> CGPoint { CGPoint(x: p.x + n.x * d, y: p.y + n.y * d) }

        path.addLines(between: [
            offset(start, w * 0.2), offset(base, w * 0.55), offset(base, headHalf), end,
            offset(base, -headHalf), offset(base, -w * 0.55), offset(start, -w * 0.2),
        ])
        path.closeSubpath()
        return path
    }

    /// Draws a CGImage upright inside a flipped context.
    static func drawImage(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: rect.minY + rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: rect)
        ctx.restoreGState()
    }

    private static func stroke(_ points: [CGPoint], in ctx: CGContext, color: CGColor, width: CGFloat) {
        guard points.count > 1 else { return }
        ctx.addPath(smoothPath(points))
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    /// A curve through the midpoints of `points`, which rounds off the corners between mouse samples.
    static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first, let last = points.last else { return path }
        path.move(to: first)
        for (a, b) in zip(points.dropFirst(), points.dropFirst(2)) {
            path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
        }
        path.addLine(to: last)
        return path
    }

    static func contrastingTextColor(for color: NSColor) -> NSColor {
        isLight(color) ? .black : .white
    }

    /// Perceived luminance above `threshold` (0…1). Yellow is ~0.77, white 1.
    static func isLight(_ color: NSColor, threshold: CGFloat = 0.7) -> Bool {
        guard let rgb = color.usingColorSpace(.sRGB) else { return false }
        return 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent > threshold
    }
}
