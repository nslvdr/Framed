import AppKit

/// Transparent full-screen panel hosting the selection overlay for one display.
/// The live screen stays visible underneath; only selection UI is drawn on top. It is a
/// non-activating panel, so it takes keyboard input without deactivating the app being captured.
final class OverlayWindow: NSPanel {
    init(screen: NSScreen, content: NSView) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        ignoresMouseEvents = false // capture clicks even over fully transparent pixels
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        acceptsMouseMovedEvents = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        contentView = content
    }

    override var canBecomeKey: Bool { true }

    /// AppKit would otherwise push the window below the menu bar, misaligning the overlay.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Selection UI over the live screen; `frozen` (taken at hotkey time) is what gets captured and
/// feeds the loupe. Nothing is drawn until the user drags. Drag selects an area (hold Space to move
/// it, Shift for a square, Option to grow it from its center); Space toggles window mode (click a
/// highlighted window) and T text mode (copies the text in the area); Esc or a right-click cancels. Coordinates are view-local (y up).
final class OverlayView: NSView {
    enum Outcome {
        case area(CGRect)
        /// An area to copy the text from.
        case text(CGRect)
        case window(WindowTarget)
    }

    private let frozen: CGImage
    private let windows: [WindowTarget]
    var onFinish: (Outcome?) -> Void = { _ in }
    /// Space (window) or T (text) was pressed; the coordinator switches every display's overlay.
    var onToggleMode: (CaptureMode) -> Void = { _ in }

    /// The area captured last time on this display: Return captures it again.
    var lastSelection: CGRect?

    /// The capture goes to the clipboard, which the size badge then says. Holding ⌃ does the same.
    var copies = false

    /// Shift is still down from the shortcut that started the capture, so it doesn't ask for a square yet.
    private var ignoresShift = NSEvent.modifierFlags.contains(.shift)

    private var dragStart: CGPoint?
    /// Space is held during a drag: the whole selection follows the mouse instead of resizing.
    private var isMovingSelection = false
    private var selection: CGRect?
    private var hovered: WindowTarget?
    private var mouse: CGPoint?

    private var windowMode: Bool { mode == .window }

    var mode = CaptureMode.area {
        didSet {
            selection = nil
            syncMouse()
        }
    }

    init(frame: CGRect, frozen: CGImage, windows: [WindowTarget]) {
        self.frozen = frozen
        self.windows = windows
        super.init(frame: frame)
    }

