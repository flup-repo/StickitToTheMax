import AppKit
import Foundation

// MARK: - Workspace Backend Protocol

public protocol WorkspaceBackend: AnyObject {
    var modeName: String { get }

    func getWorkspace(includeStrokes: Bool) -> WorkspaceSnapshot
    func listStickies(filter: ListStickiesFilter) -> [StickyNote]
    func getSticky(id: UUID) -> StickyNote?
    func createSticky(_ params: CreateStickyParams) throws -> StickyNote
    func createPictureSticky(_ params: CreatePictureStickyParams) throws -> StickyNote
    func updateSticky(_ params: UpdateStickyParams) throws -> StickyNote
    func deleteStickies(ids: [UUID]) -> [UUID]
    func deleteDoneStickies() -> [UUID]
    func arrangeStickies(_ params: ArrangeParams) throws -> [StickyNote]
    func applyStickiesVisibility(_ visible: Bool) -> Bool
    func listDrawings(includePoints: Bool) -> [DrawingInfo]
    func addDrawingStroke(_ params: AddDrawingParams) throws -> DrawingStroke
    func deleteDrawings(ids: [UUID]?, clearAll: Bool) -> Int
}

// MARK: - Shared Command Router

public final class WorkspaceCommandRouter {
    private let backend: WorkspaceBackend

    public init(backend: WorkspaceBackend) {
        self.backend = backend
    }

    public func handle(_ request: AgentRequest) -> AgentResponse {
        do {
            let value = try dispatch(command: request.command, params: request.params)
            return .success(value, mode: backend.modeName)
        } catch {
            return .failure(error.localizedDescription, mode: backend.modeName)
        }
    }

