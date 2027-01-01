import AppKit
import Testing
@testable import Framed

@MainActor
struct EditableCopyTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "framed-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func makeDocument() -> EditorDocument {
        let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return EditorDocument(image: ctx.makeImage()!, scale: 2)
    }

    private func export(_ document: EditorDocument) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "Framed test.png"), image = try #require(document.render())
        try #require(Exporter.pngData(image, scale: 2)).write(to: url)
        return url
    }

    @Test func reopeningBringsBackTheMarkup() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let doc = makeDocument(), copies = folder.appending(path: "copies")
        doc.add(Annotation(kind: .text(origin: CGPoint(x: 5, y: 6), string: "Hi\nthere"), color: .systemPurple, size: .bold))
        doc.add(Annotation(kind: .arrow(from: .zero, to: CGPoint(x: 40, y: 20)), color: Theme.terracotta))
        doc.setCrop(CGRect(x: 0, y: 0, width: 60, height: 40))
        doc.setBackdrop(Backdrop(wall: .plum, room: .wide, isHung: false))
        let url = try export(doc)
        await EditableCopy.keep(doc, for: url, in: copies)?.value

        let restored = try #require(EditableCopy.restore(url, in: copies))
        #expect(restored.imageBounds == doc.imageBounds)
        #expect(restored.state.crop == doc.state.crop)
        #expect(restored.state.backdrop == doc.state.backdrop)
        #expect(restored.state.annotations.map(\.color) == [.systemPurple, Theme.terracotta])
        guard case .text(_, let string) = restored.state.annotations[0].kind else { Issue.record("not text"); return }
        #expect(string == "Hi\nthere")
        #expect(!restored.canUndo) // closing it untouched shouldn't warn about lost work
    }

    @Test func aFileChangedElsewhereWins() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let doc = makeDocument(), copies = folder.appending(path: "copies")
        doc.setBackdrop(Backdrop())
        let url = try export(doc)
        await EditableCopy.keep(doc, for: url, in: copies)?.value
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: url.path)
        #expect(EditableCopy.restore(url, in: copies) == nil)
    }

    @Test func plainCapturesAreNotKeptTwice() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let doc = makeDocument()
        let url = try export(doc)
        let kept = EditableCopy.keep(doc, for: url, in: folder.appending(path: "copies"))
        #expect(kept == nil)
    }
}
