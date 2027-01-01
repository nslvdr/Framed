import AppKit
import Testing
@testable import Framed

/// Regression tests for the editor quirks found in the behaviour audit.
@MainActor
struct EditorBehaviorTests {
    private func makeDocument() -> EditorDocument {
        let ctx = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return EditorDocument(image: ctx.makeImage()!, scale: 1)
    }

    private func step(_ n: Int) -> Annotation {
        Annotation(kind: .step(center: .zero, number: n), color: .red)
    }

    @Test func deletingAStepRenumbersTheLaterOnes() {
        let doc = makeDocument()
        let (one, two, three) = (step(1), step(2), step(3))
        [one, two, three].forEach(doc.add)
        doc.remove(two.id)
        let numbers = doc.state.annotations.map { if case .step(_, let n) = $0.kind { n } else { 0 } }
        #expect(numbers == [1, 2])
        #expect(doc.nextStepNumber == 3)
        doc.undo()
        #expect(doc.nextStepNumber == 4) // deleting and renumbering is one undo step
    }

    @Test func theHighlighterKeepsItsOwnColor() {
        let doc = makeDocument()
        doc.setColor(.systemBlue)
        doc.tool = .highlighter
        #expect(doc.color == .systemYellow)
        doc.setColor(.systemGreen)
        doc.tool = .arrow
        #expect(doc.color == .systemBlue)
        doc.tool = .highlighter
        #expect(doc.color == .systemGreen)
    }

    @Test func selectingAHighlightDoesNotTurnTheNextArrowYellow() {
        let doc = makeDocument()
        let highlight = Annotation(kind: .highlighter([.zero, CGPoint(x: 50, y: 0)]), color: .systemYellow)
        doc.add(highlight)
        doc.tool = .select
        doc.select(highlight)
        #expect(doc.shownColor == .systemYellow)
        doc.setColor(.systemGreen)
        #expect(doc.selected?.color == .systemGreen)
        doc.tool = .arrow
        #expect(doc.color == .systemRed)
        doc.tool = .highlighter
        #expect(doc.color == .systemGreen)
    }

    @Test func aHeldArrowKeyIsOneUndoStep() {
        let doc = makeDocument()
        let cover = Annotation(kind: .cover(CGRect(x: 10, y: 10, width: 20, height: 20)), color: .black)
        doc.add(cover)
        doc.select(cover)
        for press in 0..<5 { doc.nudgeSelected(dx: 1, dy: 0, continuing: press > 0) }
        #expect(doc.selected?.bounds.minX == 15)
        doc.undo()
        #expect(doc.selected?.bounds.minX == 10)
    }

    @Test func nudgingStopsBeforeTheAnnotationLeavesThePicture() {
        let doc = makeDocument()
        let cover = Annotation(kind: .cover(CGRect(x: 180, y: 10, width: 10, height: 10)), color: .black)
        doc.add(cover)
        doc.select(cover)
        for _ in 0..<5 { doc.nudgeSelected(dx: 10, dy: 0, continuing: false) }
        #expect(doc.selected?.bounds.minX == 190)
        doc.undo() // refused nudges leave nothing to undo
        #expect(doc.selected?.bounds.minX == 180)
    }

    @Test func duplicatingAStepContinuesTheSequence() {
        let doc = makeDocument()
        doc.add(step(1))
        doc.select(doc.state.annotations[0])
        doc.duplicateSelected()
        #expect(doc.state.annotations.count == 2)
        #expect(doc.nextStepNumber == 3)
        #expect(doc.selectedID == doc.state.annotations[1].id)
    }

    @Test func tabGoesThroughTheAnnotationsAndAround() {
        let doc = makeDocument()
        doc.selectNext()
        #expect(doc.selectedID == nil)
        let all = [step(1), step(2), step(3)]
        all.forEach(doc.add)
        doc.selectNext()
        #expect(doc.selectedID == all[0].id)
        doc.selectNext(backwards: true)
        #expect(doc.selectedID == all[2].id)
        doc.selectNext()
        #expect(doc.selectedID == all[0].id)
    }

    @Test func reorderingIsOneUndoStepAndKeepsTheSelection() {
        let doc = makeDocument()
        let all = [step(1), step(2), step(3)]
        all.forEach(doc.add)
        doc.select(all[0])
        doc.moveSelected(toFront: true)
        #expect(doc.state.annotations.map(\.id) == [all[1].id, all[2].id, all[0].id])
        #expect(doc.selectedID == all[0].id)
        doc.undo()
        #expect(doc.state.annotations.map(\.id) == all.map(\.id))
        doc.moveSelected(toFront: false) // already there
        doc.undo()
        #expect(doc.state.annotations.count == 2)
    }

