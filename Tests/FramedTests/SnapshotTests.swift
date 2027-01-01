import AppKit
import SwiftUI
import Testing
@testable import Framed

/// Renders the real UI to PNGs for looking at, not for comparing. Runs only when `FRAMED_SNAPSHOTS`
/// names a folder: `FRAMED_SNAPSHOTS=build/snapshots scripts/test.sh --filter Snapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["FRAMED_SNAPSHOTS"] != nil))
struct SnapshotTests {
    private let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FRAMED_SNAPSHOTS"] ?? "/tmp/framed-snapshots")

    /// A stand-in for a captured web page: white, with text lines, a header and a button.
    static func page(width: Int, height: Int, scale: CGFloat = 2) -> CGImage {
        let size = CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSColor.white.setFill(); CGRect(origin: .zero, size: size).fill()
        NSColor(white: 0.95, alpha: 1).setFill(); CGRect(x: 0, y: 0, width: size.width, height: 44).fill()
        ("Invoices" as NSString).draw(at: CGPoint(x: 16, y: 11), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 17)])
        var y: CGFloat = 64
        while y < size.height - 20 {
            ("Quarterly report, account 4021 7788, due March 14" as NSString)
                .draw(at: CGPoint(x: 16, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.darkGray])
            y += 26
        }
        NSColor.systemBlue.setFill()
        NSBezierPath(roundedRect: CGRect(x: size.width - 110, y: 8, width: 94, height: 28), xRadius: 6, yRadius: 6).fill()
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }

    /// Pictures a window as the window server composites it, which gets layer shadows right; falls
    /// back to `write` where the screen can't be recorded.
    private func capture(_ window: NSWindow, _ name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(name).png")
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        tool.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
        try tool.run()
        tool.waitUntilExit()
        if !FileManager.default.fileExists(atPath: url.path) {
            print("screencapture failed for \(name)")
            let content = try #require(window.contentView)
            try write(content, name)
        }
    }

    /// Shows a SwiftUI view in a borderless window on a grey desktop and pictures that.
    private func capture(_ view: some View, _ name: String) async throws {
        let host = NSHostingView(rootView: view.background(Color(white: 0.55)))
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 40, y: 40), size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        await settle()
        try capture(window, name)
        window.orderOut(nil)
    }

    private func write(_ view: NSView, _ name: String) throws {
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(rep.representation(using: .png, properties: [:])).write(to: folder.appending(path: "\(name).png"))
    }

    /// Lets SwiftUI and the canvas's change observation settle.
    private func settle() async { try? await Task.sleep(for: .milliseconds(350)) }

    private func snapshotEditor(_ name: String, image: CGImage, size: CGSize = CGSize(width: 1100, height: 720),
                                _ prepare: (EditorDocument) -> Void = { _ in }) async throws {
        let document = EditorDocument(image: image, scale: 2)
        prepare(document)
        let controller = EditorWindowController(document: document)
        let window = try #require(controller.window)
        window.setFrame(CGRect(origin: CGPoint(x: 40, y: 40), size: size), display: true)
        window.orderFrontRegardless()
        await settle()
        try capture(window, name)
        window.orderOut(nil)
    }

    @Test func editor() async throws {
        try await snapshotEditor("editor-page", image: Self.page(width: 1600, height: 1000)) { doc in
            doc.add(Annotation(kind: .arrow(from: CGPoint(x: 420, y: 300), to: CGPoint(x: 700, y: 40)), color: .systemRed))
            doc.add(Annotation(kind: .rect(CGRect(x: 10, y: 110, width: 330, height: 60)), color: .systemBlue))
            doc.add(Annotation(kind: .step(center: CGPoint(x: 380, y: 130), number: 1), color: .systemRed))
            doc.add(Annotation(kind: .pixelate(CGRect(x: 120, y: 195, width: 200, height: 40)), color: .black))
            doc.add(Annotation(kind: .text(origin: CGPoint(x: 420, y: 320), string: "Check this"), color: .systemPurple))
        }
        try await snapshotEditor("editor-adjust", image: Self.page(width: 1600, height: 1000)) { doc in
            doc.tool = .pixelate
            doc.setVariant(.cover)
            let cover = Annotation(kind: .cover(CGRect(x: 120, y: 195, width: 200, height: 40)), color: .black)
            doc.add(cover)
            doc.select(cover)
            let wave = stride(from: 0.0, to: 300, by: 12).map { CGPoint(x: 420 + $0, y: 330 + 30 * sin($0 / 30)) }
            doc.add(Annotation(kind: .pen(wave), color: .systemRed))
            doc.add(Annotation(kind: .highlighter([CGPoint(x: 20, y: 98), CGPoint(x: 320, y: 98)]), color: .systemYellow))
            doc.add(Annotation(kind: .text(origin: CGPoint(x: 420, y: 180), string: "Two lines\nof text"), color: .systemBlue))
            doc.showsOptions = true
        }
        try await snapshotEditor("editor-framed", image: Self.page(width: 1600, height: 1000)) { doc in
            doc.setBackdrop(Backdrop())
            doc.add(Annotation(kind: .arrow(from: CGPoint(x: 420, y: 300), to: CGPoint(x: 700, y: 40)), color: .systemRed))
            doc.showsBackdrop = true
        }
        try await snapshotEditor("editor-spotlight", image: Self.page(width: 1600, height: 1000)) { doc in
            doc.tool = .rect
            doc.setVariant(.spotlight)
            doc.add(Annotation(kind: .spotlight(CGRect(x: 10, y: 110, width: 330, height: 60)), color: .systemRed))
            doc.add(Annotation(kind: .pixelate(CGRect(x: 120, y: 195, width: 200, height: 40)), color: .black))
            doc.add(Annotation(kind: .label(origin: CGPoint(x: 380, y: 125), string: "These two"), color: .systemYellow))
            doc.add(Annotation(kind: .label(origin: CGPoint(x: 380, y: 200), string: "Not\nthese"), color: .systemBlue, size: .bold))
            doc.showsOptions = true
        }
        try await snapshotEditor("editor-window", image: Self.windowCapture()) { doc in
            doc.setBackdrop(Backdrop(wall: .plum, room: .wide, isHung: false))
            doc.tool = .rect
            doc.showsOptions = true
            let rect = Annotation(kind: .ellipse(CGRect(x: 10, y: 60, width: 320, height: 50)), color: .systemRed)
            doc.add(rect)
            doc.select(rect)
        }
        try await snapshotEditor("editor-crop", image: Self.page(width: 1600, height: 1000), size: CGSize(width: 720, height: 460)) { doc in
            doc.tool = .crop
            doc.pendingCrop = CGRect(x: 100, y: 60, width: 400, height: 300)
        }
        try await snapshotEditor("editor-shortcuts", image: Self.page(width: 1600, height: 1000), size: CGSize(width: 720, height: 460)) { doc in
            doc.showsShortcuts = true
        }
        try await snapshotEditor("editor-small", image: Self.page(width: 280, height: 90)) { doc in
            doc.add(Annotation(kind: .arrow(from: CGPoint(x: 20, y: 38), to: CGPoint(x: 80, y: 20)), color: .systemRed))
        }
    }

    /// Exported files: every wall, hung and plain, plus a window capture with clear corners.
    @Test func exports() throws {
        func export(_ name: String, _ image: CGImage, _ backdrop: Backdrop) throws {
            let doc = EditorDocument(image: image, scale: 2)
            doc.setBackdrop(backdrop)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let image = try #require(doc.render())
            try #require(Exporter.pngData(image, scale: 2)).write(to: folder.appending(path: "\(name).png"))
        }
        let sheet = CGSize(width: 1400, height: 1560)
        let ctx = CGContext(data: nil, width: Int(sheet.width), height: Int(sheet.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (index, wall) in Backdrop.Wall.allCases.enumerated() {
            let doc = EditorDocument(image: index % 2 == 0 ? Self.page(width: 900, height: 560) : Self.windowCapture(), scale: 2)
            doc.setBackdrop(Backdrop(wall: wall, room: .medium, isHung: index % 4 < 2))
            let image = try #require(doc.render())
            ctx.draw(image, in: CGRect(x: CGFloat(index % 2) * 700 + 10, y: sheet.height - CGFloat(index / 2 + 1) * 390 + 5,
                                       width: 380 * CGFloat(image.width) / CGFloat(image.height), height: 380))
        }
        let sheetImage = try #require(ctx.makeImage())
        let rep = NSBitmapImageRep(cgImage: sheetImage)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(rep.representation(using: .png, properties: [:])).write(to: folder.appending(path: "export-walls.png"))
        try export("export-wide", Self.page(width: 2000, height: 400), Backdrop(wall: .ink, room: .snug, isHung: true))
    }

    /// The page with see-through rounded corners, as a window is captured.
    static func windowCapture() -> CGImage {
        let page = page(width: 900, height: 560)
        let ctx = CGContext(data: nil, width: 900, height: 560, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 900, height: 560), cornerWidth: 32, cornerHeight: 32, transform: nil))
        ctx.clip()
        ctx.draw(page, in: CGRect(x: 0, y: 0, width: 900, height: 560))
        return ctx.makeImage()!
    }

    /// The overlay is transparent, so it's composited over the page it would be covering.
    private func snapshotOverlay(_ name: String, mode: CaptureMode = .area, _ interact: (OverlayView, NSWindow) -> Void) throws {
        let frame = CGRect(x: 0, y: 0, width: 900, height: 560)
        let image = Self.page(width: 1800, height: 1120)
        let overlay = OverlayView(frame: frame, frozen: image, windows: [
            WindowTarget(id: 1, frame: CGRect(x: 180, y: 120, width: 420, height: 300), appName: "Safari"),
        ])
        overlay.mode = mode
        let root = NSImageView(frame: frame)
        root.image = NSImage(cgImage: image, size: frame.size)
        root.addSubview(overlay)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        interact(overlay, window)
        try write(root, name)
    }

    private func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @Test func overlay() throws {
        try snapshotOverlay("overlay-area") { overlay, window in
            overlay.mouseDown(with: mouse(.leftMouseDown, 120, 430, in: window))
            overlay.mouseDragged(with: mouse(.leftMouseDragged, 520, 180, in: window))
        }
        try snapshotOverlay("overlay-window", mode: .window) { overlay, window in
            overlay.mouseMoved(with: mouse(.mouseMoved, 300, 200, in: window))
        }
    }

    @Test func toast() async throws {
        let text = try await TextRecognizer.text(in: Self.page(width: 1000, height: 640))
        try await capture(HStack {
            CaptureToastView(image: Self.page(width: 1000, height: 640), url: folder)
            TextToastView(text: text)
            TextToastView(text: "")
        }, "toast")
    }

    @Test func onboarding() async throws {
        try await capture(OnboardingView(model: OnboardingModel()), "onboarding")
    }

    @Test func menuPanel() async throws {
        let model = MenuModel()
        model.recents = (0..<2).map { index in
            MenuModel.Recent(url: Exporter.copiedFolder.appending(path: "\(index).png"), thumbnail: NSImage(cgImage: Self.page(width: 400, height: 260), size: .zero),
                             date: .now.addingTimeInterval(-Double(index) * 4000), pixelSize: "400 × 260")
        }
        try await capture(MenuPanelView(model: model), "menu")
        let empty = MenuModel()
        empty.showsCaptureMenu = true
        try await capture(HStack(spacing: 20) {
            MenuPanelView(model: MenuModel())
            MenuPanelView(model: empty)
        }, "menu-empty")
    }
}
