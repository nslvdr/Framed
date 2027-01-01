import AppKit

enum EditorCommand {
    case copy, save, close, undo, redo, copyText, pin
}

/// Interactive editing surface, drawn over the editor's background. Fits the visible region
/// (the crop, or the whole image while cropping) between the title bar and the dock, turns mouse
/// input into annotations, lets the Select tool move/resize them, and handles editor shortcuts.
final class CanvasView: NSView, NSTextFieldDelegate {
    /// Space kept clear for the title bar and the floating dock.
    static let insets = NSEdgeInsets(top: 60, left: 28, bottom: 92, right: 28)

    let document: EditorDocument
    var onCommand: (EditorCommand) -> Void = { _ in }

    private enum Gesture {
        case draw(origin: CGPoint)
        case crop(origin: CGPoint)
        case cropMove(original: CGRect, start: CGPoint)
        case cropResize(original: CGRect, edges: CropEdges, start: CGPoint)
        case move(original: Annotation, start: CGPoint)
        case handle(original: Annotation, index: Int)
        case pan(original: CGPoint, start: CGPoint)
    }

    private var gesture: Gesture?
    private var liveEditStarted = false
    private var draft: Annotation?
    private var cropDraft: CGRect?
    private var textField: NSTextField?
    private var textOrigin: CGPoint = .zero
    /// The text annotation being re-edited, hidden while its field is open.
    private var editingTextID: UUID?
    /// How far the user has zoomed in beyond the fitted size (1), and how far the view is moved.
    private var magnification: CGFloat = 1
    private var pan = CGPoint.zero
    /// What's shown on the way to a new target, and the target last seen (see `followTarget`).
    private var movingRect: CGRect?
    private var lastTarget: CGRect
    private var transition: Timer?
    private var base: (key: BaseKey, image: CGImage)?

    init(document: EditorDocument) {
        self.document = document
        lastTarget = document.outerRect
        document.zoomPercent = nil // a document reopened from a pin starts out fitted again
        super.init(frame: .zero)
        observeDocument()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Leaves the title bar strip to the window so it can still be dragged.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return local.y < Self.insets.top - 8 ? nil : super.hitTest(point)
    }