    private func dispatch(command: String, params: [String: JSONValue]) throws -> JSONValue {
        switch command {
        case "ping":
            return .object([
                "status": .string("ok"),
                "mode": .string(backend.modeName)
            ])

        case "get_workspace":
            let includeStrokes = params["include_strokes"]?.boolValue ?? false
            let snapshot = backend.getWorkspace(includeStrokes: includeStrokes)
            return try JSONValue.fromEncodable(snapshot)

        case "list_stickies":
            let color = try parseOptionalColor(params["color"])
            let isDone = params["is_done"]?.boolValue
            let query = params["query"]?.stringValue
            let isImage = params["is_image"]?.boolValue
            let notes = backend.listStickies(filter: ListStickiesFilter(
                color: color,
                isDone: isDone,
                query: query,
                isImage: isImage
            ))
            return try JSONValue.fromEncodable(notes)

        case "get_sticky":
            let id = try parseRequiredUUID(params["id"], field: "id")
            guard let note = backend.getSticky(id: id) else {
                throw WorkspaceCommandError.notFound("Sticky not found: \(id.uuidString)")
            }
            return try JSONValue.fromEncodable(note)

        case "create_sticky":
            let title = params["title"]?.stringValue ?? ""
            let body = params["body"]?.stringValue ?? ""
            let color = try parseOptionalColor(params["color"]) ?? .yellow
            let isDone = params["is_done"]?.boolValue ?? false
            let fontSize = params["font_size"]?.doubleValue
            let frame = try parseOptionalFrame(params)
            let nearID = try parseOptionalUUID(params["near_id"], field: "near_id")
            let note = try backend.createSticky(CreateStickyParams(
                title: title,
                body: body,
                color: color,
                isDone: isDone,
                fontSize: fontSize,
                frame: frame,
                nearID: nearID
            ))
            return try JSONValue.fromEncodable(note)

        case "create_picture_sticky":
            guard let imagePath = params["image_path"]?.stringValue, !imagePath.isEmpty else {
                throw WorkspaceCommandError.invalidParameter("`image_path` is required.")
            }
            let title = params["title"]?.stringValue
            let color = try parseOptionalColor(params["color"]) ?? .yellow
            let frame = try parseOptionalFrame(params)
            let note = try backend.createPictureSticky(CreatePictureStickyParams(
                imagePath: imagePath,
                title: title,
                color: color,
                frame: frame
            ))
            return try JSONValue.fromEncodable(note)

        case "update_sticky":
            let id = try parseRequiredUUID(params["id"], field: "id")
            let color = try parseOptionalColor(params["color"])
            let note = try backend.updateSticky(UpdateStickyParams(
                id: id,
                title: params["title"]?.stringValue,
                body: params["body"]?.stringValue,
                color: color,
                isDone: params["is_done"]?.boolValue,
                fontSize: params["font_size"]?.doubleValue,
                x: params["x"]?.doubleValue ?? params["frame"]?["x"]?.doubleValue,
                y: params["y"]?.doubleValue ?? params["frame"]?["y"]?.doubleValue,
                width: params["width"]?.doubleValue ?? params["frame"]?["width"]?.doubleValue,
                height: params["height"]?.doubleValue ?? params["frame"]?["height"]?.doubleValue
            ))
            return try JSONValue.fromEncodable(note)

        case "delete_stickies":
            var ids: [UUID] = []
            if let idVal = params["id"]?.stringValue {
                guard let uuid = UUID(uuidString: idVal) else {
                    throw WorkspaceCommandError.invalidParameter("Invalid UUID for `id`: \(idVal)")
                }
                ids.append(uuid)
            }
            if let arr = params["ids"]?.arrayValue {
                for item in arr {
                    guard let s = item.stringValue, let uuid = UUID(uuidString: s) else {
                        throw WorkspaceCommandError.invalidParameter("Invalid UUID in `ids`.")
                    }
                    ids.append(uuid)
                }
            }
            guard !ids.isEmpty else {
                throw WorkspaceCommandError.invalidParameter("Provide `id` or non-empty `ids`.")
            }
            let deleted = backend.deleteStickies(ids: ids)
            return .object([
                "deleted_ids": .array(deleted.map { .string($0.uuidString) }),
                "deleted_count": .int(deleted.count)
            ])

        case "delete_done_stickies":
            let deleted = backend.deleteDoneStickies()
            return .object([
                "deleted_ids": .array(deleted.map { .string($0.uuidString) }),
                "deleted_count": .int(deleted.count)
            ])

        case "arrange_stickies":
            guard let modeRaw = params["mode"]?.stringValue,
                  let mode = ArrangeMode(rawValue: modeRaw) else {
                let valid = ArrangeMode.allCases.map(\.rawValue).joined(separator: ", ")
                throw WorkspaceCommandError.invalidParameter("`mode` must be one of: \(valid)")
            }
            let ids: [UUID]? = try params["ids"]?.arrayValue.map { arr in
                try arr.map { item in
                    guard let s = item.stringValue, let uuid = UUID(uuidString: s) else {
                        throw WorkspaceCommandError.invalidParameter("Invalid UUID in `ids`.")
                    }
                    return uuid
                }
            }
            let sortBy: ArrangeSortBy?
            if let sortRaw = params["sort_by"]?.stringValue {
                guard let parsed = ArrangeSortBy(rawValue: sortRaw) else {
                    let valid = ArrangeSortBy.allCases.map(\.rawValue).joined(separator: ", ")
                    throw WorkspaceCommandError.invalidParameter("`sort_by` must be one of: \(valid)")
                }
                sortBy = parsed
            } else {
                sortBy = nil
            }
            let area = try parseOptionalRect(params["area"], field: "area")
            let placements: [CustomStickyPlacement]?
            if let rawPlacements = params["placements"]?.arrayValue {
                placements = try rawPlacements.map { item in
                    guard let obj = item.objectValue else {
                        throw WorkspaceCommandError.invalidParameter("Each placement must be an object.")
                    }
                    let id = try parseRequiredUUID(obj["id"], field: "placements[].id")
                    guard let x = obj["x"]?.doubleValue, let y = obj["y"]?.doubleValue else {
                        throw WorkspaceCommandError.invalidParameter("Each placement requires numeric `x` and `y`.")
                    }
                    return CustomStickyPlacement(
                        id: id,
                        x: x,
                        y: y,
                        width: obj["width"]?.doubleValue,
                        height: obj["height"]?.doubleValue
                    )
                }
            } else {
                placements = nil
            }

            let updated = try backend.arrangeStickies(ArrangeParams(
                mode: mode,
                ids: ids,
                columns: params["columns"]?.intValue,
                spacing: params["spacing"]?.doubleValue ?? 20,
                padding: params["padding"]?.doubleValue ?? 40,
                sortBy: sortBy,
                area: area,
                placements: placements
            ))
            return try JSONValue.fromEncodable(updated)

        case "set_stickies_visibility":
            guard let visible = params["visible"]?.boolValue else {
                throw WorkspaceCommandError.invalidParameter("`visible` (boolean) is required.")
            }
            let result = backend.applyStickiesVisibility(visible)
            return .object(["stickiesVisible": .bool(result)])

        case "list_drawings":
            let includePoints = params["include_points"]?.boolValue ?? false
            let drawings = backend.listDrawings(includePoints: includePoints)
            return try JSONValue.fromEncodable(drawings)

        case "add_drawing_stroke":
            guard let rawPoints = params["points"]?.arrayValue, !rawPoints.isEmpty else {
                throw WorkspaceCommandError.invalidParameter("`points` must be a non-empty array of {x, y} objects.")
            }
            let points: [DrawingPoint] = try rawPoints.map { item in
                guard let x = item["x"]?.doubleValue, let y = item["y"]?.doubleValue else {
                    throw WorkspaceCommandError.invalidParameter("Each point requires numeric `x` and `y`.")
                }
                return DrawingPoint(x: x, y: y)
            }
            let color: PenColor
            if let colorRaw = params["color"]?.stringValue {
                guard let parsed = PenColor(rawValue: colorRaw.lowercased()) else {
                    let valid = PenColor.allCases.map(\.rawValue).joined(separator: ", ")
                    throw WorkspaceCommandError.invalidParameter("`color` must be one of: \(valid)")
                }
                color = parsed
            } else {
                color = .yellow
            }
            let lineWidth = params["line_width"]?.doubleValue ?? DrawingStroke.defaultLineWidth
            let stroke = try backend.addDrawingStroke(AddDrawingParams(
                points: points,
                color: color,
                lineWidth: lineWidth
            ))
            return try JSONValue.fromEncodable(stroke)

        case "delete_drawings":
            let clearAll = params["clear_all"]?.boolValue ?? false
            let ids: [UUID]? = try params["ids"]?.arrayValue.map { arr in
                try arr.map { item in
                    guard let s = item.stringValue, let uuid = UUID(uuidString: s) else {
                        throw WorkspaceCommandError.invalidParameter("Invalid UUID in `ids`.")
                    }
                    return uuid
                }
            }
            if !clearAll && (ids == nil || ids?.isEmpty == true) {
                throw WorkspaceCommandError.invalidParameter("Provide `ids` or set `clear_all: true`.")
            }
            let removedCount = backend.deleteDrawings(ids: ids, clearAll: clearAll)
            return .object(["deleted_count": .int(removedCount)])

        default:
            throw WorkspaceCommandError.invalidParameter("Unknown command: \(command)")
        }
    }

