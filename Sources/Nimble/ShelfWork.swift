import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Arbeiten an Dateien in der Ablage: packen, entpacken, Bilder umwandeln, PDF erstellen.
/// Alles mit Bordmitteln von macOS, offline. Ergebnisse landen in einem eigenen Arbeitsordner,
/// die Originale bleiben unverändert. Läuft im Hintergrund (keine UI-Zugriffe hier).
enum ShelfWork {
    enum Failure: LocalizedError {
        case unreadable(String)
        case tool(String)
        case nothingToDo

        var errorDescription: String? {
            switch self {
            case .unreadable(let name): return "„\(name)“ ließ sich nicht lesen."
            case .tool(let message): return message.isEmpty ? "Das hat nicht geklappt." : message
            case .nothingToDo: return "Dafür passt keine der Dateien."
            }
        }
    }

    /// Arbeitsordner: ~/Library/Caches/de.florian.nimble/Ablage – wird beim Start von Nimble geleert
    nonisolated(unsafe) static var root: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("de.florian.nimble", isDirectory: true)
        .appendingPathComponent("Ablage", isDirectory: true)

    static func clearWorkFolder() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Eigener Unterordner je Arbeitsschritt, damit die Ergebnisse ihre schönen Namen behalten
    static func jobFolder() throws -> URL {
        let url = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Erkennen

    static func type(of url: URL) -> UTType? {
        (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: url.pathExtension)
    }

    static func isImage(_ url: URL) -> Bool {
        guard let t = type(of: url), t.conforms(to: .image), !t.conforms(to: .pdf) else { return false }
        return CGImageSourceCreateWithURL(url as CFURL, nil).map { CGImageSourceGetCount($0) > 0 } ?? false
    }

    static func isPDF(_ url: URL) -> Bool { type(of: url)?.conforms(to: .pdf) ?? false }
    static func isZip(_ url: URL) -> Bool { type(of: url)?.conforms(to: .zip) ?? (url.pathExtension.lowercased() == "zip") }

    static var canWriteHEIC: Bool {
        let ids = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return ids.contains(UTType.heic.identifier)
    }

    // MARK: Packen

    static func zip(_ urls: [URL]) throws -> [URL] {
        guard !urls.isEmpty else { throw Failure.nothingToDo }
        let job = try jobFolder()
        if urls.count == 1 {
            let src = urls[0]
            let out = unique(job.appendingPathComponent(src.lastPathComponent + ".zip"))
            try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", src.path, out.path])
            return [out]
        }
        // Mehrere Dateien: in einen Sammelordner klonen (APFS: kostet keinen Platz), dessen Inhalt packen
        let staging = job.appendingPathComponent("Archiv", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        for src in urls {
            try FileManager.default.copyItem(at: src, to: unique(staging.appendingPathComponent(src.lastPathComponent)))
        }
        let out = job.appendingPathComponent("Archiv.zip")
        try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", staging.path, out.path])
        try? FileManager.default.removeItem(at: staging)
        return [out]
    }

    static func unzip(_ urls: [URL]) throws -> [URL] {
        let zips = urls.filter(isZip)
        guard !zips.isEmpty else { throw Failure.nothingToDo }
        var results: [URL] = []
        for zip in zips {
            let job = try jobFolder()
            let out = job.appendingPathComponent(zip.deletingPathExtension().lastPathComponent, isDirectory: true)
            try run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path])
            let items = (try? FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil,
                                                                      options: [.skipsHiddenFiles])) ?? []
            let content = items.filter { $0.lastPathComponent != "__MACOSX" }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            // Ein einzelner Ordner im Archiv → direkt diesen nehmen, sonst den Ordner mit allem
            results += content.count == 1 ? content : [out]
        }
        return results
    }

    // MARK: Bilder

    enum ImageFormat: Sendable {
        case jpeg, png, heic, same

        var type: UTType? {
            switch self {
            case .jpeg: return .jpeg
            case .png: return .png
            case .heic: return .heic
            case .same: return nil
            }
        }
    }

    static func convertImages(_ urls: [URL], format: ImageFormat, maxPixel: Int?, stripMetadata: Bool) throws -> [URL] {
        let images = urls.filter(isImage)
        guard !images.isEmpty else { throw Failure.nothingToDo }
        let job = try jobFolder()
        return try images.map { try convertImage($0, format: format, maxPixel: maxPixel, stripMetadata: stripMetadata, into: job) }
    }

    static func convertImage(_ url: URL, format: ImageFormat, maxPixel: Int?, stripMetadata: Bool, into dir: URL) throws -> URL {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 else {
            throw Failure.unreadable(url.lastPathComponent)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longest = max(w, h, 1)
        let target = min(maxPixel ?? longest, longest)
        // Vorschau-Weg mit „WithTransform“: dreht das Bild nach der EXIF-Ausrichtung gleich richtig
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            throw Failure.unreadable(url.lastPathComponent)
        }

        let writable = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        let sourceType = CGImageSourceGetType(src).map { $0 as String }
        let outType: UTType
        if let t = format.type {
            outType = t
        } else if let s = sourceType, writable.contains(s), let t = UTType(s) {
            outType = t
        } else {
            outType = .jpeg
        }
        let ext = outType == .jpeg ? "jpg" : (outType.preferredFilenameExtension ?? "img")
        let out = unique(dir.appendingPathComponent(url.deletingPathExtension().lastPathComponent).appendingPathExtension(ext))
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, outType.identifier as CFString, 1, nil) else {
            throw Failure.tool("Dieses Format kann macOS hier nicht schreiben.")
        }

        var outProps: [CFString: Any] = [:]
        if !stripMetadata {
            outProps = props
            for key in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDepth,
                        kCGImagePropertyOrientation, kCGImagePropertyProfileName] {
                outProps.removeValue(forKey: key)
            }
            // Schon richtig gedreht → Ausrichtung zurücksetzen
            outProps[kCGImagePropertyOrientation] = 1
            if var tiff = outProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                outProps[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        if outType == .jpeg || outType == .heic {
            outProps[kCGImageDestinationLossyCompressionQuality] = 0.85
        }
        CGImageDestinationAddImage(dest, image, outProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure.tool("„\(url.lastPathComponent)“ ließ sich nicht umwandeln.") }
        return out
    }

    // MARK: PDF

    /// Bilder und PDFs in der gegebenen Reihenfolge zu einem PDF zusammenfügen (Bilder auf A4, passend gedreht)
    static func makePDF(_ urls: [URL]) throws -> [URL] {
        let parts = urls.filter { isImage($0) || isPDF($0) }
        guard !parts.isEmpty else { throw Failure.nothingToDo }
        let doc = PDFDocument()
        for url in parts {
            if isPDF(url) {
                guard let src = PDFDocument(url: url), !src.isLocked else { throw Failure.unreadable(url.lastPathComponent) }
                for i in 0..<src.pageCount {
                    if let page = src.page(at: i)?.copy() as? PDFPage { doc.insert(page, at: doc.pageCount) }
                }
            } else {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 3000,
                      ] as CFDictionary) else { throw Failure.unreadable(url.lastPathComponent) }
                let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                let landscape = cg.width > cg.height
                let box = landscape ? NSRect(x: 0, y: 0, width: 842, height: 595) : NSRect(x: 0, y: 0, width: 595, height: 842)
                guard let page = PDFPage(image: image, options: [.mediaBox: NSValue(rect: box), .compressionQuality: 0.8]) else {
                    throw Failure.unreadable(url.lastPathComponent)
                }
                doc.insert(page, at: doc.pageCount)
            }
        }
        guard doc.pageCount > 0 else { throw Failure.nothingToDo }
        let job = try jobFolder()
        let name = parts.count == 1 ? parts[0].deletingPathExtension().lastPathComponent : "Zusammengefügt"
        let out = unique(job.appendingPathComponent(name).appendingPathExtension("pdf"))
        guard doc.write(to: out) else { throw Failure.tool("Das PDF ließ sich nicht schreiben.") }
        return [out]
    }

    // MARK: Hilfen

    /// „Name.ext“, sonst „Name 2.ext“, „Name 3.ext“ …
    static func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let message = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw Failure.tool(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
