import AppKit
import Testing
@testable import Framed

/// Drives the canvas with synthetic mouse and key events.
@MainActor
struct CanvasGestureTests {
    private let document: EditorDocument
    private let canvas: CanvasView
    private let window: NSWindow
    /// Where the middle of the 200 × 200 picture sits in the 400 × 400 canvas.
    private let center = CGPoint(x: 200, y: 184)

    init() {
        _ = NSApplication.shared
        let ctx = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        document = EditorDocument(image: ctx.makeImage()!, scale: 1)
        canvas = CanvasView(document: document)
        canvas.setFrameSize(CGSize(width: 400, height: 400))
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
    }

    private func mouse(_ type: NSEvent.EventType, _ p: CGPoint, _ modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: canvas.convert(p, to: nil), modifierFlags: modifiers, timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    private func drag(from a: CGPoint, to b: CGPoint, _ modifiers: NSEvent.ModifierFlags = []) {
        canvas.mouseDown(with: mouse(.leftMouseDown, a, modifiers))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), modifiers))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, b, modifiers))
        canvas.mouseUp(with: mouse(.leftMouseUp, b, modifiers))
    }

    private func press(_ key: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                              context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!)
    }

    private func addCover() -> Annotation {
        let cover = Annotation(kind: .cover(CGRect(x: 80, y: 80, width: 40, height: 40)), color: .black)
        document.add(cover)
        document.select(cover)
        return cover
    }

    @Test func draggingDrawsAndKeepsTheResultSelected() {
        drag(from: center, to: CGPoint(x: center.x + 62, y: center.y))
        #expect(document.state.annotations.count == 1)
        guard case .arrow(let from, let to)? = document.selected?.kind else { Issue.record("no arrow"); return }
        #expect(abs(from.x - 100) < 1 && abs(from.y - 100) < 1)
        #expect(abs(to.x - 150) < 1)
    }

    @Test func optionDragLeavesTheOriginalAndMovesACopy() {
        let cover = addCover()
        drag(from: center, to: CGPoint(x: center.x + 31, y: center.y), .option)
        #expect(document.state.annotations.count == 2)
        #expect(document.state.annotations[0].bounds.minX == 80)
        #expect(abs(document.state.annotations[1].bounds.minX - 105) < 1)
        #expect(document.selectedID != cover.id)
        canvas.undo() // copying and moving is one step
        #expect(document.state.annotations.map(\.id) == [cover.id])
        #expect(document.state.annotations[0].bounds.minX == 80)
    }

    @Test func anOptionClickCopiesNothing() {
        _ = addCover()
        canvas.mouseDown(with: mouse(.leftMouseDown, center, .option))
        canvas.mouseUp(with: mouse(.leftMouseUp, center, .option))
        #expect(document.state.annotations.count == 1)
    }

    @Test func escapeDuringACopyingDragRemovesTheCopy() {
        let cover = addCover()
        canvas.mouseDown(with: mouse(.leftMouseDown, center, .option))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: center.x + 20, y: center.y), .option))
        press("\u{1b}", code: 53)
        #expect(document.state.annotations.map(\.id) == [cover.id])
    }

    @Test func theNumberRowPicksColorsOnAnyLayout() {
        press("é", code: 19) // the 2 key of a French keyboard
        #expect(document.color == Annotation.palette[1])
        document.tool = .crop
        press("1", code: 18) // nothing to color
        #expect(document.color == Annotation.palette[1])
    }

    @Test func toolKeysSwitchToolsThenShapes() {
        press("r", code: 15)
        #expect(document.tool == .rect && document.variant == .rectangle)
        press("r", code: 15)
        #expect(document.tool == .rect && document.variant == .ellipse)
        press("r", code: 15)
        #expect(document.variant == .spotlight)
        #expect(!document.hasStyleOptions) // it has no color or size
        drag(from: center, to: CGPoint(x: center.x + 40, y: center.y + 40))
        guard case .spotlight? = document.selected?.kind else { Issue.record("no spotlight"); return }
        press("r", code: 15) // turns it into the next shape
        guard case .rect? = document.selected?.kind else { Issue.record("no rectangle"); return }
    }

    @Test func shiftCropsASquareAndADoubleClickAppliesAnAdjustedCrop() {
        document.tool = .crop
        drag(from: center, to: CGPoint(x: center.x + 62, y: center.y + 31), .shift)
        #expect(document.tool == .arrow) // a fresh crop applies right away
        #expect(abs(document.state.crop.width - document.state.crop.height) <= 1) // snapped to whole pixels

        document.tool = .crop
        document.pendingCrop = CGRect(x: 50, y: 50, width: 100, height: 100)
        canvas.mouseDown(with: mouse(.leftMouseDown, center, clicks: 2))
        #expect(document.tool == .arrow)
        #expect(document.state.crop == CGRect(x: 50, y: 50, width: 100, height: 100))
    }

    @Test func zoomFollowsTheKeysAndCommandZeroFitsOnAnyLayout() {
        func command(_ key: String, code: UInt16) -> Bool {
            canvas.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                                                               context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!)
        }
        #expect(command("=", code: 24))
        #expect(document.zoomPercent != nil)
        #expect(command("à", code: 29)) // the 0 key of a French keyboard
        #expect(document.zoomPercent == nil)
    }
}
