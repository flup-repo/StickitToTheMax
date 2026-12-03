import AppKit
import Foundation

/// Uniform, aspect-preserving affine transform that maps canonical wallpaper coordinates
/// (stickies + drawing strokes together) onto the currently active screen layout whenever
/// displays are connected, disconnected, or resized.
public struct CanvasTransform: Equatable, Sendable {
    public let scale: CGFloat
    public let offsetX: CGFloat
    public let offsetY: CGFloat

    public static let identity = CanvasTransform(scale: 1.0, offsetX: 0.0, offsetY: 0.0)

    public init(scale: CGFloat, offsetX: CGFloat, offsetY: CGFloat) {
        self.scale = max(scale, 0.1)
        self.offsetX = offsetX
        self.offsetY = offsetY
    }

    public var isIdentity: Bool {
        abs(scale - 1.0) < 0.0001 && abs(offsetX) < 0.5 && abs(offsetY) < 0.5
    }

    // MARK: - Forward (Canonical -> Display)

    public func apply(to point: NSPoint) -> NSPoint {
        NSPoint(
            x: point.x * scale + offsetX,
            y: point.y * scale + offsetY
        )
    }

    public func apply(to rect: NSRect) -> NSRect {
        if isIdentity {
            return NSRect(
                x: round(rect.origin.x),
                y: round(rect.origin.y),
                width: round(rect.width),
                height: round(rect.height)
            )
        }
        let minDisplayW = max(120, StickyNote.minSize.width * scale)
        let minDisplayH = max(90, StickyNote.minSize.height * scale)
        let width = max(minDisplayW, rect.width * scale)
        let height = max(minDisplayH, rect.height * scale)
        let center = apply(to: NSPoint(x: rect.midX, y: rect.midY))
        return NSRect(
            x: round(center.x - width * 0.5),
            y: round(center.y - height * 0.5),
            width: round(width),
            height: round(height)
        )
    }

    public func applyLineWidth(_ width: Double) -> CGFloat {
        max(1.0, CGFloat(width) * scale)
    }

    // MARK: - Inverse (Display -> Canonical)

    public func invert(_ point: NSPoint) -> NSPoint {
        NSPoint(
            x: (point.x - offsetX) / scale,
            y: (point.y - offsetY) / scale
        )
    }

    public func invert(_ rect: NSRect) -> NSRect {
        let width = rect.width / scale
        let height = rect.height / scale
        let center = invert(NSPoint(x: rect.midX, y: rect.midY))
        return NSRect(
            x: center.x - width * 0.5,
            y: center.y - height * 0.5,
            width: width,
            height: height
        )
    }

    // MARK: - Layout Fitting

    /// Computes the combined canonical bounding box of all stickies and drawing strokes.
    public static func contentBounds(notes: [StickyNote], strokes: [DrawingStroke]) -> NSRect? {
        var bounds: NSRect?

        for note in notes {
            let rect = note.frame.nsRect
            bounds = bounds?.union(rect) ?? rect
        }

        for stroke in strokes {
            let pad = CGFloat(stroke.lineWidth) * 0.5
            for pt in stroke.points {
                let r = NSRect(x: CGFloat(pt.x) - pad, y: CGFloat(pt.y) - pad, width: pad * 2, height: pad * 2)
                bounds = bounds?.union(r) ?? r
            }
        }

        return bounds
    }

    /// Computes a display transform that keeps every sticky and stroke visible and in exact
    /// relative alignment across monitor switches. Returns `.identity` when everything already
    /// fits comfortably on the currently connected screens.
    public static func fit(
        notes: [StickyNote],
        strokes: [DrawingStroke],
        screenFrames: [NSRect]? = nil,
        visibleScreenFrames: [NSRect],
        fallbackVisibleFrame: NSRect,
        padding: CGFloat = 16
    ) -> CanvasTransform {
        let activeScreens = (screenFrames?.isEmpty == false) ? screenFrames! : visibleScreenFrames
        guard !activeScreens.isEmpty else { return .identity }
        guard let content = contentBounds(notes: notes, strokes: strokes),
              content.width > 1, content.height > 1 else {
            return .identity
        }

        // Check visibility against the full connected screen bounds (with a small edge tolerance)
        // so stickies or strokes positioned near the menu bar, Dock, or spanning two adjacent
        // monitors keep exact 1:1 canonical coordinates instead of spuriously re-centering.
        let expandedScreens = activeScreens.map { $0.insetBy(dx: -16, dy: -16) }
        let allNotesVisible = notes.allSatisfy { note in
            let rect = note.frame.nsRect
            let corners = [
                NSPoint(x: rect.minX, y: rect.minY),
                NSPoint(x: rect.maxX, y: rect.minY),
                NSPoint(x: rect.minX, y: rect.maxY),
                NSPoint(x: rect.maxX, y: rect.maxY),
            ]
            return corners.allSatisfy { corner in
                expandedScreens.contains { $0.contains(corner) }
            }
        }
        let allStrokesVisible = strokes.allSatisfy { stroke in
            stroke.points.allSatisfy { pt in
                let p = pt.nsPoint
                return expandedScreens.contains { $0.contains(p) }
            }
        }
        if allNotesVisible && allStrokesVisible {
            return .identity
        }

        // Pick the connected screen that best accommodates the canonical content (maximizing
        // scale so a larger secondary monitor is preferred over crushing onto a smaller primary).
        let candidateFrames = visibleScreenFrames.isEmpty ? [fallbackVisibleFrame] : visibleScreenFrames
        let bestVisibleFrame = selectBestTargetFrame(
            content: content,
            candidates: candidateFrames,
            preferred: fallbackVisibleFrame,
            padding: padding
        )

        // Fit the entire canonical layout uniformly into the target screen's visible frame.
        let target = bestVisibleFrame.insetBy(dx: padding, dy: padding)
        guard target.width > 100, target.height > 100 else { return .identity }

        let scaleX = target.width / content.width
        let scaleY = target.height / content.height
        let scale = min(1.0, min(scaleX, scaleY))

        let offsetX: CGFloat
        let offsetY: CGFloat
        if scale >= 0.9999 {
            // Content fits at 1:1 without shrinking — nudge only the out-of-bounds axis
            // by the minimum delta needed, preserving the user's placement on the other axis.
            if content.minX < target.minX {
                offsetX = target.minX - content.minX
            } else if content.maxX > target.maxX {
                offsetX = target.maxX - content.maxX
            } else {
                offsetX = 0
            }

            if content.minY < target.minY {
                offsetY = target.minY - content.minY
            } else if content.maxY > target.maxY {
                offsetY = target.maxY - content.maxY
            } else {
                offsetY = 0
            }
        } else {
            offsetX = target.midX - content.midX * scale
            offsetY = target.midY - content.midY * scale
        }

        return CanvasTransform(scale: scale, offsetX: offsetX, offsetY: offsetY)
    }