    // MARK: - Parsing Helpers

    private func parseRequiredUUID(_ value: JSONValue?, field: String) throws -> UUID {
        guard let str = value?.stringValue, let uuid = UUID(uuidString: str) else {
            throw WorkspaceCommandError.invalidParameter("`\(field)` must be a valid UUID string.")
        }
        return uuid
    }

    private func parseOptionalUUID(_ value: JSONValue?, field: String) throws -> UUID? {
        guard let value, value != .null else { return nil }
        guard let str = value.stringValue, let uuid = UUID(uuidString: str) else {
            throw WorkspaceCommandError.invalidParameter("`\(field)` must be a valid UUID string.")
        }
        return uuid
    }

    private func parseOptionalColor(_ value: JSONValue?) throws -> StickyColor? {
        guard let value, value != .null else { return nil }
        guard let str = value.stringValue, let color = StickyColor(rawValue: str.lowercased()) else {
            let valid = StickyColor.allCases.map(\.rawValue).joined(separator: ", ")
            throw WorkspaceCommandError.invalidParameter("`color` must be one of: \(valid)")
        }
        return color
    }

    private func parseOptionalFrame(_ params: [String: JSONValue]) throws -> StickyFrame? {
        if let frameVal = params["frame"], frameVal != .null {
            return try parseOptionalRect(frameVal, field: "frame")
        }
        let x = params["x"]?.doubleValue
        let y = params["y"]?.doubleValue
        let w = params["width"]?.doubleValue
        let h = params["height"]?.doubleValue
        if x != nil || y != nil || w != nil || h != nil {
            guard let x, let y else {
                throw WorkspaceCommandError.invalidParameter("When specifying position, both `x` and `y` are required.")
            }
            let size = CanvasTransform.clampedStickySize(NSSize(
                width: CGFloat(w ?? StickyNote.defaultWidth),
                height: CGFloat(h ?? StickyNote.defaultHeight)
            ))
            return StickyFrame(x: x, y: y, width: Double(size.width), height: Double(size.height))
        }
        return nil
    }