    /// Redraws whenever document state, the tool, the selection or the style changes.
    private func observeDocument() {
        withObservationTracking {
            _ = document.state
            _ = document.tool
            _ = document.selectedID
            _ = document.pendingCrop
            _ = document.color
            _ = document.size
            _ = document.textVariant
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if ![.text, .select].contains(self.document.tool) { self.endTextEditing() }
                self.followTarget()
                self.styleTextField()
                self.needsDisplay = true
                self.refreshCursor()
                self.observeDocument()
            }
        }
    }

    // MARK: Coordinate mapping

    /// The part of the image that can be drawn on.
    private var region: CGRect { document.tool == .crop ? document.imageBounds : document.state.crop }

    /// What's shown: the region, plus the backdrop around it (out of the way while cropping).
    private var shownRect: CGRect { movingRect ?? targetRect }
    private var targetRect: CGRect { document.tool == .crop ? document.imageBounds : document.outerRect }

    /// Glides to a new `targetRect` (cropped, framed, undone…) instead of jumping there.
    private func followTarget() {
        let target = targetRect
        guard target != lastTarget else { return }
        let start = movingRect ?? lastTarget
        lastTarget = target
        transition?.invalidate()
        transition = nil
        movingRect = nil
        guard window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        movingRect = start
        let began = CACurrentMediaTime(), duration = 0.22
        let timer = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.glide(from: start, to: target, progress: min((CACurrentMediaTime() - began) / duration, 1)) }
        }
        transition = timer
        RunLoop.main.add(timer, forMode: .common) // keeps going during a drag
    }

    private func glide(from start: CGRect, to target: CGRect, progress: CGFloat) {
        let eased = 1 - pow(1 - progress, 3)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * eased }
        movingRect = CGRect(x: mix(start.minX, target.minX), y: mix(start.minY, target.minY),
                            width: mix(start.width, target.width), height: mix(start.height, target.height))
        if progress == 1 {
            transition?.invalidate()
            transition = nil
            movingRect = nil
        }
        needsDisplay = true
    }

    private var available: CGRect {
        let i = Self.insets
        return CGRect(x: i.left, y: i.top, width: bounds.width - i.left - i.right, height: bounds.height - i.top - i.bottom)
    }

    /// The zoom at which everything fits the free area. Shrinks to fit, but barely enlarges: past
    /// their real size, small captures only turn blurry.
    private var fittedZoom: CGFloat {
        let shown = shownRect, available = available
        guard shown.width > 0, shown.height > 0, available.width > 0, available.height > 0 else { return 1 }
        let limit = min(max(480 / max(shown.width, shown.height), 1), 2)
        return min(available.width / shown.width, available.height / shown.height, limit)
    }

    /// Image points → view points. Centers what's shown in the free area, unless zoomed in and moved.
    private var transform: CGAffineTransform {
        let shown = shownRect, available = available
        let zoom = fittedZoom * magnification
        let room = panRoom(zoom: zoom)
        let x = min(max(pan.x, -room.width), room.width), y = min(max(pan.y, -room.height), room.height)
        let origin = CGPoint(x: (available.midX - shown.width * zoom / 2 + x).rounded(), y: (available.midY - shown.height * zoom / 2 + y).rounded())
        return CGAffineTransform(translationX: origin.x, y: origin.y)
            .scaledBy(x: zoom, y: zoom)
            .translatedBy(x: -shown.minX, y: -shown.minY)
    }

    /// How far the image can move from the center before its edge enters the free area.
    private func panRoom(zoom: CGFloat) -> CGSize {
        CGSize(width: max(0, (shownRect.width * zoom - available.width) / 2), height: max(0, (shownRect.height * zoom - available.height) / 2))
    }

    private var zoom: CGFloat { transform.a }

    // MARK: Zooming

    /// Zooms by `factor`, keeping the image point under `anchor` (view coordinates) in place.
    private func magnify(by factor: CGFloat, around anchor: CGPoint) {
        let imagePoint = anchor.applying(transform.inverted())
        let target = min(max(magnification * factor, 1), max(8 / fittedZoom, 1))
        guard target != magnification else { return }
        endTextEditing()
        magnification = target
        pan = .zero
        let moved = imagePoint.applying(transform)
        movePan(to: CGPoint(x: anchor.x - moved.x, y: anchor.y - moved.y))
        document.zoomPercent = magnification == 1 ? nil : Int((zoom * 100).rounded())
    }

    private func movePan(to target: CGPoint) {
        let room = panRoom(zoom: fittedZoom * magnification)
        pan = CGPoint(x: min(max(target.x, -room.width), room.width), y: min(max(target.y, -room.height), room.height))
        needsDisplay = true
    }

    override func magnify(with event: NSEvent) {
        magnify(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    /// Two-finger double-tap: zoom in there, or back out.
    override func smartMagnify(with event: NSEvent) {
        magnify(by: magnification > 1 ? 0 : 2.5, around: convert(event.locationInWindow, from: nil))
    }

    /// Scrolling moves a zoomed image; with ⌘ it zooms.
    override func scrollWheel(with event: NSEvent) {
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        if event.modifierFlags.contains(.command) {
            magnify(by: exp(event.scrollingDeltaY * step * 0.008), around: convert(event.locationInWindow, from: nil))
        } else if magnification > 1, gesture == nil {
            endTextEditing()
            movePan(to: CGPoint(x: pan.x + event.scrollingDeltaX * step, y: pan.y + event.scrollingDeltaY * step))
        }
    }

    /// Whether a drag moves the zoomed image instead of drawing: while Space is held.
    private var canPan: Bool {
        magnification > 1 && textField == nil && CGEventSource.keyState(.combinedSessionState, key: 49)
    }

    private func magnifyAroundCenter(by factor: CGFloat) {
        magnify(by: factor, around: CGPoint(x: available.midX, y: available.midY))
    }

    private func imagePoint(_ event: NSEvent, clamped: Bool = true) -> CGPoint {
        imagePoint(at: event.locationInWindow, clamped: clamped)
    }

    private func imagePoint(at windowPoint: CGPoint, clamped: Bool = true) -> CGPoint {
        let p = convert(windowPoint, from: nil).applying(transform.inverted())
        guard clamped else { return p }
        let r = region
        return CGPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let transform = transform
        let card = shownRect.applying(transform)
        ctx.clip(to: CGRect(x: 0, y: Self.insets.top - 8, width: bounds.width, height: bounds.height)) // a zoomed image stays out of the title bar

        if movingRect != nil {
            drawBase(in: ctx, card: card, transform: transform, backing: 1, quality: .low)
        } else if let base = cachedBase(card: card, transform: transform) {
            ctx.saveGState()
            ctx.interpolationQuality = .none // already at the display's resolution
            AnnotationRenderer.drawImage(base, in: bounds, ctx: ctx)
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.concatenate(transform)
        let picture = region
        let radius = document.tool == .crop ? 0 : document.state.backdrop?.cornerRadius(of: picture, hasClearCorners: document.showsClearCorners) ?? 0
        ctx.addPath(CGPath(roundedRect: picture, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
        document.drawMarkup(in: ctx, shadowScale: transform.a, draft: draft, hiding: editingTextID)
        // A label's block grows along with the text being typed in the field on top of it.
        if textField != nil, document.textVariant == .label {
            let label = Annotation(kind: .label(origin: textOrigin, string: liveText), color: document.color, size: document.size)
            AnnotationRenderer.drawBlock(of: label, in: ctx, shadowScale: transform.a)
        }
        ctx.restoreGState()

        if document.tool == .crop { drawCropOverlay(card: card, in: ctx) }
        if document.tool != .crop, let selected = document.selected { drawSelection(selected, in: ctx) }
    }

    /// The image, its backdrop and the shadow around them. `backing` is the size of a view point in
    /// the context's base space.
    private func drawBase(in ctx: CGContext, card: CGRect, transform: CGAffineTransform, backing: CGFloat, quality: CGInterpolationQuality) {
        // The shadow is drawn around the image only, so see-through corners (window captures) show
        // the wall behind them, as they will in the exported file.
        ctx.saveGState()
        ctx.addRect(bounds)
        ctx.addRect(card)
        ctx.clip(using: .evenOdd)
        ctx.setShadow(offset: CGSize(width: 0, height: -24 * backing), blur: 60 * backing, color: NSColor.black.withAlphaComponent(0.55).cgColor)
        ctx.setFillColor(.black)
        ctx.fill(card)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.clip(to: card)
        ctx.concatenate(transform)
        ctx.interpolationQuality = quality
        if document.tool == .crop {
            AnnotationRenderer.drawImage(document.image, in: document.imageBounds, ctx: ctx)
        } else {
            document.drawBase(in: ctx, shadowScale: transform.a * backing)
        }
        ctx.restoreGState()
    }

    /// Everything `drawBase` depends on.
    private struct BaseKey: Equatable {
        let size: CGSize, card: CGRect, transform: CGAffineTransform, backing: CGFloat
        let crop: CGRect, backdrop: Backdrop?, isCropping: Bool
    }

    /// `drawBase` as a bitmap of the whole view, kept until something in it changes. Scaling down a
    /// large capture takes far longer than a frame, which would make every drag lag.
    private func cachedBase(card: CGRect, transform: CGAffineTransform) -> CGImage? {
        let backing = window?.backingScaleFactor ?? 1
        let key = BaseKey(size: bounds.size, card: card, transform: transform, backing: backing,
                          crop: document.state.crop, backdrop: document.state.backdrop, isCropping: document.tool == .crop)
        if let base, base.key == key { return base.image }

        let width = Int((bounds.width * backing).rounded()), height = Int((bounds.height * backing).rounded())
        let space = window?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: backing, y: -backing)
        // Up close, show the actual pixels.
        drawBase(in: ctx, card: card, transform: transform, backing: backing, quality: transform.a > 3 ? .none : .high)
        guard let image = ctx.makeImage() else { return nil }
        base = (key, image)
        return image
    }

    private func drawCropOverlay(card: CGRect, in ctx: CGContext) {
        let crop = (cropDraft ?? document.visibleCrop).applying(transform)
        let dim = CGMutablePath()
        dim.addRect(card)
        dim.addRect(crop)
        ctx.addPath(dim)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.5).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.setLineWidth(1)
        if cropDraft != nil { // thirds, to compose by while dragging
            func lines(offset: CGFloat) -> [CGPoint] {
                [1, 2].flatMap { (third: CGFloat) -> [CGPoint] in
                    let x = (crop.minX + crop.width * third / 3).rounded() + offset, y = (crop.minY + crop.height * third / 3).rounded() + offset
                    return [CGPoint(x: x, y: crop.minY), CGPoint(x: x, y: crop.maxY), CGPoint(x: crop.minX, y: y), CGPoint(x: crop.maxX, y: y)]
                }
            }
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.25).cgColor)
            ctx.strokeLineSegments(between: lines(offset: 1.5))
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor)
            ctx.strokeLineSegments(between: lines(offset: 0.5))
        }
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.stroke(crop.insetBy(dx: -1.5, dy: -1.5))
        ctx.setStrokeColor(.white)
        ctx.stroke(crop.insetBy(dx: -0.5, dy: -0.5))

        // Grab handles: L-shaped corners and short bars at the middle of each side.
        let arm = min(18, crop.width / 3, crop.height / 3)
        let handles = CGMutablePath()
        for (x, y, sx, sy) in [(crop.minX, crop.minY, 1.0, 1.0), (crop.maxX, crop.minY, -1.0, 1.0),
                               (crop.maxX, crop.maxY, -1.0, -1.0), (crop.minX, crop.maxY, 1.0, -1.0)] {
            handles.addLines(between: [CGPoint(x: x + sx * arm, y: y), CGPoint(x: x, y: y), CGPoint(x: x, y: y + sy * arm)])
        }
        handles.move(to: CGPoint(x: crop.midX - arm / 2, y: crop.minY)); handles.addLine(to: CGPoint(x: crop.midX + arm / 2, y: crop.minY))
        handles.move(to: CGPoint(x: crop.midX - arm / 2, y: crop.maxY)); handles.addLine(to: CGPoint(x: crop.midX + arm / 2, y: crop.maxY))
        handles.move(to: CGPoint(x: crop.minX, y: crop.midY - arm / 2)); handles.addLine(to: CGPoint(x: crop.minX, y: crop.midY + arm / 2))
        handles.move(to: CGPoint(x: crop.maxX, y: crop.midY - arm / 2)); handles.addLine(to: CGPoint(x: crop.maxX, y: crop.midY + arm / 2))
        ctx.addPath(handles)
        ctx.setStrokeColor(.white)
        ctx.setLineWidth(4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setShadow(offset: .zero, blur: 3, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        ctx.strokePath()
    }

    private func drawSelection(_ annotation: Annotation, in ctx: CGContext) {
        let accent = Theme.terracotta.cgColor
        let outline = annotation.bounds.applying(transform).insetBy(dx: -4, dy: -4)
        ctx.saveGState()
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.stroke(outline.insetBy(dx: 0.5, dy: 0.5))
        ctx.restoreGState()

        for handle in annotation.handles.map({ $0.applying(transform) }) {
            let box = CGRect(x: handle.x - 4.5, y: handle.y - 4.5, width: 9, height: 9)
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.setFillColor(.white)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.5)
            ctx.drawPath(using: .fillStroke)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        endTextEditing()
        needsDisplay = true
    }

    // MARK: Cursor

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { updateCursor(at: event.locationInWindow) }

    /// Re-evaluates the cursor without a mouse event, e.g. after a keyboard tool switch.
    private func refreshCursor() {
        guard let window, window.isKeyWindow, gesture == nil else { return }
        let location = window.mouseLocationOutsideOfEventStream
        if bounds.contains(convert(location, from: nil)) { updateCursor(at: location) }
    }

    private func updateCursor(at windowPoint: CGPoint) {
        if canPan { return NSCursor.openHand.set() }
        let p = convert(windowPoint, from: nil).applying(transform.inverted())
        let overImage = region.contains(p)
        let overHandle = handleIndex(at: p) != nil
        if document.tool.selectsNewAnnotations, overHandle || isOverSelection(p) {
            return (overHandle ? NSCursor.crosshair : .openHand).set()
        }
        switch document.tool {
        case .select:
            let overAnnotation = document.annotation(at: p, tolerance: 4 / zoom) != nil
            (overHandle ? NSCursor.crosshair : overAnnotation ? .openHand : .arrow).set()
        case .text:
            let overText = textAnnotation(at: p) != nil
            (overImage ? (overText ? NSCursor.pointingHand : .iBeam) : .arrow).set()
        case .crop:
            let edges = cropEdges(at: p)
            (!edges.isEmpty ? edges.cursor : isOverMovableCrop(p) ? .openHand : overImage ? .crosshair : .arrow).set()
        default:
            (overImage ? NSCursor.crosshair : .arrow).set()
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        document.showsOptions = false
        document.showsBackdrop = false
        if textField != nil {
            endTextEditing()
            if document.tool == .text { return } // with the Text tool, a click just finishes the text
        }
        if canPan {
            gesture = .pan(original: pan, start: convert(event.locationInWindow, from: nil))
            NSCursor.closedHand.set()
            return
        }
        let p = imagePoint(event)
        let raw = imagePoint(event, clamped: false)
        let onImage = region.contains(raw)
        // What was just drawn can be adjusted right away, without switching to Select.
        if let selected = document.selected, document.tool != .crop {
            if let index = handleIndex(at: raw) {
                gesture = .handle(original: selected, index: index)
                return
            }
            if document.tool != .select {
                if isOverSelection(raw) {
                    gesture = .move(original: selected, start: p)
                    NSCursor.closedHand.set()
                    return
                }
                document.select(nil)
            }
        }
        switch document.tool {
        case .select:
            if let hit = document.annotation(at: raw, tolerance: 4 / zoom) {
                if event.clickCount == 2, hit.kind.text != nil {
                    beginTextEditing(editing: hit)
                    return
                }
                document.select(hit)
                gesture = .move(original: hit, start: p)
                NSCursor.closedHand.set()
            } else {
                document.select(nil)
            }
        case .text:
            if let hit = textAnnotation(at: raw) {
                beginTextEditing(editing: hit)
            } else if onImage {
                beginTextEditing(at: p)
            }
        case .step:
            guard onImage else { return }
            let step = Annotation(kind: .step(center: p, number: document.nextStepNumber), color: document.color, size: document.size)
            document.add(step)
            document.select(step)
            gesture = .move(original: step, start: p) // keep holding to fine-tune where it lands
            liveEditStarted = true // part of the same undo step as placing it
        case .crop where event.clickCount == 2 && document.visibleCrop.contains(raw):
            document.finishCrop()
        case .crop:
            let edges = cropEdges(at: raw)
            if !edges.isEmpty {
                gesture = .cropResize(original: document.visibleCrop, edges: edges, start: raw)
            } else if isOverMovableCrop(raw) {
                gesture = .cropMove(original: document.visibleCrop, start: raw)
                NSCursor.closedHand.set()
            } else {
                gesture = .crop(origin: p)
            }
        default:
            gesture = .draw(origin: p)
            draft = makeDraft(from: p, to: p, constrained: false)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        drag(to: event.locationInWindow, modifiers: event.modifierFlags)
    }

    /// Shift straightens what's being drawn right away, without waiting for the mouse to move.
    override func flagsChanged(with event: NSEvent) {
        switch gesture {
        case .draw, .handle, .crop: drag(to: window?.mouseLocationOutsideOfEventStream ?? event.locationInWindow, modifiers: event.modifierFlags)
        default: super.flagsChanged(with: event)
        }
    }

    private func drag(to location: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard let gesture else { return }
        let p = imagePoint(at: location)
        switch gesture {
        case .draw(let origin):
            draft = makeDraft(from: origin, to: p, constrained: modifiers.contains(.shift))
            needsDisplay = true
        case .crop(let origin):
            cropDraft = CGRect(corners: origin, modifiers.contains(.shift) ? Annotation.squared(p, from: origin) : p)
            needsDisplay = true
        case .cropMove(let original, let start):
            let raw = imagePoint(at: location, clamped: false), all = document.imageBounds
            cropDraft = original.offsetBy(dx: min(max(raw.x - start.x, all.minX - original.minX), all.maxX - original.maxX),
                                          dy: min(max(raw.y - start.y, all.minY - original.minY), all.maxY - original.maxY))
            needsDisplay = true
        case .cropResize(let original, let edges, let start):
            let raw = imagePoint(at: location, clamped: false)
            cropDraft = edges.resizing(original, by: CGVector(dx: raw.x - start.x, dy: raw.y - start.y), within: document.imageBounds)
            needsDisplay = true
        case .pan(let original, let start):
            let mouse = convert(location, from: nil)
            movePan(to: CGPoint(x: original.x + mouse.x - start.x, y: original.y + mouse.y - start.y))
        case .move(_, let start) where !liveEditStarted && modifiers.contains(.option):
            // ⌥-drag leaves the original where it is and drags a copy.
            document.duplicateSelected(offset: 0)
            guard let copy = document.selected else { return }
            self.gesture = .move(original: copy, start: start)
            liveEditStarted = true // part of the same undo step as copying it
            document.replaceLive(copy.offsetBy(dx: p.x - start.x, dy: p.y - start.y))
        case .move(let original, let start):
            // Uses the clamped point, so the grabbed spot always stays on the image.
            startLiveEditIfNeeded()
            document.replaceLive(original.offsetBy(dx: p.x - start.x, dy: p.y - start.y))
        case .handle(let original, let index):
            startLiveEditIfNeeded()
            document.replaceLive(original.movingHandle(index, to: p, constrained: modifiers.contains(.shift)))
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            gesture = nil
            liveEditStarted = false
            draft = nil
            cropDraft = nil
            needsDisplay = true
            updateCursor(at: event.locationInWindow)
        }
        switch gesture {
        case .crop:
            // A freshly drawn crop applies and returns to the previous tool.
            if let cropDraft, cropDraft.width >= 4, cropDraft.height >= 4 {
                document.pendingCrop = cropDraft
                document.finishCrop()
            }
        case .cropResize, .cropMove:
            // Adjustments stay pending in crop mode so several sides can be adjusted, then applied together.
            if let cropDraft, cropDraft.width >= 4, cropDraft.height >= 4 {
                document.pendingCrop = cropDraft
            }
        case .draw:
            if let draft, draft.isMeaningful {
                document.add(draft)
                if document.tool.selectsNewAnnotations { document.select(draft) }
            }
        case .handle:
            // Don't let resizing collapse an annotation into an invisible, ungrabbable sliver.
            if liveEditStarted, document.selected?.isMeaningful == false { document.cancelLiveEdit() }
        default:
            break
        }
    }

    /// Right-click on an annotation: what can be done with it.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard gesture == nil, textField == nil, document.tool != .crop,
              let hit = document.annotation(at: imagePoint(event, clamped: false), tolerance: 4 / zoom) else { return nil }
        document.select(hit)
        let menu = NSMenu()
        for (title, action) in [("Duplicate", #selector(duplicateSelection)), ("Bring to Front", #selector(bringSelectionToFront)),
                                ("Send to Back", #selector(sendSelectionToBack)), ("Delete", #selector(deleteSelection))] {
            if action == #selector(deleteSelection) { menu.addItem(.separator()) }
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return menu
    }

    @objc private func duplicateSelection() { document.duplicateSelected() }
    @objc private func bringSelectionToFront() { document.moveSelected(toFront: true) }
    @objc private func sendSelectionToBack() { document.moveSelected(toFront: false) }
    @objc private func deleteSelection() { document.deleteSelected() }

    private func startLiveEditIfNeeded() {
        guard !liveEditStarted else { return }
        liveEditStarted = true
        document.beginLiveEdit()
    }

    /// Crop edges under `p` (image points); 6pt grab distance on screen.
    private func cropEdges(at p: CGPoint) -> CropEdges {
        CropEdges.hit(p, rect: document.visibleCrop, tolerance: 6 / zoom)
    }

    /// Whether `p` is inside a crop smaller than the image, which can be dragged around.
    private func isOverMovableCrop(_ p: CGPoint) -> Bool {
        document.visibleCrop != document.imageBounds && document.visibleCrop.contains(p)
    }

    /// Whether `p` grabs the annotation that is already selected.
    private func isOverSelection(_ p: CGPoint) -> Bool {
        document.selected?.contains(p, tolerance: 4 / zoom) == true
    }

    private func textAnnotation(at p: CGPoint) -> Annotation? {
        guard let hit = document.annotation(at: p, tolerance: 2 / zoom), hit.kind.text != nil else { return nil }
        return hit
    }

    private func handleIndex(at p: CGPoint) -> Int? {
        guard let selected = document.selected else { return nil }
        return selected.handles.firstIndex { hypot($0.x - p.x, $0.y - p.y) <= 7 / zoom }
    }

    /// Builds the in-progress annotation for the current tool. `constrained` (Shift) gives straight
    /// lines in 45° steps, and squares.
    private func makeDraft(from origin: CGPoint, to p: CGPoint, constrained: Bool) -> Annotation? {
        func box() -> CGRect { CGRect(corners: origin, constrained ? Annotation.squared(p, from: origin) : p) }
        func line() -> CGPoint { constrained ? Annotation.snapped(p, from: origin) : p }
        func stroke(_ points: [CGPoint]) -> [CGPoint] { constrained ? [origin, line()] : points + [p] }

        let kind: Annotation.Kind
        switch (document.tool, draft?.kind) {
        case (.arrow, _): kind = document.variant == .line ? .line(from: origin, to: line()) : .arrow(from: origin, to: line())
        case (.rect, _): kind = .rect(box()).converted(to: document.variant ?? .rectangle)
        case (.pixelate, _): kind = document.variant == .cover ? .cover(box()) : .pixelate(box())
        case (.pen, .pen(let points)?): kind = .pen(stroke(points))
        case (.pen, _): kind = .pen([p])
        case (.highlighter, .highlighter(let points)?): kind = .highlighter(stroke(points))
        case (.highlighter, _): kind = .highlighter([p])
        default: return nil
        }
        return Annotation(kind: kind, color: document.color, size: document.size)
    }

    // MARK: Text

    /// Re-opens an existing text annotation for editing, in its own style.
    private func beginTextEditing(editing annotation: Annotation) {
        guard let (origin, string) = annotation.kind.text else { return }
        document.select(nil)
        document.adoptStyle(of: annotation)
        editingTextID = annotation.id
        beginTextEditing(at: origin, text: string)
        needsDisplay = true
    }

    private func beginTextEditing(at p: CGPoint, text: String = "") {
        let field = NSTextField(string: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.usesSingleLineMode = false
        field.cell?.wraps = false
        let viewPoint = p.applying(transform)
        field.frame.origin = CGPoint(x: viewPoint.x - 2, y: viewPoint.y)
        textOrigin = p
        textField = field
        addSubview(field)
        styleTextField()
        window?.makeFirstResponder(field)
    }

    /// Keeps the open text field in the current color and size.
    private func styleTextField() {
        guard let field = textField else { return }
        field.font = NSFont.systemFont(ofSize: Annotation.font(for: document.size).pointSize * zoom, weight: .bold)
        let isLabel = document.textVariant == .label
        field.textColor = isLabel ? AnnotationRenderer.contrastingTextColor(for: document.color) : document.color
        fitTextField()
    }

    func controlTextDidChange(_ notification: Notification) {
        fitTextField()
    }

    /// The text typed so far. An empty last line isn't measured on its own, so it gets a space to hold it open.
    private var liveText: String {
        let text = textField?.currentEditor()?.string ?? textField?.stringValue ?? ""
        return text.isEmpty || text.hasSuffix("\n") ? text + " " : text
    }

    /// Sizes the field to the text being typed plus room for the next characters, so it never
    /// scrolls and hides what's already written. `sizeToFit` can't be used: it measures the
    /// committed value, not the live field-editor text.
    private func fitTextField() {
        guard let field = textField, let font = field.font else { return }
        let measured = NSAttributedString(string: liveText, attributes: [.font: font]).size()
        needsDisplay = true
        field.setFrameSize(CGSize(width: ceil(measured.width) + font.pointSize * 1.5, height: ceil(measured.height) + 4))
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        endTextEditing()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(cancelOperation(_:)) {
            endTextEditing(commit: false)
            return true
        }
        // Return finishes the text; Shift-Return (or Option-Return, natively) starts a new line.
        if selector == #selector(insertNewline(_:)), NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
            textView.insertNewlineIgnoringFieldEditor(nil)
            return true
        }
        return false
    }

    /// Commits (or discards) the text currently being typed, if any. Re-edited text that ends
    /// up empty is deleted.
    func endTextEditing(commit: Bool = true) {
        guard let field = textField else { return }
        textField = nil
        let editedID = editingTextID
        editingTextID = nil
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
        guard commit else { return }

        let (color, size) = (document.color, document.size)
        let kind = Annotation.Kind.text(origin: textOrigin, string: text).converted(to: document.textVariant)
        if let editedID {
            if text.isEmpty { return document.remove(editedID) }
            guard let existing = document.state.annotations.first(where: { $0.id == editedID }),
                  existing.kind.text?.string != text || existing.kind.variant != document.textVariant || existing.color != color || existing.size != size else { return }
            document.update(editedID) {
                $0.kind = kind
                $0.color = color
                $0.size = size
            }
        } else if !text.isEmpty {
            document.add(Annotation(kind: kind, color: color, size: size))
        }
    }

    // MARK: Keyboard

    /// Undo that first settles in-progress work: cancels a drag, commits typed text, and
    /// discards pending crop adjustments before touching history. Used by ⌘Z and the dock.
    func undo() {
        if gesture != nil { abortGesture() }
        endTextEditing()
        if document.pendingCrop != nil { document.pendingCrop = nil } else { document.undo() }
    }

    func redo() {
        if gesture != nil { abortGesture() }
        endTextEditing()
        document.redo()
    }

    /// Cancels an in-progress drag, restoring anything it changed live.
    private func abortGesture() {
        if liveEditStarted { document.cancelLiveEdit() }
        gesture = nil
        liveEditStarted = false
        draft = nil
        cropDraft = nil
        needsDisplay = true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // By position: on some layouts (French, for one) the digits need Shift.
        if mods.subtracting(.shift) == .command, [29, 82].contains(event.keyCode) {
            magnifyAroundCenter(by: 0)
            return true
        }
        switch (mods, event.charactersIgnoringModifiers?.lowercased()) {
        case ([.command], "c"), ([.control], "c"): onCommand(.copy)
        case ([.command], "s"): onCommand(.save)
        case ([.command], "w"): onCommand(.close)
        case ([.command], "d") where textField == nil: document.duplicateSelected()
        case ([.command], "="), ([.command], "+"), ([.command, .shift], "+"), ([.command, .shift], "="): magnifyAroundCenter(by: 1.5)
        case ([.command], "-"): magnifyAroundCenter(by: 1 / 1.5)
        case ([.command, .shift], "c"): onCommand(.copyText)
        case ([.command], "p"): onCommand(.pin)
        case ([.command], "z"): undo()
        case ([.command, .shift], "z"): redo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Key codes of 1 to 8.
    private static let numberRow: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28]

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { refreshCursor() } else { super.keyUp(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        if document.showsShortcuts { // any key puts the card away; Esc and ? do nothing else
            document.showsShortcuts = false
            if event.keyCode == 53 || event.characters == "?" { return }
        } else if event.characters == "?" {
            document.showsShortcuts = true
            return
        }
        switch event.keyCode {
        case 53: // Esc: abort a drag, close the popover, deselect, leave crop mode, then close the editor
            if gesture != nil { abortGesture() }
            else if document.isOptionsVisible { document.showsOptions = false }
            else if document.showsBackdrop { document.showsBackdrop = false }
            else if document.selectedID != nil { document.select(nil) }
            else if document.tool == .crop { document.cancelCrop() }
            else { onCommand(.close) }
            return
        case 36, 76: // Return / Enter: finish cropping, otherwise copy
            if document.tool == .crop { document.finishCrop() } else { onCommand(.copy) }
            return
        case 51, 117: // Delete / Forward Delete
            document.deleteSelected()
            return
        case 123...126 where document.selectedID != nil && gesture == nil: // arrow keys nudge the selection
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let (dx, dy): (CGFloat, CGFloat) = [123: (-step, 0), 124: (step, 0), 125: (0, step), 126: (0, -step)][event.keyCode]!
            document.nudgeSelected(dx: dx, dy: dy, continuing: event.isARepeat)
            return
        case 48 where document.tool != .crop && gesture == nil: // Tab: step through the annotations
            document.selectNext(backwards: event.modifierFlags.contains(.shift))
            return
        case 49: // Space, held: drag to move a zoomed image
            refreshCursor()
            return
        default:
            break
        }
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        // The number row picks a color, by position for the same reason as ⌘0.
        if mods.isEmpty, gesture == nil, document.hasStyleOptions,
           let index = Self.numberRow.firstIndex(of: event.keyCode), index < Annotation.palette.count {
            document.setColor(Annotation.palette[index])
            return
        }
        if mods.isEmpty, gesture == nil, let char = event.charactersIgnoringModifiers?.lowercased().first,
           let tool = Tool.allCases.first(where: { $0.key == char }) {
            // Again: the tool's other shape.
            if document.tool != tool { document.tool = tool } else if !event.isARepeat { document.switchVariant() }
            return
        }
        if mods.isEmpty, gesture == nil, event.charactersIgnoringModifiers?.lowercased() == "f" {
            document.toggleBackdropOptions()
            return
        }
        super.keyDown(with: event)
    }
}
