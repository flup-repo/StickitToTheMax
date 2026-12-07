import AppKit
import Foundation

/// Pure, deterministic layout engine operating in canonical AppKit coordinates
/// (origin at bottom-left, y increases upward).
public enum StickyLayoutEngine {

    public static func arrange(
        notes: [StickyNote],
        params: ArrangeParams,
        canvasBounds: NSRect,
        clampBounds: NSRect?
    ) throws -> [StickyNote] {
        var result = notes
        let now = Date()

        if params.mode == .custom {
            guard let placements = params.placements, !placements.isEmpty else {
                throw WorkspaceCommandError.invalidParameter("`placements` is required when mode is `custom`.")
            }
            var indexByID: [UUID: Int] = [:]
            for (idx, note) in result.enumerated() {
                indexByID[note.id] = idx
            }
            for placement in placements {
                guard let idx = indexByID[placement.id] else {
                    throw WorkspaceCommandError.notFound("Sticky not found: \(placement.id.uuidString)")
                }
                let existing = result[idx].frame
                let rawSize = NSSize(
                    width: CGFloat(placement.width ?? existing.width),
                    height: CGFloat(placement.height ?? existing.height)
                )
                let clampedSize = CanvasTransform.clampedStickySize(rawSize)
                var rect = NSRect(
                    x: CGFloat(placement.x),
                    y: CGFloat(placement.y),
                    width: clampedSize.width,
                    height: clampedSize.height
                )
                if let clampBounds {
                    rect = CanvasTransform.clampRect(rect, inside: clampBounds)
                }
                result[idx].frame = StickyFrame(rect: rect)
                result[idx].updatedAt = now
            }
            return result
        }

        // Select target notes (preserving input order if ids specified)
        let targetIndices: [Int]
        if let ids = params.ids, !ids.isEmpty {
            var indexByID: [UUID: Int] = [:]
            for (idx, note) in result.enumerated() {
                indexByID[note.id] = idx
            }
            var found: [Int] = []
            for id in ids {
                guard let idx = indexByID[id] else {
                    throw WorkspaceCommandError.notFound("Sticky not found: \(id.uuidString)")
                }
                found.append(idx)
            }
            targetIndices = found
        } else {
            targetIndices = Array(result.indices)
        }

        guard !targetIndices.isEmpty else {
            return result
        }

        let orderedIndices = sortIndices(targetIndices, in: result, by: params.sortBy)
        let area = (params.area?.nsRect ?? canvasBounds)
        let padding = CGFloat(max(0, params.padding))
        let spacing = CGFloat(max(0, params.spacing))
        let inner = area.insetBy(dx: padding, dy: padding)
        let effectiveArea = (inner.width > 100 && inner.height > 100) ? inner : area

        let newFrames: [Int: NSRect]
        switch params.mode {
        case .grid:
            newFrames = layoutGrid(
                indices: orderedIndices,
                notes: result,
                area: effectiveArea,
                columns: params.columns,
                spacing: spacing
            )
        case .columnsByColor:
            newFrames = layoutColumnsByColor(
                indices: orderedIndices,
                notes: result,
                area: effectiveArea,
                spacing: spacing
            )
        case .row:
            newFrames = layoutRow(
                indices: orderedIndices,
                notes: result,
                area: effectiveArea,
                spacing: spacing
            )
        case .column:
            newFrames = layoutColumn(
                indices: orderedIndices,
                notes: result,
                area: effectiveArea,
                spacing: spacing
            )
        case .cascade:
            newFrames = layoutCascade(
                indices: orderedIndices,
                notes: result,
                area: effectiveArea,
                step: max(24, spacing)
            )
        case .custom:
            newFrames = [:]
        }

        for (idx, rawRect) in newFrames {
            let clampedSize = CanvasTransform.clampedStickySize(rawRect.size)
            var rect = NSRect(
                x: round(rawRect.origin.x),
                y: round(rawRect.origin.y),
                width: round(clampedSize.width),
                height: round(clampedSize.height)
            )
            if let clampBounds {
                rect = CanvasTransform.clampRect(rect, inside: clampBounds)
            }
            result[idx].frame = StickyFrame(rect: rect)
            result[idx].updatedAt = now
        }

        return result
    }

    // MARK: - Sorting

    private static func sortIndices(_ indices: [Int], in notes: [StickyNote], by sortBy: ArrangeSortBy?) -> [Int] {
        guard let sortBy else { return indices }
        let colorOrder = Dictionary(uniqueKeysWithValues: StickyColor.allCases.enumerated().map { ($1, $0) })
        return indices.sorted { lhs, rhs in
            let a = notes[lhs]
            let b = notes[rhs]
            switch sortBy {
            case .color:
                let ca = colorOrder[a.color] ?? 0
                let cb = colorOrder[b.color] ?? 0
                if ca != cb { return ca < cb }
                return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            case .title:
                let cmp = a.title.localizedCaseInsensitiveCompare(b.title)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return a.createdAt < b.createdAt
            case .createdAt:
                return a.createdAt < b.createdAt
            case .updatedAt:
                return a.updatedAt > b.updatedAt
            case .isDone:
                if a.isDone != b.isDone { return !a.isDone && b.isDone }
                return a.createdAt < b.createdAt
            }
        }
    }

