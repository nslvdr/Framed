import AppKit
import Testing
@testable import Framed

@MainActor
struct TextRecognizerTests {
    @Test func readsLinesTopToBottom() async throws {
        let text = try await TextRecognizer.text(in: SnapshotTests.page(width: 1000, height: 300))
        let lines = text.components(separatedBy: "\n")
        #expect(lines.first == "Invoices")
        #expect(lines.dropFirst().allSatisfy { $0.contains("4021 7788") })
    }
}
