import Vision

/// Reads the text in a capture, entirely on this Mac.
enum TextRecognizer {
    /// The recognized lines, top to bottom; empty if there is no text.
    static func text(in image: CGImage) async throws -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        let lines = try await request.perform(on: image)
        return lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
