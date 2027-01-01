import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Remembers how recent captures were annotated, so reopening one brings back the original picture
/// with its markup, crop and backdrop still editable. Kept in Caches, on this Mac only; exported
/// files themselves are always flat.
enum EditableCopy {
    static let limit = 10
    static var folder: URL {
        URL.cachesDirectory.appending(path: "app.framed.Framed/Editable", directoryHint: .isDirectory)
    }

    private struct Record: Codable {
        let scale: CGFloat
        let state: EditorDocument.State
        /// When the exported file was written: if it was changed since, the file wins.
        let exported: Date
    }

    /// Call after exporting `document` to `url`. Writing the original happens in the background.
    @MainActor @discardableResult
    static func keep(_ document: EditorDocument, for url: URL, in folder: URL = folder) -> Task<Void, Never>? {
        guard document.isEdited, let exported = modificationDate(url),
              let record = try? JSONEncoder().encode(Record(scale: document.scale, state: document.state, exported: exported)) else { return nil }
        let image = document.image
        let (picture, details) = files(for: url, in: folder)
        return Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let destination = CGImageDestinationCreateWithURL(picture as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return }
            try? record.write(to: details, options: .atomic) // last, so a record always has its picture
            for old in Exporter.recentCaptures(in: [folder], limit: .max).dropFirst(limit) {
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.removeItem(at: old.deletingPathExtension().appendingPathExtension("json"))
            }
        }
    }

    /// The document `url` was exported from, or nil if it isn't remembered or the file changed since.
    @MainActor
    static func restore(_ url: URL, in folder: URL = folder) -> EditorDocument? {
        let (picture, details) = files(for: url, in: folder)
        guard let data = try? Data(contentsOf: details), let record = try? JSONDecoder().decode(Record.self, from: data),
              let modified = modificationDate(url), abs(modified.timeIntervalSince(record.exported)) < 1,
              let source = CGImageSourceCreateWithURL(picture as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return EditorDocument(image: image, scale: record.scale, state: record.state)
    }

    /// Deletes what was remembered about `url`, e.g. because the capture itself was removed.
    static func forget(_ url: URL, in folder: URL = folder) {
        let (picture, details) = files(for: url, in: folder)
        try? FileManager.default.removeItem(at: details)
        try? FileManager.default.removeItem(at: picture)
    }

    /// Copied and saved captures can share a file name, so the parent folder is part of the key.
    private static func files(for url: URL, in folder: URL) -> (picture: URL, details: URL) {
        let key = "\(url.deletingLastPathComponent().lastPathComponent) \(url.deletingPathExtension().lastPathComponent)"
        return (folder.appending(path: "\(key).png"), folder.appending(path: "\(key).json"))
    }

    private static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
