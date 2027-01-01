import AppKit

/// The ways to take a capture, as offered by the menu bar's Capture button.
enum CaptureMode: String, CaseIterable, Identifiable {
    case area, window, screen
    /// An area whose text is copied, rather than its picture.
    case text

    var id: Self { self }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .area: "rectangle.dashed"
        case .window: "macwindow"
        case .screen: "display"
        case .text: "text.viewfinder"
        }
    }
    var shortcut: String {
        switch self {
        case .area: "⇧⌘4"
        case .window: "Space"
        case .screen: "⇧⌘3"
        case .text: "T"
        }
    }
}

/// Where a finished capture goes.
enum CaptureDestination {
    case editor
    /// Straight to the clipboard, skipping the editor: ⌃ with a capture shortcut, as on macOS.
    case clipboard
}

/// Runs the capture flow: freeze displays → overlay selection → open the annotation editor (or copy).
@MainActor
final class CaptureCoordinator {
    static let shared = CaptureCoordinator()

    private var overlays: [OverlayWindow] = []
    private var editors: [EditorWindowController] = []
    /// True from the trigger until the editor opens (or the capture is cancelled), so a second
    /// hotkey press during the async freeze can't start a parallel capture.
    private var isCapturing = false
    private var destination = CaptureDestination.editor
    /// The area last selected on each display, for Return to repeat.
    private var lastSelections: [CGDirectDisplayID: CGRect] = [:]

    /// Delay for captures started from the menu bar menu, so its fade-out isn't captured.
    static let menuDismissDelay: Duration = .milliseconds(250)