    private func parseOptionalRect(_ value: JSONValue?, field: String) throws -> StickyFrame? {
        guard let value, value != .null else { return nil }
        guard let x = value["x"]?.doubleValue,
              let y = value["y"]?.doubleValue,
              let w = value["width"]?.doubleValue,
              let h = value["height"]?.doubleValue else {
            throw WorkspaceCommandError.invalidParameter("`\(field)` must contain numeric `x`, `y`, `width`, and `height`.")
        }
        return StickyFrame(x: x, y: y, width: w, height: h)
    }
}

// MARK: - Disk Fallback Backend (used when GUI app is not running)

public final class DiskWorkspaceBackend: WorkspaceBackend {
    public let modeName = "disk_fallback"

    private let stickyStore: StickyStore
    private let drawingStore: DrawingStore
    private let referenceCanvasDefaultsKey = "StickitToTheMax.referenceCanvasFrame"
    private let fallbackCanvasFrame: NSRect

    public init(
        stickyStore: StickyStore = StickyStore(),
        drawingStore: DrawingStore = DrawingStore(),
        fallbackCanvasFrame: NSRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
    ) {
        self.stickyStore = stickyStore
        self.drawingStore = drawingStore
        self.fallbackCanvasFrame = fallbackCanvasFrame
    }

    private func loadReferenceCanvasFrame() -> NSRect? {
        guard let raw = UserDefaults.standard.string(forKey: referenceCanvasDefaultsKey) else {
            return nil
        }
        let rect = NSRectFromString(raw)
        return (rect.width > 100 && rect.height > 100) ? rect : nil
    }

    private func effectiveCanvasRect() -> NSRect {
        loadReferenceCanvasFrame() ?? fallbackCanvasFrame
    }

    private func loadNotes() -> [StickyNote] {
        stickyStore.load() ?? []
    }

    public func getWorkspace(includeStrokes: Bool) -> WorkspaceSnapshot {
        let notes = loadNotes()
        let strokes = drawingStore.load()
        let refRect = loadReferenceCanvasFrame()
        let canvas = CanvasInfo(
            referenceCanvasFrame: refRect.map { StickyFrame(rect: $0) },
            screenFrames: [StickyFrame(rect: effectiveCanvasRect())],
            visibleScreenFrames: [StickyFrame(rect: effectiveCanvasRect())],
            displayScale: 1.0,
            isDisplayScaleIdentity: true,
            stickiesVisible: true,
            isLiveApp: false
        )
        let drawingInfos = includeStrokes
            ? strokes.map { DrawingInfo(stroke: $0, includePoints: true) }
            : nil
        return WorkspaceSnapshot(
            canvas: canvas,
            stickies: notes,
            drawingCount: strokes.count,
            drawings: drawingInfos
        )
    }

