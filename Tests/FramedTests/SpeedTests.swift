import AppKit
import Testing
@testable import Framed

/// Prints how long the things that could make the editor feel slow take on a 5K capture.
/// Informational, so it runs only along with the snapshots.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["FRAMED_SNAPSHOTS"] != nil))
struct SpeedTests {
    private func measure(_ name: String, times: Int = 1, _ work: () throws -> Void) rethrows {
        let took = try ContinuousClock().measure { for _ in 0..<times { try work() } }
        print("SPEED \(name): \((took / times).formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))))")
    }

    @Test func fiveK() throws {
        let image = SnapshotTests.page(width: 5120, height: 2880)
        var document = EditorDocument(image: image, scale: 2)
        measure("open") { document = EditorDocument(image: image, scale: 2) }
        measure("pixelate, first use") { _ = document.pixelated }

        let canvas = CanvasView(document: document)
        canvas.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3840, pixelsHigh: 2160, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = canvas.bounds.size
        document.add(Annotation(kind: .arrow(from: CGPoint(x: 400, y: 400), to: CGPoint(x: 900, y: 700)), color: .systemRed))
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        measure("redraw", times: 10) { canvas.cacheDisplay(in: canvas.bounds, to: rep) }
        document.setBackdrop(Backdrop())
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        measure("redraw, framed", times: 10) { canvas.cacheDisplay(in: canvas.bounds, to: rep) }

        var result: CGImage?
        measure("render") { result = document.render() }
        let rendered = try #require(result)
        var png: Data?
        measure("encode png") { png = Exporter.pngData(rendered, scale: 2) }
        let data = try #require(png)
        measure("decode and make tiff") { _ = NSImage(data: data)?.tiffRepresentation }
    }
}