    /// How the last completed capture was taken, from the menu or a hotkey (Space toggles count).
    /// Persisted so the menu bar's Capture button offers it again after relaunch.
    private(set) var lastMode: CaptureMode {
        get { UserDefaults.standard.string(forKey: "lastCaptureMode").flatMap(CaptureMode.init) ?? .area }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "lastCaptureMode") }
    }

    func capture(_ mode: CaptureMode, after delay: Duration = .zero) {
        switch mode {
        case .area: captureInteractive(after: delay)
        case .window, .text: captureInteractive(mode, after: delay)
        case .screen: captureFullscreen(after: delay)
        }
    }

    /// `mode` is what the overlay starts with: Space still toggles whole windows, and T text.
    func captureInteractive(_ mode: CaptureMode = .area, after delay: Duration = .zero, to destination: CaptureDestination = .editor) {
        guard !isCapturing, ensurePermission() else { return }
        isCapturing = true
        self.destination = destination
        Task {
            do {
                try await Task.sleep(for: delay)
                let windows = ScreenCapturer.windowsFrontToBack()
                let displays = try await ScreenCapturer.freezeDisplays()
                showOverlays(displays: displays, windows: windows, mode: mode)
            } catch {
                isCapturing = false
                presentError(error)
            }
        }
    }

    func captureFullscreen(after delay: Duration = .zero, to destination: CaptureDestination = .editor) {
        guard !isCapturing, ensurePermission() else { return }
        isCapturing = true
        self.destination = destination
        Task {
            defer { isCapturing = false }
            do {
                try await Task.sleep(for: delay)
                let displays = try await ScreenCapturer.freezeDisplays()
                let mouse = NSEvent.mouseLocation
                guard let display = displays.first(where: { $0.screen.frame.contains(mouse) }) ?? displays.first else { return }
                lastMode = .screen
                deliver(display.image, scale: display.scale, from: display.screen)
            } catch {
                presentError(error)
            }
        }
    }

    /// Hands a finished capture to the editor or the clipboard.
    private func deliver(_ image: CGImage, scale: CGFloat, from screen: NSScreen) {
        switch destination {
        case .editor:
            openEditor(image: image, scale: scale)
        case .clipboard:
            guard let url = Exporter.copy(image, scale: scale) else { return presentError(CocoaError(.fileWriteUnknown)) }
            MenuBarController.shared.flashConfirmation()
            CaptureToast.shared.show(image, url: url, on: screen)
        }
    }

    // MARK: Overlay

    private func showOverlays(displays: [FrozenDisplay], windows: [WindowTarget], mode: CaptureMode) {
        // Nothing to select on (e.g. a display vanished meanwhile): end here, or no capture could start again.
        guard !displays.isEmpty else {
            isCapturing = false
            return
        }
        for display in displays {
            let screenFrame = display.screen.frame
            let localWindows = windows.compactMap { window -> WindowTarget? in
                var local = window
                local.frame = window.frame.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
                return local.frame.intersects(CGRect(origin: .zero, size: screenFrame.size)) ? local : nil
            }
            let view = OverlayView(frame: CGRect(origin: .zero, size: screenFrame.size), frozen: display.image, windows: localWindows)
            view.onFinish = { [weak self] outcome in self?.finish(outcome, display: display) }
            view.onToggleMode = { [weak self] in self?.toggleMode($0) }
            view.mode = mode
            view.lastSelection = display.screen.displayID.flatMap { lastSelections[$0] }
            overlays.append(OverlayWindow(screen: display.screen, content: view))
        }

        let mouse = NSEvent.mouseLocation
        for overlay in overlays {
            overlay.orderFrontRegardless()
            overlay.makeFirstResponder(overlay.contentView)
            (overlay.contentView as? OverlayView)?.syncMouse()
        }
        (overlays.first { $0.frame.contains(mouse) } ?? overlays.first)?.makeKey()
    }

    /// Space and T switch every display's overlay together, so the mode doesn't depend on the screen.
    private func toggleMode(_ mode: CaptureMode) {
        let views = overlays.compactMap { $0.contentView as? OverlayView }
        let next = views.first?.mode == mode ? .area : mode
        views.forEach { $0.mode = next }
    }

    /// Gives up on a selection when displays are connected, removed or rearranged under the overlay.
    func cancelSelection() {
        guard !overlays.isEmpty else { return }
        closeOverlays()
        isCapturing = false
    }

    private func closeOverlays() {
        overlays.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        NSCursor.arrow.set() // the app underneath only sets its own once the mouse moves
    }

    private func finish(_ outcome: OverlayView.Outcome?, display: FrozenDisplay) {
        closeOverlays()
        guard let outcome else {
            isCapturing = false
            return
        }
        // ⌃ held while finishing the selection also copies, like the system tool.
        if NSEvent.modifierFlags.contains(.control) { destination = .clipboard }

        if case .area(let rect) = outcome, let id = display.screen.displayID { lastSelections[id] = rect }

        switch outcome {
        case .area(let rect):
            lastMode = .area
            openCropped(display: display, rect: rect)
            isCapturing = false
        case .text(let rect):
            lastMode = .text
            Task {
                await copyText(display: display, rect: rect)
                isCapturing = false
            }
        case .window(let window):
            lastMode = .window
            Task {
                defer { isCapturing = false }
                do {
                    let capture = try await ScreenCapturer.captureWindow(window.id)
                    deliver(capture.image, scale: capture.scale, from: display.screen)
                } catch {
                    // Fall back to the visible part of the window from the frozen frame.
                    openCropped(display: display, rect: window.frame)
                }
            }
        }
    }

    private func copyText(display: FrozenDisplay, rect: CGRect) async {
        guard let image = crop(display, to: rect) else { return }
        do {
            CaptureToast.shared.show(text: try await Self.copyText(in: image), on: display.screen)
        } catch {
            presentError(error)
        }
    }

    /// Puts the text in `image` on the clipboard and returns it. Leaves the clipboard alone if there is none.
    static func copyText(in image: CGImage) async throws -> String {
        let text = try await TextRecognizer.text(in: image)
        guard !text.isEmpty else { return "" }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        MenuBarController.shared.flashConfirmation()
        return text
    }

    private func openCropped(display: FrozenDisplay, rect: CGRect) {
        guard let image = crop(display, to: rect) else { return }
        deliver(image, scale: display.scale, from: display.screen)
    }

    private func crop(_ display: FrozenDisplay, to rect: CGRect) -> CGImage? {
        let imageSize = CGSize(width: display.image.width, height: display.image.height)
        let pixels = Geometry.pixelRect(forViewRect: rect, viewSize: display.screen.frame.size, imageSize: imageSize)
        return display.image.cropping(to: pixels)
    }

    // MARK: Editor

    func openEditor(image: CGImage, scale: CGFloat) { openEditor(EditorDocument(image: image, scale: scale)) }

    private func openEditor(_ document: EditorDocument) {
        // While editors are open Framed shows in the Dock and ⌘Tab, so a window that slips
        // behind another app can always be brought back.
        NSApp.setActivationPolicy(.regular)
        let controller = EditorWindowController(document: document, cascadeIndex: editors.count)
        controller.onClose = { [weak self, weak controller] in
            guard let self else { return }
            editors.removeAll { $0 === controller }
            guard editors.isEmpty, !OnboardingWindow.shared.isVisible else { return }
            NSApp.setActivationPolicy(.accessory)
            // Hand focus back to the app the user came from, so pasting works right away.
            if !isCapturing { NSApp.hide(nil) }
        }
        editors.append(controller)
        controller.present()
    }

    /// Reopens a saved capture (menu bar "Recent") in a new editor, with its annotations if remembered.
    func openFile(_ url: URL) {
        if let document = EditableCopy.restore(url) { return openEditor(document) }
        withFile(url) { openEditor(image: $0, scale: $1) }
    }

    /// Floats a saved capture above other windows.
    func pinFile(_ url: URL) {
        withFile(url) { PinnedCapture.pin($0, scale: $1, on: NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }) }
    }

    private func withFile(_ url: URL, _ use: (CGImage, CGFloat) -> Void) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return presentError(CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url]))
        }
        // Exporter tags PNGs with their DPI (144 for Retina), which gives back the original scale.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let dpi = properties?[kCGImagePropertyDPIWidth] as? CGFloat ?? 72
        use(image, max(1, (dpi / 72).rounded()))
    }

    /// Brings open editors to the front (Dock icon click).
    func showEditors() {
        NSApp.activate()
        editors.forEach { $0.window?.makeKeyAndOrderFront(nil) }
    }

    var hasOpenEditors: Bool { !editors.isEmpty }

    /// Number of open editors holding annotations that would be lost.
    var unsavedEditorCount: Int { editors.count { $0.editorDocument.canUndo } }

    // MARK: Permission & errors

    /// Without Screen Recording access, brings up onboarding, which walks through granting it.
    private func ensurePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        OnboardingWindow.shared.show()
        return false
    }

    private func presentError(_ error: Error) {
        let alert = NSAlert(error: error)
        NSApp.activate()
        alert.runModal()
    }
}
