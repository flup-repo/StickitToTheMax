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

        // Fit the entire canonical layout uniformly into the target screen's visible frame.
        let target = fallbackVisibleFrame.insetBy(dx: padding, dy: padding)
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
}
