import AppKit
import Testing
@testable import Framed

/// Runs real captures of the real screen: hotkey action → overlay → editor or clipboard. Takes over
/// the screen and the clipboard, and needs Screen Recording access, so it only runs (on CI) when
/// `FRAMED_CAPTURE_FLOW` is set.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["FRAMED_CAPTURE_FLOW"] != nil))
struct CaptureFlowTests {
    private let coordinator = CaptureCoordinator.shared

    init() { _ = NSApplication.shared } // the app under test expects `NSApp`

    /// Waits up to 5 seconds for `value` to exist.
    private func wait<T>(_ value: () -> T?) async -> T? {
        for _ in 0..<50 {
            if let found = value() { return found }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return value()
    }

    private func window<T: NSWindow>(_ type: T.Type = T.self) -> T? { NSApp.windows.first { $0 is T && $0.isVisible } as? T }
    private var editor: EditorWindowController? {
        NSApp.windows.lazy.filter(\.isVisible).compactMap { $0.windowController as? EditorWindowController }.first
    }

    private func drag(in overlay: NSWindow, from a: CGPoint, to b: CGPoint) {
        for (type, p) in [(NSEvent.EventType.leftMouseDown, a), (.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)), (.leftMouseDragged, b), (.leftMouseUp, b)] {
            overlay.sendEvent(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: overlay.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
    }

    private func press(_ key: String, code: UInt16, in window: NSWindow) {
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                                          isARepeat: false, keyCode: code)!)
    }

    @Test func areaOpensInTheEditorAndCopies() async throws {
        try #require(CGPreflightScreenCaptureAccess())
        coordinator.captureInteractive()
        let overlay = try #require(await wait { window(OverlayWindow.self) })
        drag(in: overlay, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        let editor = try #require(await wait { self.editor })
        #expect(window(OverlayWindow.self) == nil)
        #expect(editor.editorDocument.imageBounds.size == CGSize(width: 300, height: 200))

        editor.editorDocument.setBackdrop(Backdrop())
        NSPasteboard.general.clearContents()
        editor.perform(.copy)
        #expect(self.editor == nil)
        let png = try #require(NSPasteboard.general.data(forType: .png)), rep = try #require(NSBitmapImageRep(data: png))
        #expect(rep.size.width > 300)

        // Return takes the same area again.
        coordinator.captureInteractive()
        let second = try #require(await wait { window(OverlayWindow.self) })
        press("\r", code: 36, in: second)
        let repeated = try #require(await wait { self.editor })
        #expect(repeated.editorDocument.imageBounds.size == CGSize(width: 300, height: 200))
        repeated.close()

        // And it reopens from Recent with the backdrop still removable.
        let recent = try #require(Exporter.recentCaptures(in: [Exporter.copiedFolder], limit: 1).first)
        let restored = await wait { EditableCopy.restore(recent) }
        #expect(restored?.state.backdrop == Backdrop())
        #expect(restored?.imageBounds.size == CGSize(width: 300, height: 200))
    }

    @Test func clipboardCaptureSkipsTheEditor() async throws {
        NSPasteboard.general.clearContents()
        coordinator.captureFullscreen(to: .clipboard)
        let png = await wait { NSPasteboard.general.data(forType: .png) }
        #expect(png != nil)
        #expect(editor == nil)
        CaptureToast.shared.close()
    }

    @Test func escapeCancelsAndTheNextCaptureStarts() async throws {
        for _ in 0..<2 {
            coordinator.captureInteractive()
            let overlay = try #require(await wait { window(OverlayWindow.self) })
            press("\u{1b}", code: 53, in: overlay)
            #expect(window(OverlayWindow.self) == nil)
        }
        #expect(editor == nil)
    }

    @Test func textModeCopiesTheTextUnderTheSelection() async throws {
        // A window of our own to read, in the middle of the main screen.
        let screen = try #require(NSScreen.screens.first)
        let frame = CGRect(x: screen.frame.midX - 250, y: screen.frame.midY - 150, width: 500, height: 300)
        let page = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        page.isReleasedWhenClosed = false
        page.level = .floating
        let view = NSImageView(frame: CGRect(origin: .zero, size: frame.size))
        view.image = NSImage(cgImage: SnapshotTests.page(width: 1000, height: 600), size: frame.size)
        page.contentView = view
        page.orderFrontRegardless()
        defer { page.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(500))

        NSPasteboard.general.clearContents()
        coordinator.captureInteractive()
        let overlay = try #require(await wait { window(OverlayWindow.self) })
        press("t", code: 17, in: overlay)
        drag(in: overlay, from: CGPoint(x: frame.minX, y: frame.maxY), to: CGPoint(x: frame.maxX, y: frame.minY))
        let text = await wait { NSPasteboard.general.string(forType: .string) }
        #expect(text?.hasPrefix("Invoices") == true)
        #expect(coordinator.lastMode == .text)
        CaptureToast.shared.close()
    }

    @Test func windowCapturesKeepTheirClearCorners() async throws {
        let screen = try #require(NSScreen.screens.first)
        let target = NSWindow(contentRect: CGRect(x: screen.frame.midX - 200, y: screen.frame.midY - 120, width: 400, height: 240),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        target.isReleasedWhenClosed = false
        target.orderFrontRegardless()
        defer { target.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(500))

        coordinator.captureInteractive(.window)
        let overlay = try #require(await wait { window(OverlayWindow.self) })
        let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
        let move = NSEvent.mouseEvent(with: .mouseMoved, location: center, modifierFlags: [], timestamp: 0, windowNumber: overlay.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        overlay.contentView?.mouseMoved(with: move)
        drag(in: overlay, from: center, to: center)
        let editor = try #require(await wait { self.editor })
        #expect(editor.editorDocument.hasClearCorners)
        #expect(editor.editorDocument.imageBounds.width == target.frame.width)
        editor.close()
    }
}
