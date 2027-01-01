import AppKit
import Testing
@testable import Framed

@MainActor
struct BackdropTests {
    private func makeDocument(width: Int = 300, height: Int = 200) -> EditorDocument {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return EditorDocument(image: ctx.makeImage()!, scale: 2)
    }

    @Test(arguments: Backdrop.Room.allCases, [true, false])
    func exportMatchesTheSizeShown(room: Backdrop.Room, isHung: Bool) throws {
        let doc = makeDocument()
        doc.setBackdrop(Backdrop(wall: .ink, room: room, isHung: isHung))
        let image = try #require(doc.render())
        #expect(CGFloat(image.width) == doc.outerRect.width * 2)
        #expect(CGFloat(image.height) == doc.outerRect.height * 2)
        #expect(image.width > 300)
    }

    @Test func thePictureItselfIsUntouched() throws {
        let doc = makeDocument()
        doc.setBackdrop(Backdrop(wall: .ink, room: .medium, isHung: true))
        let image = try #require(doc.render())
        let rep = NSBitmapImageRep(cgImage: image)
        let margin = Int((doc.state.crop.minX - doc.outerRect.minX) * 2)
        let inside = try #require(rep.colorAt(x: margin + 1, y: margin + 1)), wall = try #require(rep.colorAt(x: 1, y: image.height - 2))
        #expect(inside.redComponent > 0.99 && inside.blueComponent > 0.99)
        #expect(wall.redComponent < 0.4)
    }

    @Test func croppingAwayAWindowsCornersRoundsThePictureAgain() {
        let ctx = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let doc = EditorDocument(image: ctx.makeImage()!, scale: 2) // all see-through, corners included
        #expect(doc.showsClearCorners)
        doc.setCrop(CGRect(x: 0, y: 20, width: 100, height: 40))
        #expect(!doc.showsClearCorners)
        doc.setCrop(CGRect(x: 0, y: 0, width: 50, height: 50))
        #expect(doc.showsClearCorners)
    }

    @Test func framingIsUndoableAndFollowsTheCrop() {
        let doc = makeDocument()
        doc.setBackdrop(Backdrop())
        let full = doc.outerRect
        doc.setCrop(CGRect(x: 0, y: 0, width: 50, height: 50))
        #expect(doc.outerRect.width < full.width)
        doc.undo()
        doc.undo()
        #expect(doc.outerRect == doc.imageBounds)
    }
}
