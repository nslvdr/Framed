import AppKit

/// Clipboard and file output for finished captures.
@MainActor
enum Exporter {
    nonisolated static var capturesFolder: URL {
        URL.picturesDirectory.appending(path: "Framed", directoryHint: .isDirectory)
    }

    /// Copies of captures that were copied rather than saved, so they still show up in the menu bar
    /// panel's "Recent". Lives in Caches and keeps only the newest `copiedLimit`.
    nonisolated static var copiedFolder: URL {
        URL.cachesDirectory.appending(path: "app.framed.Framed/Copied", directoryHint: .isDirectory)
    }
    nonisolated static let copiedLimit = 10

    /// PNG data tagged with the point size so Retina captures keep their 144 DPI.
    static func pngData(_ image: CGImage, scale: CGFloat) -> Data? {
        bitmap(image, scale: scale).representation(using: .png, properties: [:])
    }

    private static func bitmap(_ image: CGImage, scale: CGFloat) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        return rep
    }

    /// Puts the capture on the clipboard and keeps a copy for "Recent", returning where (nil if it
    /// couldn't be encoded, in which case nothing was copied).
    @discardableResult
    static func copy(_ image: CGImage, scale: CGFloat, date: Date = .now) -> URL? {
        guard let png = pngData(image, scale: scale) else { return nil }
        putOnPasteboard(png, tiff: bitmap(image, scale: scale).tiffRepresentation)
        try? FileManager.default.createDirectory(at: copiedFolder, withIntermediateDirectories: true)
        let url = uniqueURL(in: copiedFolder, fileName: fileName(for: date)) { FileManager.default.fileExists(atPath: $0.path) }
        try? png.write(to: url, options: .atomic)
        prune(copiedFolder, keeping: copiedLimit)
        return url
    }

    /// An image file's picture, turned upright, and its scale (2 for Retina captures).
    static func read(_ url: URL) -> (image: CGImage, scale: CGFloat)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let isTurned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) != 1 // photos, not captures
        let fullSize = max(properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let upright = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: fullSize] as CFDictionary
        guard let image = isTurned ? CGImageSourceCreateThumbnailAtIndex(source, 0, upright) : CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        // `pngData` tags files with their DPI (144 for Retina). Photos use the tag for print sizes instead, so only whole scales count.
        let dpi = properties[kCGImagePropertyDPIWidth] as? CGFloat ?? 72
        return (image, [2, 3].first { abs(dpi - $0 * 72) < 1 } ?? 1)
    }

    /// A file holding `image`, for dragging it into another app.
    static func temporaryFile(_ image: CGImage, scale: CGFloat) -> URL? {
        let url = FileManager.default.temporaryDirectory.appending(path: fileName(for: .now))
        guard let png = pngData(image, scale: scale), (try? png.write(to: url, options: .atomic)) != nil else { return nil }
        return url
    }

    /// Copies an existing PNG (a recent capture) to the clipboard again.
    static func copyFile(_ url: URL) {
        guard let png = try? Data(contentsOf: url) else { return }
        putOnPasteboard(png, tiff: NSImage(data: png)?.tiffRepresentation)
    }

    private static func putOnPasteboard(_ png: Data, tiff: Data?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        if let tiff { pasteboard.setData(tiff, forType: .tiff) }
    }

    @discardableResult
    static func save(_ image: CGImage, scale: CGFloat, date: Date = .now) throws -> URL {
        guard let png = pngData(image, scale: scale) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: capturesFolder, withIntermediateDirectories: true)
        let url = uniqueURL(in: capturesFolder, fileName: fileName(for: date)) { FileManager.default.fileExists(atPath: $0.path) }
        try png.write(to: url, options: .atomic)
        return url
    }

    /// `fileName` in `folder`, or "name (2).png", "name (3).png"… if taken, so saves never overwrite.
    nonisolated static func uniqueURL(in folder: URL, fileName: String, exists: (URL) -> Bool) -> URL {
        let base = (fileName as NSString).deletingPathExtension, ext = (fileName as NSString).pathExtension
        var url = folder.appending(path: fileName)
        var counter = 2
        while exists(url) {
            url = folder.appending(path: "\(base) (\(counter)).\(ext)")
            counter += 1
        }
        return url
    }

    static func revealCapturesFolder() {
        try? FileManager.default.createDirectory(at: capturesFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(capturesFolder)
    }

    /// The newest PNGs across `folders` (saved and copied captures by default), newest first.
    nonisolated static func recentCaptures(in folders: [URL] = [capturesFolder, copiedFolder], limit: Int) -> [URL] {
        let files = folders.flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey],
                                                          options: .skipsHiddenFiles)) ?? []
        }
        let dated = files.filter { $0.pathExtension.lowercased() == "png" }.map { url in
            (url, (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast)
        }
        return dated.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Deletes all but the newest `count` PNGs in `folder`.
    nonisolated static func prune(_ folder: URL, keeping count: Int) {
        for url in recentCaptures(in: [folder], limit: .max).dropFirst(count) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// e.g. "Framed 2026-11-17 at 20.12.03.png"
    nonisolated static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Framed \(formatter.string(from: date)).png"
    }
}