    // MARK: - Layout Algorithms (Top-to-Bottom in AppKit Y-Up Coordinates)

    private static func layoutGrid(
        indices: [Int],
        notes: [StickyNote],
        area: NSRect,
        columns: Int?,
        spacing: CGFloat
    ) -> [Int: NSRect] {
        let maxW = indices.map { CGFloat(notes[$0].frame.width) }.max() ?? CGFloat(StickyNote.defaultWidth)
        let autoCols = max(1, Int(floor((area.width + spacing) / (maxW + spacing))))
        let colCount = max(1, columns ?? min(autoCols, max(1, indices.count)))

        var placements: [Int: NSRect] = [:]
        var cursorY = area.maxY
        var rowStart = 0

        while rowStart < indices.count {
            let rowEnd = min(rowStart + colCount, indices.count)
            let rowSlice = indices[rowStart..<rowEnd]
            let rowHeight = rowSlice.map { CGFloat(notes[$0].frame.height) }.max() ?? CGFloat(StickyNote.defaultHeight)

            var cursorX = area.minX
            for idx in rowSlice {
                let w = CGFloat(notes[idx].frame.width)
                let h = CGFloat(notes[idx].frame.height)
                let y = cursorY - h
                placements[idx] = NSRect(x: cursorX, y: y, width: w, height: h)
                cursorX += w + spacing
            }

            cursorY -= (rowHeight + spacing)
            rowStart = rowEnd
        }

        return placements
    }

    private static func layoutColumnsByColor(
        indices: [Int],
        notes: [StickyNote],
        area: NSRect,
        spacing: CGFloat
    ) -> [Int: NSRect] {
        var groups: [StickyColor: [Int]] = [:]
        for idx in indices {
            groups[notes[idx].color, default: []].append(idx)
        }

        var placements: [Int: NSRect] = [:]
        var cursorX = area.minX

        for color in StickyColor.allCases {
            guard let colIndices = groups[color], !colIndices.isEmpty else { continue }
            let colWidth = colIndices.map { CGFloat(notes[$0].frame.width) }.max() ?? CGFloat(StickyNote.defaultWidth)
            var cursorY = area.maxY

            for idx in colIndices {
                let w = CGFloat(notes[idx].frame.width)
                let h = CGFloat(notes[idx].frame.height)
                let y = cursorY - h
                placements[idx] = NSRect(x: cursorX, y: y, width: w, height: h)
                cursorY -= (h + spacing)
            }

            cursorX += colWidth + spacing
        }

        return placements
    }

    private static func layoutRow(
        indices: [Int],
        notes: [StickyNote],
        area: NSRect,
        spacing: CGFloat
    ) -> [Int: NSRect] {
        var placements: [Int: NSRect] = [:]
        var cursorX = area.minX
        let topY = area.maxY

        for idx in indices {
            let w = CGFloat(notes[idx].frame.width)
            let h = CGFloat(notes[idx].frame.height)
            placements[idx] = NSRect(x: cursorX, y: topY - h, width: w, height: h)
            cursorX += w + spacing
        }

        return placements
    }

    private static func layoutColumn(
        indices: [Int],
        notes: [StickyNote],
        area: NSRect,
        spacing: CGFloat
    ) -> [Int: NSRect] {
        var placements: [Int: NSRect] = [:]
        var cursorY = area.maxY
        let leftX = area.minX

        for idx in indices {
            let w = CGFloat(notes[idx].frame.width)
            let h = CGFloat(notes[idx].frame.height)
            placements[idx] = NSRect(x: leftX, y: cursorY - h, width: w, height: h)
            cursorY -= (h + spacing)
        }

        return placements
    }

    private static func layoutCascade(
        indices: [Int],
        notes: [StickyNote],
        area: NSRect,
        step: CGFloat
    ) -> [Int: NSRect] {
        var placements: [Int: NSRect] = [:]
        for (offsetIndex, idx) in indices.enumerated() {
            let w = CGFloat(notes[idx].frame.width)
            let h = CGFloat(notes[idx].frame.height)
            let shift = CGFloat(offsetIndex) * step
            let x = area.minX + shift
            let y = area.maxY - h - shift
            placements[idx] = NSRect(x: x, y: y, width: w, height: h)
        }
        return placements
    }
}