    private static func selectBestTargetFrame(
        content: NSRect,
        candidates: [NSRect],
        preferred: NSRect,
        padding: CGFloat
    ) -> NSRect {
        var bestFrame = preferred
        var bestScale: CGFloat = -1
        var bestIsPreferred = false
        var bestArea: CGFloat = -1

        for frame in candidates {
            let target = frame.insetBy(dx: padding, dy: padding)
            guard target.width > 100, target.height > 100 else { continue }
            let scale = min(1.0, min(target.width / content.width, target.height / content.height))
            let isPreferred = frame == preferred
            let area = frame.width * frame.height

            let isBetterScale = scale > bestScale + 0.0001
            let isTie = abs(scale - bestScale) <= 0.0001
            if isBetterScale
                || (isTie && isPreferred && !bestIsPreferred)
                || (isTie && isPreferred == bestIsPreferred && area > bestArea) {
                bestFrame = frame
                bestScale = scale
                bestIsPreferred = isPreferred
                bestArea = area
            }
        }

        return bestFrame
    }

    // MARK: - Canonical Bounds & Sanitization

    public static func clampPoint(_ point: NSPoint, inside bounds: NSRect) -> NSPoint {
        guard bounds.width > 0, bounds.height > 0 else { return point }
        return NSPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX),
            y: min(max(point.y, bounds.minY), bounds.maxY)
        )
    }

    public static func clampRect(_ rect: NSRect, inside bounds: NSRect) -> NSRect {
        guard bounds.width > 0, bounds.height > 0 else { return rect }
        let width = min(rect.width, bounds.width)
        let height = min(rect.height, bounds.height)
        let x = min(max(rect.origin.x, bounds.minX), bounds.maxX - width)
        let y = min(max(rect.origin.y, bounds.minY), bounds.maxY - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    public static func clampedStickySize(_ size: NSSize) -> NSSize {
        NSSize(
            width: min(max(size.width, StickyNote.minSize.width), StickyNote.maxSize.width),
            height: min(max(size.height, StickyNote.minSize.height), StickyNote.maxSize.height)
        )
    }

    /// Returns true if any persisted sticky exceeds `StickyNote.maxSize`, which can only happen
    /// from legacy un-clamped display-to-canonical inversion drift.
    public static func hasCorruptedOversizedNotes(_ notes: [StickyNote]) -> Bool {
        notes.contains { note in
            note.frame.width > Double(StickyNote.maxSize.width) + 1.0
                || note.frame.height > Double(StickyNote.maxSize.height) + 1.0
        }
    }

    /// Bakes a display transform into canonical note frames and drawing strokes so the current
    /// visible layout becomes exact 1:1 canonical coordinates.
    public static func bake(
        transform: CanvasTransform,
        notes: [StickyNote],
        strokes: [DrawingStroke]
    ) -> (notes: [StickyNote], strokes: [DrawingStroke]) {
        guard !transform.isIdentity else { return (notes, strokes) }
        let now = Date()
        let bakedNotes: [StickyNote] = notes.map { note in
            var copy = note
            let displayRect = transform.apply(to: note.frame.nsRect)
            let clampedSize = clampedStickySize(displayRect.size)
            let rect = NSRect(
                x: round(displayRect.midX - clampedSize.width * 0.5),
                y: round(displayRect.midY - clampedSize.height * 0.5),
                width: round(clampedSize.width),
                height: round(clampedSize.height)
            )
            copy.frame = StickyFrame(rect: rect)
            copy.updatedAt = now
            return copy
        }
        let bakedStrokes: [DrawingStroke] = strokes.map { stroke in
            var copy = stroke
            copy.points = stroke.points.map { pt in
                DrawingPoint(point: transform.apply(to: pt.nsPoint))
            }
            copy.lineWidth = DrawingStroke.clampedLineWidth(Double(transform.applyLineWidth(stroke.lineWidth)))
            return copy
        }
        return (bakedNotes, bakedStrokes)
    }
}
