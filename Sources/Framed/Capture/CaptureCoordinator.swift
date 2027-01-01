import AppKit

/// The ways to take a capture, as offered by the menu bar's Capture button.
enum CaptureMode: String, CaseIterable, Identifiable {
    case area, window, screen

    var id: Self { self }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .area: "rectangle.dashed"
        case .window: "macwindow"
        case .screen: "display"
        }
    }
    var shortcut: String {
        switch self {
        case .area: "⇧⌘4"
        case .window: "Space"
        case .screen: "⇧⌘3"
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
        case .window: captureInteractive(after: delay, windowMode: true)
        case .screen: captureFullscreen(after: delay)
        }
    }

    /// `windowMode` starts the overlay picking whole windows (Space still toggles it).
    func captureInteractive(after delay: Duration = .zero, windowMode: Bool = false, to destination: CaptureDestination = .editor) {
        guard !isCapturing, ensurePermission() else { return }
        isCapturing = true
        self.destination = destination
        Task {
            do {
                try await Task.sleep(for: delay)
                let windows = ScreenCapturer.windowsFrontToBack()
                let displays = try await ScreenCapturer.freezeDisplays()
                showOverlays(displays: displays, windows: windows, windowMode: windowMode)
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

    private func showOverlays(displays: [FrozenDisplay], windows: [WindowTarget], windowMode: Bool) {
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
            view.onToggleWindowMode = { [weak self] in self?.toggleWindowMode() }
            view.windowMode = windowMode
            overlays.append(OverlayWindow(screen: display.screen, content: view))
        }

        let mouse = NSEvent.mouseLocation
        for overlay in overlays {
            overlay.orderFrontRegardless()
            overlay.makeFirstResponder(overlay.contentView)
            (overlay.contentView as? OverlayView)?.syncMouse()
        }
        (overlays.first { $0.frame.contains(mouse) } ?? overlays.first)?.makeKey()
        NSCursor.crosshair.set() // show the selection cursor right away, before the mouse moves
    }

    /// Space switches every display's overlay together, so the mode doesn't depend on the screen.
    private func toggleWindowMode() {
        let views = overlays.compactMap { $0.contentView as? OverlayView }
        let enabled = !(views.first?.windowMode ?? false)
        views.forEach { $0.windowMode = enabled }
    }

    /// Gives up on a selection when displays are connected, removed or rearranged under the overlay.
    func cancelSelection() {
        guard !overlays.isEmpty else { return }
        overlays.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        isCapturing = false
    }

    private func finish(_ outcome: OverlayView.Outcome?, display: FrozenDisplay) {
        overlays.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        guard let outcome else {
            isCapturing = false
            return
        }
        // ⌃ held while finishing the selection also copies, like the system tool.
        if NSEvent.modifierFlags.contains(.control) { destination = .clipboard }

        switch outcome {
        case .area(let rect):
            lastMode = .area
            openCropped(display: display, rect: rect)
            isCapturing = false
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

    private func openCropped(display: FrozenDisplay, rect: CGRect) {
        let imageSize = CGSize(width: display.image.width, height: display.image.height)
        let pixels = Geometry.pixelRect(forViewRect: rect, viewSize: display.screen.frame.size, imageSize: imageSize)
        guard let cropped = display.image.cropping(to: pixels) else { return }
        deliver(cropped, scale: display.scale, from: display.screen)
    }

    // MARK: Editor

    private func openEditor(image: CGImage, scale: CGFloat) {
        // While editors are open Framed shows in the Dock and ⌘Tab, so a window that slips
        // behind another app can always be brought back.
        NSApp.setActivationPolicy(.regular)
        let controller = EditorWindowController(document: EditorDocument(image: image, scale: scale), cascadeIndex: editors.count)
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

    /// Reopens a saved capture (menu bar "Recent") in a new editor.
    func openFile(_ url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return presentError(CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url]))
        }
        // Exporter tags PNGs with their DPI (144 for Retina), which gives back the original scale.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let dpi = properties?[kCGImagePropertyDPIWidth] as? CGFloat ?? 72
        openEditor(image: image, scale: max(1, (dpi / 72).rounded()))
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