    @Test func aToolsKeyPressedAgainSwitchesItsShape() {
        let doc = makeDocument()
        doc.switchVariant()
        #expect(doc.variant == .line)
        doc.switchVariant()
        #expect(doc.variant == .arrow)
        doc.tool = .pen // has only one
        doc.switchVariant()
        #expect(doc.variant == nil)
    }

    @Test func textTurnsIntoALabelAndBackInPlace() {
        let doc = makeDocument()
        let text = Annotation(kind: .text(origin: CGPoint(x: 40, y: 50), string: "Hi"), color: .systemYellow)
        doc.add(text)
        doc.select(text)
        doc.setVariant(.label)
        #expect(doc.selected?.kind.variant == .label)
        #expect(doc.selected?.kind.text?.origin == CGPoint(x: 40, y: 50))
        #expect(doc.selected!.bounds.contains(text.bounds)) // the block surrounds the text
        doc.setVariant(.plain)
        #expect(doc.selected?.bounds == text.bounds)
    }

    @Test func everyVariantConvertsToTheOthersOfItsTool() {
        let box = CGRect(x: 1, y: 2, width: 30, height: 40)
        let kinds: [Annotation.Kind] = [.arrow(from: .zero, to: CGPoint(x: 9, y: 9)), .rect(box), .text(origin: .zero, string: "a"), .pixelate(box)]
        for kind in kinds {
            let tool = kind.variant!.tool
            for first in Variant.allCases where first.tool == tool {
                for second in Variant.allCases where second.tool == tool {
                    #expect(kind.converted(to: first).converted(to: second).variant == second)
                }
            }
        }
    }

    @Test func everyColorHasAName() {
        #expect(Annotation.palette.count == Annotation.paletteNames.count)
    }

    @Test func switchingVariantConvertsTheSelection() {
        let doc = makeDocument()
        let area = CGRect(x: 10, y: 10, width: 20, height: 20)
        doc.add(Annotation(kind: .pixelate(area), color: .black))
        doc.select(doc.state.annotations[0])
        doc.setVariant(.line) // another tool's: leaves the selection alone
        doc.setVariant(.cover)
        guard case .cover(let covered)? = doc.selected?.kind else { Issue.record("not covered"); return }
        #expect(covered == area)
        doc.select(nil)
        doc.tool = .arrow
        #expect(doc.variant == .line)
        doc.tool = .pixelate
        #expect(doc.variant == .cover)
    }

    @Test func leavingCropAppliesPendingAdjustmentsAndCancelDropsThem() {
        let doc = makeDocument()
        doc.tool = .rect
        doc.tool = .crop
        doc.pendingCrop = CGRect(x: 10, y: 10, width: 50, height: 50)
        #expect(doc.visibleCrop.width == 50)
        doc.cancelCrop()
        #expect(doc.state.crop == doc.imageBounds)
        #expect(doc.tool == .rect) // back to the tool used before cropping

        doc.tool = .crop
        doc.pendingCrop = CGRect(x: 10, y: 10, width: 50, height: 50)
        doc.finishCrop()
        #expect(doc.state.crop == CGRect(x: 10, y: 10, width: 50, height: 50)) // applied synchronously
    }

    @Test func selectingShowsItsStyleAndRepickingItAddsNoUndoStep() {
        let doc = makeDocument()
        let arrow = Annotation(kind: .arrow(from: .zero, to: CGPoint(x: 40, y: 40)), color: .systemBlue, size: .bold)
        doc.add(arrow)
        doc.tool = .select
        doc.select(arrow)
        #expect(doc.color == .systemBlue && doc.size == .bold)

        doc.undo() // drop the add so only style changes would remain undoable
        doc.redo()
        doc.select(arrow)
        let undoable = doc.canUndo
        doc.setColor(.systemBlue)
        doc.undo()
        #expect(doc.state.annotations.isEmpty == true) // the only undo step was the add itself
        #expect(undoable)
    }

    @Test func savesNeverOverwriteEachOther() {
        let folder = URL(fileURLWithPath: "/tmp/framed")
        let taken: Set<String> = ["Framed x.png", "Framed x (2).png"]
        let url = Exporter.uniqueURL(in: folder, fileName: "Framed x.png") { taken.contains($0.lastPathComponent) }
        #expect(url.lastPathComponent == "Framed x (3).png")
    }
}

struct HighlighterBlendTests {
    @Test func onlyNearWhiteSkipsTheMultiplyBlend() {
        #expect(AnnotationRenderer.isLight(.white, threshold: 0.9))
        #expect(!AnnotationRenderer.isLight(.systemYellow, threshold: 0.9)) // yellow keeps the marker look
    }
}
