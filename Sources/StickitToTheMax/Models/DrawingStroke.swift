import AppKit
import Foundation

public struct DrawingPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public init(point: NSPoint) {
        self.x = Double(point.x)
        self.y = Double(point.y)
    }

    public var nsPoint: NSPoint {
        NSPoint(x: x, y: y)
    }
}

public enum PenColor: String, Codable, CaseIterable, Sendable {
    case white
    case yellow
    case blue
    case green
    case pink
    case orange
    case purple
    case black

    public var displayName: String {
        switch self {
        case .white:  return "White"
        case .yellow: return "Yellow"
        case .blue:   return "Blue"
        case .green:  return "Green"
        case .pink:   return "Pink"
        case .orange: return "Orange"
        case .purple: return "Purple"
        case .black:  return "Black"
        }
    }

    public var nsColor: NSColor {
        switch self {
        case .white:  return NSColor(calibratedRed: 0.98, green: 0.98, blue: 0.99, alpha: 0.96)
        case .yellow: return NSColor(calibratedRed: 1.00, green: 0.86, blue: 0.25, alpha: 0.96)
        case .blue:   return NSColor(calibratedRed: 0.36, green: 0.72, blue: 1.00, alpha: 0.96)
        case .green:  return NSColor(calibratedRed: 0.35, green: 0.88, blue: 0.52, alpha: 0.96)
        case .pink:   return NSColor(calibratedRed: 1.00, green: 0.45, blue: 0.64, alpha: 0.96)
        case .orange: return NSColor(calibratedRed: 1.00, green: 0.62, blue: 0.24, alpha: 0.96)
        case .purple: return NSColor(calibratedRed: 0.72, green: 0.56, blue: 1.00, alpha: 0.96)
        case .black:  return NSColor(calibratedRed: 0.12, green: 0.12, blue: 0.14, alpha: 0.96)
        }
    }
}