    public func listStickies(filter: ListStickiesFilter) -> [StickyNote] {
        Self.filterNotes(loadNotes(), filter: filter)
    }

    public static func filterNotes(_ notes: [StickyNote], filter: ListStickiesFilter) -> [StickyNote] {
        notes.filter { note in
            if let color = filter.color, note.color != color { return false }
            if let isDone = filter.isDone, note.isDone != isDone { return false }
            if let isImage = filter.isImage, note.isImageSticky != isImage { return false }
            if let query = filter.query, !query.isEmpty {
                let inTitle = note.title.localizedCaseInsensitiveContains(query)
                let inBody = note.body.localizedCaseInsensitiveContains(query)
                if !inTitle && !inBody { return false }
            }
            return true
        }
    }

    public func getSticky(id: UUID) -> StickyNote? {
        loadNotes().first { $0.id == id }
    }

    public func createSticky(_ params: CreateStickyParams) throws -> StickyNote {
        var notes = loadNotes()
        let canvas = effectiveCanvasRect()
        let frame: StickyFrame
        if let explicit = params.frame {
            let clamped = CanvasTransform.clampedStickySize(explicit.nsRect.size)
            frame = StickyFrame(x: explicit.x, y: explicit.y, width: Double(clamped.width), height: Double(clamped.height))
        } else if let nearID = params.nearID, let ref = notes.first(where: { $0.id == nearID }) {
            frame = StickyFrame(
                x: ref.frame.x + 28,
                y: max(canvas.minY + 16, ref.frame.y - 28),
                width: StickyNote.defaultWidth,
                height: StickyNote.defaultHeight
            )
        } else {
            let offset = Double(notes.count % 8) * 26.0
            let x = max(Double(canvas.minX + 16), Double(canvas.maxX) - StickyNote.defaultWidth - 48.0 - offset)
            let y = max(Double(canvas.minY + 16), Double(canvas.maxY) - StickyNote.defaultHeight - 48.0 - offset)
            frame = StickyFrame(x: x, y: y, width: StickyNote.defaultWidth, height: StickyNote.defaultHeight)
        }

        let note = StickyNote(
            title: params.title,
            body: params.body,
            color: params.color,
            isDone: params.isDone,
            fontSize: params.fontSize ?? StickyNote.defaultFontSize,
            frame: frame
        )
        notes.append(note)
        stickyStore.saveImmediately(notes)
        return note
    }