    /// Picks up the current mouse position without waiting for a move event, so the loupe and
    /// window highlight are right immediately.
    func syncMouse() {
        guard let window else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        mouse = bounds.contains(p) ? p : nil
        if mouse != nil { currentCursor.set() } // right away, before the mouse moves
        hovered = windowMode ? mouse.flatMap { m in windows.first { $0.frame.contains(m) } } : nil
        needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { currentCursor.set() }

    private var currentCursor: NSCursor {
        switch mode {
        case .window: .pointingHand
        case .text: .iBeam
        case .area, .screen: .crosshair
        }
    }

    override func mouseMoved(with event: NSEvent) {
        currentCursor.set()
        let p = point(event)
        mouse = p
        hovered = windowMode ? windows.first { $0.frame.contains(p) } : nil
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseExited(with event: NSEvent) {
        mouse = nil
        hovered = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if !event.modifierFlags.contains(.shift) { ignoresShift = false }
        dragStart = windowMode ? nil : point(event)
        mouse = point(event)
        isMovingSelection = false
        selection = nil
    }

    override func rightMouseDown(with event: NSEvent) { onFinish(nil) }

    override func mouseDragged(with event: NSEvent) {
        guard !windowMode, let start = dragStart else { return }
        currentCursor.set()
        let p = point(event)
        if isMovingSelection, let mouse, let selection {
            // Clamped as a whole, so the selection keeps its size at the edges of the display.
            let dx = min(max(p.x - mouse.x, bounds.minX - selection.minX), bounds.maxX - selection.maxX)
            let dy = min(max(p.y - mouse.y, bounds.minY - selection.minY), bounds.maxY - selection.maxY)
            self.selection = selection.offsetBy(dx: dx, dy: dy)
            dragStart = CGPoint(x: start.x + dx, y: start.y + dy)
        }
        mouse = p
        if !isMovingSelection { updateSelection(modifiers: event.modifierFlags) }
        needsDisplay = true
    }

    /// Shift and Option reshape the selection right away, without waiting for the mouse to move.
    override func flagsChanged(with event: NSEvent) {
        if !event.modifierFlags.contains(.shift) { ignoresShift = false }
        needsDisplay = true // the badge follows ⌃
        guard selection != nil, !isMovingSelection else { return }
        updateSelection(modifiers: event.modifierFlags)
    }

    private func updateSelection(modifiers: NSEvent.ModifierFlags) {
        guard let start = dragStart, let mouse else { return }
        let rect = Geometry.selection(from: start, to: mouse, square: modifiers.contains(.shift) && !ignoresShift,
                                      fromCenter: modifiers.contains(.option), within: bounds)
        if rect.width >= 3 || rect.height >= 3 { selection = rect }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStart = nil
            isMovingSelection = false
        }
        if windowMode {
            if let hovered { onFinish(.window(hovered)) }
        } else if let selection, selection.width >= 3, selection.height >= 3 {
            onFinish(mode == .text ? .text(selection) : .area(selection))
        } else {
            self.selection = nil // a click or tiny drag: keep waiting for a real selection
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onFinish(nil) // Esc
        case 36, 76: // Return: the same area as last time
            guard dragStart == nil, mode != .window, let lastSelection, bounds.contains(lastSelection) else { return }
            onFinish(mode == .text ? .text(lastSelection) : .area(lastSelection))
        case 49 where dragStart != nil: isMovingSelection = selection != nil // Space, held during a drag
        case 49 where !event.isARepeat: onToggleMode(.window) // Space toggles window mode, like the system tool
        case _ where event.charactersIgnoringModifiers?.lowercased() == "t" && dragStart == nil && !event.isARepeat: onToggleMode(.text)
        default: break
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { isMovingSelection = false }
    }

    /// Mouse location clamped to the view so drags can't leave the display.
    private func point(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x, bounds.minX), bounds.maxX), y: min(max(p.y, bounds.minY), bounds.maxY))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if let selection {
            dim(around: selection, in: ctx)
            // A dark hairline around a white one, so the edge shows on any background.
            ctx.setLineWidth(1)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.stroke(selection.insetBy(dx: -1.5, dy: -1.5))
            ctx.setStrokeColor(.white)
            ctx.stroke(selection.insetBy(dx: -0.5, dy: -0.5))
            drawBadge(mode == .text ? "Copy text" : pixelSize(of: selection) + copyHint, below: selection)
            if let mouse, !isMovingSelection { drawLoupe(at: mouse, in: ctx) }
        } else if let hovered {
            let highlight = hovered.frame.intersection(bounds)
            dim(around: highlight, in: ctx)
            ctx.setFillColor(Theme.terracotta.withAlphaComponent(0.14).cgColor)
            ctx.fill(highlight)
            ctx.setStrokeColor(Theme.terracotta.cgColor)
            ctx.setLineWidth(3)
            ctx.stroke(highlight.insetBy(dx: 1.5, dy: 1.5))
            drawBadge([hovered.appName, pixelSize(of: hovered.frame) + copyHint].compactMap { $0 }.joined(separator: "  "), centeredIn: highlight)
        }
    }

    /// Darkens everything except `rect`, so what will be captured stands out.
    private func dim(around rect: CGRect, in ctx: CGContext) {
        ctx.addRect(bounds)
        ctx.addRect(rect)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.32).cgColor)
        ctx.fillPath(using: .evenOdd)
    }

    private var copyHint: String { copies || NSEvent.modifierFlags.contains(.control) ? "  Copy" : "" }

    /// Size in pixels, matching the size shown in the editor.
    private func pixelSize(of rect: CGRect) -> String {
        let scale = CGFloat(frozen.width) / bounds.width
        let size = bounds.contains(rect)
            ? Geometry.pixelRect(forViewRect: rect, viewSize: bounds.size, imageSize: CGSize(width: frozen.width, height: frozen.height)).size
            : CGSize(width: rect.width * scale, height: rect.height * scale) // a window partly off this display
        return "\(Int(size.width)) × \(Int(size.height))"
    }

    /// A small ink label: tucked under the bottom-right corner of `rect`, or in the middle of it.
    private func drawBadge(_ string: String, below rect: CGRect? = nil, centeredIn center: CGRect? = nil) {
        let text = NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: Theme.cream,
        ])
        let size = CGSize(width: ceil(text.size().width) + 16, height: ceil(text.size().height) + 6)
        var badge = CGRect(origin: .zero, size: size)
        if let rect {
            badge.origin = CGPoint(x: rect.maxX - size.width, y: rect.minY - size.height - 8)
            if badge.minY < bounds.minY + 4 { badge.origin.y = rect.minY + 8 }
        } else if let center {
            badge.origin = CGPoint(x: (center.midX - size.width / 2).rounded(), y: (center.midY - size.height / 2).rounded())
        }
        badge.origin.x = max(badge.minX, bounds.minX + 4)
        Theme.inkDeep.withAlphaComponent(0.88).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6).fill()
        text.draw(at: CGPoint(x: badge.minX + 8, y: badge.minY + 3))
    }

    /// Magnified, pixel-exact view of the area around the cursor for precise selection.
    /// Draws the whole frozen frame scaled around the cursor and clipped to the circle, so it
    /// never stretches near screen edges (off-screen parts are simply empty).
    private func drawLoupe(at p: CGPoint, in ctx: CGContext) {
        let size: CGFloat = 120, zoom: CGFloat = 8

        var origin = CGPoint(x: p.x + 24, y: p.y - 24 - size)
        if origin.x + size > bounds.maxX { origin.x = p.x - 24 - size }
        if origin.y < bounds.minY { origin.y = p.y + 24 }
        let loupe = CGRect(origin: origin, size: CGSize(width: size, height: size))

        ctx.saveGState()
        ctx.addEllipse(in: loupe)
        ctx.clip()
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(loupe)
        ctx.interpolationQuality = .none
        ctx.draw(frozen, in: CGRect(x: loupe.midX - p.x * zoom, y: loupe.midY - p.y * zoom,
                                    width: bounds.width * zoom, height: bounds.height * zoom))
        ctx.setStrokeColor(Theme.terracotta.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(CGRect(x: loupe.midX - zoom / 2, y: loupe.midY - zoom / 2, width: zoom, height: zoom))
        ctx.restoreGState()

        // Cream ring with a dark hairline, visible over any background.
        ctx.setStrokeColor(Theme.inkDeep.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1)
        ctx.strokeEllipse(in: loupe.insetBy(dx: -0.5, dy: -0.5))
        ctx.setStrokeColor(Theme.cream.cgColor)
        ctx.setLineWidth(2)
        ctx.strokeEllipse(in: loupe.insetBy(dx: 1, dy: 1))
    }
}
