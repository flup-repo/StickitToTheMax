import Foundation

public struct BackupManifest: Codable, Equatable, Sendable {
    public static let currentFormatVersion = 1

    public let formatVersion: Int
    public let appVersion: String
    public let exportedAt: Date
    public let stickyCount: Int
    public let pictureCount: Int
    public let drawingStrokeCount: Int
    public let referenceCanvasFrame: StickyFrame?

    public init(
        formatVersion: Int = BackupManifest.currentFormatVersion,
        appVersion: String,
        exportedAt: Date = Date(),
        stickyCount: Int,
        pictureCount: Int,
        drawingStrokeCount: Int,
        referenceCanvasFrame: StickyFrame?
    ) {
        self.formatVersion = formatVersion
        self.appVersion = appVersion
        self.exportedAt = exportedAt
        self.stickyCount = stickyCount
        self.pictureCount = pictureCount
        self.drawingStrokeCount = drawingStrokeCount
        self.referenceCanvasFrame = referenceCanvasFrame
    }
}

public enum BackupImportMode: Equatable, Sendable {
    case replace
    case merge
}

public struct BackupExportSummary: Equatable, Sendable {
    public let archiveURL: URL
    public let stickyCount: Int
    public let pictureCount: Int
    public let drawingStrokeCount: Int
    public let archiveSizeBytes: Int64
}

public struct BackupContents: Equatable, Sendable {
    public let manifest: BackupManifest?
    public let notes: [StickyNote]
    public let strokes: [DrawingStroke]
    public let images: [String: Data]
    public let referenceCanvasFrame: NSRect?
}

public struct BackupImportResult: Equatable, Sendable {
    public let notes: [StickyNote]
    public let strokes: [DrawingStroke]
    public let importedNoteCount: Int
    public let importedPictureCount: Int
    public let importedStrokeCount: Int
    public let referenceCanvasFrame: NSRect?
}

public enum BackupArchiveError: LocalizedError, Equatable {
    case archiveCreationFailed(String)
    case archiveExtractionFailed(String)
    case invalidArchive(String)
    case unsupportedFormatVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .archiveCreationFailed(let detail):
            return "Could not create backup archive: \(detail)"
        case .archiveExtractionFailed(let detail):
            return "Could not extract backup archive: \(detail)"
        case .invalidArchive(let detail):
            return "The selected file is not a valid StickitToTheMax backup: \(detail)"
        case .unsupportedFormatVersion(let version):
            return "This backup uses format version \(version), which requires a newer version of StickitToTheMax."
        }
    }
}

/// Exports and imports StickitToTheMax content (stickies, picture attachments, drawings, and
/// canonical layout metadata) as a compact, universal standard `.zip` archive using macOS's
/// built-in `/usr/bin/ditto` archiver (zero third-party dependencies).
public enum BackupArchive {
    private static let manifestFilename = "manifest.json"
    private static let stickiesFilename = "stickies.json"
    private static let drawingsFilename = "drawings.json"
    private static let imagesDirName = "images"

    public static func defaultBackupFilename(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "StickitToTheMax-Backup-\(formatter.string(from: date)).zip"
    }

