import AppKit

/// What a capture can be presented on: a softly lit wall with some room around the picture, which
/// is either hung in Framed's own picture frame or left as a plain rounded card.
struct Backdrop: Equatable, Codable {
    enum Wall: String, CaseIterable, Identifiable, Codable {
        case terracotta, sun, cream, sage, sky, plum, ink

        var id: Self { self }
        var title: String { rawValue.capitalized }
        /// Where the light falls, and the color it fades to.
        var colors: (lit: NSColor, edge: NSColor) {
            switch self {
            case .terracotta: (NSColor(hex: 0xE58A5C), NSColor(hex: 0xA94B26))
            case .sun: (NSColor(hex: 0xFFD9A0), NSColor(hex: 0xEE8F4B))
            case .cream: (NSColor(hex: 0xFFFBF3), NSColor(hex: 0xEADBC2))
            case .sage: (NSColor(hex: 0xBFD0B4), NSColor(hex: 0x6F8C72))
            case .sky: (NSColor(hex: 0xBFDDEB), NSColor(hex: 0x5E93B5))
            case .plum: (NSColor(hex: 0xA886B5), NSColor(hex: 0x54366B))
            case .ink: (NSColor(hex: 0x45454F), NSColor(hex: 0x17171D))
            }
        }
    }

    enum Room: Int, CaseIterable, Identifiable, Codable {
        case snug, medium, wide
        var id: Self { self }
        var title: String { ["Snug", "Medium", "Wide"][rawValue] }
        fileprivate var fraction: CGFloat { [0.05, 0.09, 0.15][rawValue] }
    }

    var wall = Wall.sun
    var room = Room.medium
    /// In a picture frame, or a plain card.
    var isHung = true

    // MARK: Metrics, relative to the picture so any size of capture is framed alike

    private static func base(_ picture: CGRect) -> CGFloat { (picture.width + picture.height) / 2 }
    private func frameWidth(_ picture: CGRect) -> CGFloat { min(max(Self.base(picture) * 0.012, 4), 14) }
    private func matWidth(_ picture: CGRect) -> CGFloat { frameWidth(picture) * 1.6 }

    /// The whole area including the wall, aligned to pixels.
    func outerRect(around picture: CGRect, scale: CGFloat) -> CGRect {
        let margin = max(Self.base(picture) * room.fraction, 14) + (isHung ? frameWidth(picture) + matWidth(picture) : 0)
        let aligned = (margin * scale).rounded() / scale
        return picture.insetBy(dx: -aligned, dy: -aligned)
    }

    /// How much the picture's corners are rounded.
    func cornerRadius(of picture: CGRect, hasClearCorners: Bool) -> CGFloat {
        isHung || hasClearCorners ? 0 : frameWidth(picture)
    }

    // MARK: Drawing (y-down context, see AnnotationRenderer)

    /// Draws the wall and the frame, then `content` clipped to the picture. `shadowScale` is the
    /// size of one image point in the context's base space, which shadows are measured in.
    /// `hasClearCorners` (window captures) keeps the picture's own outline instead of rounding it.
    func draw(around picture: CGRect, scale: CGFloat, shadowScale: CGFloat, hasClearCorners: Bool, in ctx: CGContext, content: () -> Void) {
        let outer = outerRect(around: picture, scale: scale)
        drawWall(in: outer, ctx: ctx)

        let frame = frameWidth(picture), mat = matWidth(picture)
        func shadow(_ offset: CGFloat, _ blur: CGFloat, _ alpha: CGFloat) {
            ctx.setShadow(offset: CGSize(width: 0, height: -offset * frame * shadowScale), blur: blur * frame * shadowScale,
                          color: Theme.inkDeep.withAlphaComponent(alpha).cgColor)
        }
        func fill(_ rect: CGRect, radius: CGFloat, _ color: NSColor) {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.setFillColor(color.cgColor)
            ctx.fillPath()
        }

        ctx.saveGState()
        if isHung {
            let board = picture.insetBy(dx: -mat, dy: -mat), edge = board.insetBy(dx: -frame, dy: -frame)
            ctx.saveGState()
            shadow(1.6, 4.5, 0.45)
            fill(edge.offsetBy(dx: 0, dy: frame * 0.35), radius: frame * 0.5, Theme.terracottaDeep)
            ctx.restoreGState()
            fill(edge, radius: frame * 0.5, Theme.terracotta)
            fill(board.insetBy(dx: -frame * 0.12, dy: -frame * 0.12), radius: 0, Theme.terracottaDeep) // inner bevel
            fill(board, radius: 0, Theme.cream)
            // The mat's cut edge: a hairline that keeps light pictures from melting into it.
            ctx.setStrokeColor(Theme.ink.withAlphaComponent(0.16).cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(picture.insetBy(dx: -0.5, dy: -0.5))
            ctx.clip(to: picture)
            content()
        } else if hasClearCorners {
            shadow(1.6, 5, 0.5)
            ctx.beginTransparencyLayer(in: outer, auxiliaryInfo: nil) // one shadow, following the window's shape
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.clip(to: picture)
            content()
            ctx.endTransparencyLayer()
        } else {
            let radius = cornerRadius(of: picture, hasClearCorners: false)
            ctx.saveGState()
            shadow(1.6, 5, 0.5)
            fill(picture, radius: radius, .black)
            ctx.restoreGState()
            ctx.addPath(CGPath(roundedRect: picture, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.clip()
            content()
        }
        ctx.restoreGState()
    }

    /// Light falling from above, like a gallery spot.
    private func drawWall(in rect: CGRect, ctx: CGContext) {
        let (lit, edge) = wall.colors
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [lit.cgColor, edge.cgColor] as CFArray, locations: [0, 1]) else { return }
        let center = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.15)
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                               endRadius: hypot(rect.width / 2, rect.height * 0.85), options: .drawsAfterEndLocation)
        ctx.restoreGState()
    }

    // MARK: Last choice

    /// The look used last, offered again for the next capture.
    @MainActor static var preferred: Backdrop {
        get { UserDefaults.standard.data(forKey: "backdrop").flatMap { try? JSONDecoder().decode(Backdrop.self, from: $0) } ?? Backdrop() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "backdrop") }
    }
}