    public func createPictureSticky(_ params: CreatePictureStickyParams) throws -> StickyNote {
        let sourceURL = URL(fileURLWithPath: (params.imagePath as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw WorkspaceCommandError.notFound("Image file not found: \(sourceURL.path)")
        }
        guard let image = NSImage(contentsOf: sourceURL) else {
            throw WorkspaceCommandError.invalidParameter("File is not a valid image: \(sourceURL.path)")
        }
        let filename = try stickyStore.importImage(from: sourceURL)
        var notes = loadNotes()
        let canvas = effectiveCanvasRect()
        let frame: StickyFrame
        if let explicit = params.frame {
            let clamped = CanvasTransform.clampedStickySize(explicit.nsRect.size)
            frame = StickyFrame(x: explicit.x, y: explicit.y, width: Double(clamped.width), height: Double(clamped.height))
        } else {
            let size = StickyGeometry.initialImageStickySize(imageSize: image.size)
            let offset = CGFloat(notes.count % 8) * 26
            let x = max(canvas.minX + 16, canvas.midX - size.width * 0.5 + offset)
            let y = max(canvas.minY + 16, canvas.midY - size.height * 0.5 - offset)
            frame = StickyFrame(rect: NSRect(x: x, y: y, width: size.width, height: size.height))
        }
        let title = params.title ?? sourceURL.deletingPathExtension().lastPathComponent
        let note = StickyNote(
            title: title,
            body: "",
            color: params.color,
            imageFilename: filename,
            frame: frame
        )
        notes.append(note)
        stickyStore.saveImmediately(notes)
        return note
    }

    public func updateSticky(_ params: UpdateStickyParams) throws -> StickyNote {
        var notes = loadNotes()
        guard let idx = notes.firstIndex(where: { $0.id == params.id }) else {
            throw WorkspaceCommandError.notFound("Sticky not found: \(params.id.uuidString)")
        }
        if let title = params.title { notes[idx].title = title }
        if let body = params.body { notes[idx].body = body }
        if let color = params.color { notes[idx].color = color }
        if let isDone = params.isDone { notes[idx].isDone = isDone }
        if let fontSize = params.fontSize { notes[idx].fontSize = StickyNote.clampedFontSize(fontSize) }
        if params.x != nil || params.y != nil || params.width != nil || params.height != nil {
            let cur = notes[idx].frame
            let size = CanvasTransform.clampedStickySize(NSSize(
                width: CGFloat(params.width ?? cur.width),
                height: CGFloat(params.height ?? cur.height)
            ))
            notes[idx].frame = StickyFrame(
                x: params.x ?? cur.x,
                y: params.y ?? cur.y,
                width: Double(size.width),
                height: Double(size.height)
            )
        }
        notes[idx].updatedAt = Date()
        stickyStore.saveImmediately(notes)
        return notes[idx]
    }

    public func deleteStickies(ids: [UUID]) -> [UUID] {
        var notes = loadNotes()
        let idSet = Set(ids)
        var deleted: [UUID] = []
        for note in notes where idSet.contains(note.id) {
            stickyStore.deleteImage(filename: note.imageFilename)
            deleted.append(note.id)
        }
        notes.removeAll { idSet.contains($0.id) }
        if !deleted.isEmpty {
            stickyStore.saveImmediately(notes)
        }
        return deleted
    }

    public func deleteDoneStickies() -> [UUID] {
        let notes = loadNotes()
        let doneIDs = notes.filter(\.isDone).map(\.id)
        return deleteStickies(ids: doneIDs)
    }

    public func arrangeStickies(_ params: ArrangeParams) throws -> [StickyNote] {
        let notes = loadNotes()
        let canvas = effectiveCanvasRect()
        let updated = try StickyLayoutEngine.arrange(
            notes: notes,
            params: params,
            canvasBounds: canvas,
            clampBounds: nil
        )
        stickyStore.saveImmediately(updated)
        return updated
    }

    public func applyStickiesVisibility(_ visible: Bool) -> Bool {
        // Visibility is a live UI state; when app is closed, acknowledge gracefully.
        return visible
    }

    public func listDrawings(includePoints: Bool) -> [DrawingInfo] {
        drawingStore.load().map { DrawingInfo(stroke: $0, includePoints: includePoints) }
    }

    public func addDrawingStroke(_ params: AddDrawingParams) throws -> DrawingStroke {
        var strokes = drawingStore.load()
        let stroke = DrawingStroke(points: params.points, color: params.color, lineWidth: params.lineWidth)
        strokes.append(stroke)
        drawingStore.saveImmediately(strokes)
        return stroke
    }

    public func deleteDrawings(ids: [UUID]?, clearAll: Bool) -> Int {
        var strokes = drawingStore.load()
        let before = strokes.count
        if clearAll {
            strokes.removeAll()
        } else if let ids {
            let idSet = Set(ids)
            strokes.removeAll { idSet.contains($0.id) }
        }
        let removed = before - strokes.count
        if removed > 0 {
            drawingStore.saveImmediately(strokes)
        }
        return removed
    }
}
