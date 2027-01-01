import AppKit

/// Captures kept floating above every other window, for reference while working. Drag to move,
/// scroll to resize, double-click or Esc to take down; right-click for more.
@MainActor
final class PinnedCapture: NSPanel {
    private static var pinned: [PinnedCapture] = []

    private let image: CGImage
    private let scale: CGFloat
    private let naturalSize: CGSize
    private let onEdit: () -> Void

    /// Pins `image` to the center of `screen`, each new one nudged from the last. `onEdit` opens
    /// what it was made from in the editor.
    static func pin(_ image: CGImage, scale: CGFloat, on screen: NSScreen?, onEdit: @escaping () -> Void) {
        let panel = PinnedCapture(image: image, scale: scale, onEdit: onEdit)
        let visible = (screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let fit = min(1, visible.width * 0.5 / panel.naturalSize.width, visible.height * 0.5 / panel.naturalSize.height)
        let size = CGSize(width: panel.naturalSize.width * fit, height: panel.naturalSize.height * fit)
        let nudge = CGFloat(pinned.count % 8) * 24
        panel.setFrame(CGRect(x: visible.midX - size.width / 2 + nudge, y: visible.midY - size.height / 2 - nudge, width: size.width, height: size.height).integral, display: true)
        pinned.append(panel)
        panel.orderFrontRegardless()
    }

    private init(image: CGImage, scale: CGFloat, onEdit: @escaping () -> Void) {
        self.onEdit = onEdit
        self.image = image
        self.scale = scale
        naturalSize = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        canHide = false // Framed hides itself when its last editor closes
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = PinnedView(image: image)
        setAccessibilityLabel("Pinned screenshot")
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { unpin() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": copyImage()
        case "s": saveImage()
        case "w": unpin()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    @objc func unpin() {
        orderOut(nil)
        Self.pinned.removeAll { $0 === self }
    }

    @objc fileprivate func copyImage() {
        if Exporter.copy(image, scale: scale) != nil { MenuBarController.shared.flashConfirmation() }
    }

    @objc fileprivate func saveImage() {
        do {
            try Exporter.save(image, scale: scale)
            MenuBarController.shared.flashConfirmation()
        } catch {
            NSApp.activate()
            NSAlert(error: error).runModal()
        }
    }

    @objc fileprivate func edit() {
        unpin()
        onEdit()
    }

    /// Resizes around the mouse, between a thumbnail and twice the real size.
    fileprivate func resize(by factor: CGFloat, around mouse: CGPoint) {
        let smallest = min(80 / max(naturalSize.width, naturalSize.height), 1)
        let current = frame.width / naturalSize.width
        let target = min(max(current * factor, smallest), 2)
        let change = target / current
        guard abs(change - 1) > 0.0001 else { return }
        setFrame(CGRect(x: mouse.x - (mouse.x - frame.minX) * change, y: mouse.y - (mouse.y - frame.minY) * change,
                        width: naturalSize.width * target, height: naturalSize.height * target), display: true)
    }
}

private final class PinnedView: NSView {
    private var panel: PinnedCapture? { window as? PinnedCapture }

    init(image: CGImage) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contents = image
        layer?.contentsGravity = .resize
        layer?.minificationFilter = .trilinear
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.black.withAlphaComponent(0.15).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // Started by hand: a window that moves by its background keeps double-clicks to itself.
        if event.clickCount == 2 { panel?.unpin() } else { panel?.performDrag(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.004 : 0.05)
        panel?.resize(by: exp(delta), around: NSEvent.mouseLocation)
    }

    override func magnify(with event: NSEvent) {
        panel?.resize(by: 1 + event.magnification, around: NSEvent.mouseLocation)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (title, action) in [("Copy", #selector(PinnedCapture.copyImage)), ("Save", #selector(PinnedCapture.saveImage)), ("Open in Editor", #selector(PinnedCapture.edit)),
                                ("Unpin", #selector(PinnedCapture.unpin))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = panel
        }
        return menu
    }
}