    @discardableResult
    public static func exportBackup(
        notes: [StickyNote],
        strokes: [DrawingStroke],
        imagesDirectoryURL: URL,
        referenceCanvasFrame: NSRect?,
        appVersion: String,
        to destinationURL: URL
    ) throws -> BackupExportSummary {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory
            .appendingPathComponent("StickitToTheMax-Export-\(UUID().uuidString)", isDirectory: true)
        let stageDir = workDir.appendingPathComponent("payload", isDirectory: true)
        let stagedImagesDir = stageDir.appendingPathComponent(imagesDirName, isDirectory: true)
        let tempZipURL = workDir.appendingPathComponent("backup.zip")

        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // Copy only images actually referenced by current stickies
        var copiedImageNames = Set<String>()
        for note in notes {
            guard let rawFilename = note.imageFilename, !rawFilename.isEmpty else { continue }
            let safeName = sanitizedFilename(rawFilename)
            guard !safeName.isEmpty, !copiedImageNames.contains(safeName) else { continue }
            let sourceURL = imagesDirectoryURL.appendingPathComponent(safeName)
            guard fm.fileExists(atPath: sourceURL.path) else { continue }
            if copiedImageNames.isEmpty {
                try fm.createDirectory(at: stagedImagesDir, withIntermediateDirectories: true)
            }
            let destImageURL = stagedImagesDir.appendingPathComponent(safeName)
            try fm.copyItem(at: sourceURL, to: destImageURL)
            copiedImageNames.insert(safeName)
        }

        // Compact JSON (deflate-compressed inside .zip for smallest file size)
        let stickiesEncoder = JSONEncoder()
        stickiesEncoder.outputFormatting = [.sortedKeys]
        stickiesEncoder.dateEncodingStrategy = .iso8601
        let stickiesData = try stickiesEncoder.encode(notes)
        try stickiesData.write(to: stageDir.appendingPathComponent(stickiesFilename), options: [.atomic])

        let drawingsEncoder = JSONEncoder()
        drawingsEncoder.outputFormatting = [.sortedKeys]
        let drawingsData = try drawingsEncoder.encode(strokes)
        try drawingsData.write(to: stageDir.appendingPathComponent(drawingsFilename), options: [.atomic])

        let manifest = BackupManifest(
            appVersion: appVersion,
            stickyCount: notes.count,
            pictureCount: copiedImageNames.count,
            drawingStrokeCount: strokes.count,
            referenceCanvasFrame: referenceCanvasFrame.map { StickyFrame(rect: $0) }
        )
        let manifestEncoder = JSONEncoder()
        manifestEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        manifestEncoder.dateEncodingStrategy = .iso8601
        let manifestData = try manifestEncoder.encode(manifest)
        try manifestData.write(to: stageDir.appendingPathComponent(manifestFilename), options: [.atomic])

        // Create standard PKZIP archive without macOS resource-fork metadata
        do {
            try runDitto(arguments: ["-c", "-k", "--norsrc", stageDir.path, tempZipURL.path])
        } catch {
            throw BackupArchiveError.archiveCreationFailed(error.localizedDescription)
        }

        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempZipURL)
        } else {
            try fm.moveItem(at: tempZipURL, to: destinationURL)
        }

        let attrs = try? fm.attributesOfItem(atPath: destinationURL.path)
        let sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        return BackupExportSummary(
            archiveURL: destinationURL,
            stickyCount: notes.count,
            pictureCount: copiedImageNames.count,
            drawingStrokeCount: strokes.count,
            archiveSizeBytes: sizeBytes
        )
    }

    public static func readBackup(from archiveURL: URL) throws -> BackupContents {
        let fm = FileManager.default
        guard fm.fileExists(atPath: archiveURL.path) else {
            throw BackupArchiveError.invalidArchive("File does not exist.")
        }

        let extractDir = fm.temporaryDirectory
            .appendingPathComponent("StickitToTheMax-Import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: extractDir) }

        do {
            try runDitto(arguments: ["-x", "-k", archiveURL.path, extractDir.path])
        } catch {
            throw BackupArchiveError.archiveExtractionFailed(error.localizedDescription)
        }

        let payloadRoot = resolvePayloadRoot(in: extractDir)

        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601

        let manifestURL = payloadRoot.appendingPathComponent(manifestFilename)
        var manifest: BackupManifest?
        if fm.fileExists(atPath: manifestURL.path) {
            do {
                let data = try Data(contentsOf: manifestURL)
                let decoded = try isoDecoder.decode(BackupManifest.self, from: data)
                if decoded.formatVersion > BackupManifest.currentFormatVersion {
                    throw BackupArchiveError.unsupportedFormatVersion(decoded.formatVersion)
                }
                manifest = decoded
            } catch let error as BackupArchiveError {
                throw error
            } catch {
                throw BackupArchiveError.invalidArchive("Could not read manifest.json (\(error.localizedDescription)).")
            }
        }

        let stickiesURL = payloadRoot.appendingPathComponent(stickiesFilename)
        let drawingsURL = payloadRoot.appendingPathComponent(drawingsFilename)

        let hasStickies = fm.fileExists(atPath: stickiesURL.path)
        let hasDrawings = fm.fileExists(atPath: drawingsURL.path)
        guard hasStickies || hasDrawings else {
            throw BackupArchiveError.invalidArchive("Archive does not contain stickies.json or drawings.json.")
        }

        let notes: [StickyNote]
        if hasStickies {
            do {
                let data = try Data(contentsOf: stickiesURL)
                notes = try isoDecoder.decode([StickyNote].self, from: data)
            } catch {
                throw BackupArchiveError.invalidArchive("Could not parse stickies.json (\(error.localizedDescription)).")
            }
        } else {
            notes = []
        }

        let strokes: [DrawingStroke]
        if hasDrawings {
            do {
                let data = try Data(contentsOf: drawingsURL)
                strokes = try JSONDecoder().decode([DrawingStroke].self, from: data)
            } catch {
                throw BackupArchiveError.invalidArchive("Could not parse drawings.json (\(error.localizedDescription)).")
            }
        } else {
            strokes = []
        }

        let imagesDir = payloadRoot.appendingPathComponent(imagesDirName, isDirectory: true)
        var images: [String: Data] = [:]
        for note in notes {
            guard let rawFilename = note.imageFilename, !rawFilename.isEmpty else { continue }
            let safeName = sanitizedFilename(rawFilename)
            guard !safeName.isEmpty, images[safeName] == nil else { continue }
            let imageURL = imagesDir.appendingPathComponent(safeName)
            if fm.fileExists(atPath: imageURL.path), let data = try? Data(contentsOf: imageURL) {
                images[safeName] = data
            }
        }

        return BackupContents(
            manifest: manifest,
            notes: notes,
            strokes: strokes,
            images: images,
            referenceCanvasFrame: manifest?.referenceCanvasFrame?.nsRect
        )
    }

    public static func applyImport(
        contents: BackupContents,
        mode: BackupImportMode,
        existingNotes: [StickyNote],
        existingStrokes: [DrawingStroke],
        existingReferenceCanvasFrame: NSRect?,
        stickyStore: StickyStore,
        drawingStore: DrawingStore
    ) throws -> BackupImportResult {
        // Persist imported images first with fresh UUID filenames so existing images are never
        // clobbered mid-import (and merge mode can never collide on filename).
        var savedFilenameMap: [String: String] = [:]
        var importedPictureCount = 0
        for (originalName, data) in contents.images {
            let ext = URL(fileURLWithPath: originalName).pathExtension
            let safeExt = ext.isEmpty ? "png" : ext.lowercased()
            let newFilename = try stickyStore.saveImageData(data, fileExtension: safeExt)
            savedFilenameMap[originalName] = newFilename
            importedPictureCount += 1
        }

        var existingNoteIDs = Set(existingNotes.map(\.id))
        var preparedNotes: [StickyNote] = []
        preparedNotes.reserveCapacity(contents.notes.count)

        for note in contents.notes {
            let mappedImageFilename: String?
            if let rawName = note.imageFilename {
                let safeName = sanitizedFilename(rawName)
                mappedImageFilename = savedFilenameMap[safeName]
            } else {
                mappedImageFilename = nil
            }

            let targetID: UUID
            if mode == .merge, existingNoteIDs.contains(note.id) {
                targetID = UUID()
            } else {
                targetID = note.id
            }
            existingNoteIDs.insert(targetID)

            preparedNotes.append(StickyNote(
                id: targetID,
                title: note.title,
                body: note.body,
                color: note.color,
                isDone: note.isDone,
                fontSize: note.fontSize,
                imageFilename: mappedImageFilename,
                frame: note.frame,
                createdAt: note.createdAt,
                updatedAt: note.updatedAt
            ))
        }

        var existingStrokeIDs = Set(existingStrokes.map(\.id))
        var preparedStrokes: [DrawingStroke] = []
        preparedStrokes.reserveCapacity(contents.strokes.count)

        for stroke in contents.strokes {
            let targetID: UUID
            if mode == .merge, existingStrokeIDs.contains(stroke.id) {
                targetID = UUID()
            } else {
                targetID = stroke.id
            }
            existingStrokeIDs.insert(targetID)

            preparedStrokes.append(DrawingStroke(
                id: targetID,
                points: stroke.points,
                color: stroke.color,
                lineWidth: stroke.lineWidth
            ))
        }

        let finalNotes: [StickyNote]
        let finalStrokes: [DrawingStroke]
        let finalReferenceCanvasFrame: NSRect?

        switch mode {
        case .replace:
            finalNotes = preparedNotes
            finalStrokes = preparedStrokes
            finalReferenceCanvasFrame = contents.referenceCanvasFrame
        case .merge:
            finalNotes = existingNotes + preparedNotes
            finalStrokes = existingStrokes + preparedStrokes
            finalReferenceCanvasFrame = existingReferenceCanvasFrame ?? contents.referenceCanvasFrame
        }

        stickyStore.saveImmediately(finalNotes)
        drawingStore.saveImmediately(finalStrokes)

        // In replace mode, clean up old unreferenced image files after the new state is persisted
        if mode == .replace {
            let activeFilenames = Set(finalNotes.compactMap(\.imageFilename))
            for oldNote in existingNotes {
                if let oldFilename = oldNote.imageFilename, !activeFilenames.contains(oldFilename) {
                    stickyStore.deleteImage(filename: oldFilename)
                }
            }
        }

        return BackupImportResult(
            notes: finalNotes,
            strokes: finalStrokes,
            importedNoteCount: preparedNotes.count,
            importedPictureCount: importedPictureCount,
            importedStrokeCount: preparedStrokes.count,
            referenceCanvasFrame: finalReferenceCanvasFrame
        )
    }

    // MARK: - Helpers

    private static func sanitizedFilename(_ raw: String) -> String {
        URL(fileURLWithPath: raw).lastPathComponent
    }

    private static func resolvePayloadRoot(in extractDir: URL) -> URL {
        let fm = FileManager.default
        let rootHasPayload =
            fm.fileExists(atPath: extractDir.appendingPathComponent(manifestFilename).path) ||
            fm.fileExists(atPath: extractDir.appendingPathComponent(stickiesFilename).path) ||
            fm.fileExists(atPath: extractDir.appendingPathComponent(drawingsFilename).path)
        if rootHasPayload {
            return extractDir
        }

        // Handle archives re-zipped by Finder with a single enclosing folder
        guard let children = try? fm.contentsOfDirectory(
            at: extractDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return extractDir
        }

        let visibleDirs = children.filter { url in
            url.lastPathComponent != "__MACOSX" &&
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        if visibleDirs.count == 1 {
            return visibleDirs[0]
        }
        return extractDir
    }

    private static func runDitto(arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        let stderrPipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let message = (errText?.isEmpty == false) ? errText! : "ditto exited with status \(process.terminationStatus)"
            throw NSError(
                domain: "StickitToTheMax.BackupArchive",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
    }
}