public struct DrawingStroke: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var points: [DrawingPoint]
    public var color: PenColor
    public var lineWidth: Double

    public static let defaultLineWidth: Double = 4.0
    public static let minLineWidth: Double = 2.0
    public static let maxLineWidth: Double = 24.0

    public init(
        id: UUID = UUID(),
        points: [DrawingPoint],
        color: PenColor = .yellow,
        lineWidth: Double = DrawingStroke.defaultLineWidth
    ) {
        self.id = id
        self.points = points
        self.color = color
        self.lineWidth = Self.clampedLineWidth(lineWidth)
    }

    public static func clampedLineWidth(_ width: Double) -> Double {
        min(max(width, minLineWidth), maxLineWidth)
    }

    /// Hit-tests whether a point (in global AppKit screen coordinates) touches this stroke
    /// within the given eraser radius.
    public func intersects(point: NSPoint, radius: CGFloat) -> Bool {
        guard !points.isEmpty else { return false }
        let hitThreshold = radius + CGFloat(lineWidth) * 0.5
        let thresholdSq = hitThreshold * hitThreshold

        if points.count == 1 {
            let p = points[0].nsPoint
            let dx = point.x - p.x
            let dy = point.y - p.y
            return (dx * dx + dy * dy) <= thresholdSq
        }

        for i in 0..<(points.count - 1) {
            let a = points[i].nsPoint
            let b = points[i + 1].nsPoint
            if Self.distanceSquared(from: point, toSegmentA: a, b: b) <= thresholdSq {
                return true
            }
        }
        return false
    }

    /// Canonical bounding box of this stroke, padded by half its line width.
    public var boundingBox: NSRect? {
        guard let first = points.first else { return nil }
        var minX = CGFloat(first.x)
        var maxX = minX
        var minY = CGFloat(first.y)
        var maxY = minY
        for pt in points.dropFirst() {
            let x = CGFloat(pt.x)
            let y = CGFloat(pt.y)
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
        }
        let pad = CGFloat(lineWidth) * 0.5
        return NSRect(
            x: minX - pad,
            y: minY - pad,
            width: (maxX - minX) + pad * 2,
            height: (maxY - minY) + pad * 2
        )
    }

    /// Returns true if any segment (or single point) of this stroke intersects `rect`
    /// in canonical coordinates (accounting for half the stroke's line width).
    public func intersects(rect: NSRect) -> Bool {
        guard !points.isEmpty else { return false }
        let pad = CGFloat(lineWidth) * 0.5
        let expanded = rect.insetBy(dx: -pad, dy: -pad)

        if points.count == 1 {
            return expanded.contains(points[0].nsPoint)
        }

        if let box = boundingBox, !box.intersects(rect) {
            return false
        }

        for i in 0..<(points.count - 1) {
            let a = points[i].nsPoint
            let b = points[i + 1].nsPoint
            if Self.segmentIntersectsRect(a: a, b: b, rect: expanded) {
                return true
            }
        }
        return false
    }

    /// Returns a copy of this stroke translated by `(dx, dy)` in canonical coordinates.
    public func translated(dx: CGFloat, dy: CGFloat) -> DrawingStroke {
        var copy = self
        copy.points = points.map { pt in
            DrawingPoint(x: pt.x + Double(dx), y: pt.y + Double(dy))
        }
        return copy
    }

    /// Clamps a group translation `(dx, dy)` so the combined bounding box of `strokes`
    /// stays within `bounds` without distorting individual stroke shapes.
    public static func clampedTranslation(
        dx: CGFloat,
        dy: CGFloat,
        for strokes: [DrawingStroke],
        inside bounds: NSRect
    ) -> NSPoint {
        guard bounds.width > 0, bounds.height > 0 else { return NSPoint(x: dx, y: dy) }
        var combined: NSRect?
        for stroke in strokes {
            if let box = stroke.boundingBox {
                combined = combined?.union(box) ?? box
            }
        }
        guard let groupBox = combined else { return NSPoint(x: dx, y: dy) }

        var clampedDX = dx
        if groupBox.width <= bounds.width {
            let minDX = bounds.minX - groupBox.minX
            let maxDX = bounds.maxX - groupBox.maxX
            clampedDX = min(max(dx, minDX), maxDX)
        }

        var clampedDY = dy
        if groupBox.height <= bounds.height {
            let minDY = bounds.minY - groupBox.minY
            let maxDY = bounds.maxY - groupBox.maxY
            clampedDY = min(max(dy, minDY), maxDY)
        }

        return NSPoint(x: clampedDX, y: clampedDY)
    }

    /// Liang-Barsky segment vs axis-aligned rectangle intersection test.
    private static func segmentIntersectsRect(a: NSPoint, b: NSPoint, rect: NSRect) -> Bool {
        if rect.contains(a) || rect.contains(b) {
            return true
        }
        let dx = b.x - a.x
        let dy = b.y - a.y
        var t0: CGFloat = 0.0
        var t1: CGFloat = 1.0

        let checks: [(p: CGFloat, q: CGFloat)] = [
            (-dx, a.x - rect.minX),
            (dx, rect.maxX - a.x),
            (-dy, a.y - rect.minY),
            (dy, rect.maxY - a.y),
        ]

        for check in checks {
            if abs(check.p) < 0.000001 {
                if check.q < 0 {
                    return false
                }
            } else {
                let t = check.q / check.p
                if check.p < 0 {
                    if t > t1 { return false }
                    if t > t0 { t0 = t }
                } else {
                    if t < t0 { return false }
                    if t < t1 { t1 = t }
                }
            }
        }
        return t0 <= t1
    }

    private static func distanceSquared(from p: NSPoint, toSegmentA a: NSPoint, b: NSPoint) -> CGFloat {
        let abX = b.x - a.x
        let abY = b.y - a.y
        let abLenSq = abX * abX + abY * abY
        if abLenSq <= 0.0001 {
            let dx = p.x - a.x
            let dy = p.y - a.y
            return dx * dx + dy * dy
        }
        let t = max(0, min(1, ((p.x - a.x) * abX + (p.y - a.y) * abY) / abLenSq))
        let projX = a.x + t * abX
        let projY = a.y + t * abY
        let dx = p.x - projX
        let dy = p.y - projY
        return dx * dx + dy * dy
    }
}
