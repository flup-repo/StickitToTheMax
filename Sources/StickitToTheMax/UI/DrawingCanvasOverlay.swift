import AppKit

enum DrawingTool: Equatable {
    case select
    case pen
    case eraser
}

protocol DrawingCanvasOverlayDelegate: AnyObject {
    func drawingCanvasDidUpdateStrokes(_ strokes: [DrawingStroke])
    func drawingCanvasDidRequestExit()
    func drawingCanvasDidChangeLineWidth(_ width: Double)
    func drawingCanvasDidChangeTool(_ tool: DrawingTool)
    func drawingCanvasDidChangeSelection(_ selectedIDs: Set<UUID>)
}

/// Transparent full-desktop canvas pinned to the wallpaper layer that renders persistent freehand strokes
/// and captures pointer input only while Drawing Mode is active.
final class DrawingCanvasOverlay {
    weak var delegate: DrawingCanvasOverlayDelegate?

    private let window: DrawingCanvasWindow
    private let canvasView: DrawingCanvasView

    private(set) var strokes: [DrawingStroke] = []
    private(set) var selectedStrokeIDs: Set<UUID> = []
    private var undoStack: [[DrawingStroke]] = []
    private let maxUndoSteps = 30

    private var moveStartStrokes: [DrawingStroke]?
    private var didPushMoveUndo = false

    var isDrawingMode: Bool = false {
        didSet {
            guard isDrawingMode != oldValue else { return }
            if !isDrawingMode {
                clearSelection()
            }
            updateWindowInteractivity()
        }
    }

    var tool: DrawingTool = .pen {
        didSet {
            if tool != .select, !selectedStrokeIDs.isEmpty {
                clearSelection()
            }
            canvasView.tool = tool
            canvasView.window?.invalidateCursorRects(for: canvasView)
        }
    }

    var penColor: PenColor = .yellow {
        didSet {
            canvasView.penColor = penColor
            canvasView.window?.invalidateCursorRects(for: canvasView)
        }
    }

    var lineWidth: Double = DrawingStroke.defaultLineWidth {
        didSet {
            let clamped = DrawingStroke.clampedLineWidth(lineWidth)
            if clamped != lineWidth { lineWidth = clamped }
            canvasView.lineWidth = clamped
            canvasView.window?.invalidateCursorRects(for: canvasView)
        }
    }

    var canUndo: Bool {
        !undoStack.isEmpty
    }

    var displayTransform: CanvasTransform = .identity {
        didSet {
            guard displayTransform != oldValue else { return }
            canvasView.displayTransform = displayTransform
        }
    }

    var canonicalClampBounds: NSRect? {
        didSet {
            canvasView.canonicalClampBounds = canonicalClampBounds
        }
    }

    init() {
        let unionFrame = Self.allScreensUnionFrame()
        window = DrawingCanvasWindow(contentRect: unionFrame)
        canvasView = DrawingCanvasView(frame: NSRect(origin: .zero, size: unionFrame.size))
        window.contentView = canvasView

        canvasView.onFinishStroke = { [weak self] stroke in
            self?.appendStroke(stroke)
        }
        canvasView.onEraseAtPoint = { [weak self] screenPoint, radius, isStartOfGesture in
            self?.eraseStrokes(at: screenPoint, radius: radius, recordUndo: isStartOfGesture) ?? false
        }
        canvasView.onFinishEraseGesture = { [weak self] didErase in
            guard let self, didErase else { return }
            self.delegate?.drawingCanvasDidUpdateStrokes(self.strokes)
        }
        canvasView.onSelectionChanged = { [weak self] newSelection in
            self?.applySelection(newSelection)
        }
        canvasView.onBeginMoveSelected = { [weak self] in
            self?.beginMoveSelected()
        }
        canvasView.onDragMoveSelected = { [weak self] dx, dy in
            self?.dragMoveSelected(screenDeltaX: dx, screenDeltaY: dy)
        }
        canvasView.onEndMoveSelected = { [weak self] didMove in
            self?.endMoveSelected(didMove: didMove)
        }

        window.onEscapeKey = { [weak self] in
            guard let self else { return }
            if !self.selectedStrokeIDs.isEmpty {
                self.clearSelection()
            } else {
                self.delegate?.drawingCanvasDidRequestExit()
            }
        }
        window.onUndoKey = { [weak self] in
            self?.undo()
        }
        window.onDeleteKey = { [weak self] in
            self?.deleteSelectedStrokes()
        }
        window.onSelectAllKey = { [weak self] in
            self?.selectAllStrokes()
        }
        window.onNudgeKey = { [weak self] dx, dy in
            self?.nudgeSelectedStrokes(screenDeltaX: dx, screenDeltaY: dy)
        }
        window.onDecreaseSizeKey = { [weak self] in
            guard let self else { return }
            self.lineWidth = DrawingStroke.clampedLineWidth(self.lineWidth - 2)
            self.delegate?.drawingCanvasDidChangeLineWidth(self.lineWidth)
        }
        window.onIncreaseSizeKey = { [weak self] in
            guard let self else { return }
            self.lineWidth = DrawingStroke.clampedLineWidth(self.lineWidth + 2)
            self.delegate?.drawingCanvasDidChangeLineWidth(self.lineWidth)
        }
        window.onSelectToolKey = { [weak self] newTool in
            guard let self else { return }
            self.tool = newTool
            self.delegate?.drawingCanvasDidChangeTool(newTool)
        }
    }

    func setStrokes(_ newStrokes: [DrawingStroke]) {
        strokes = newStrokes
        canvasView.strokes = strokes
        pruneSelectionToExistingStrokes()
        syncVisibility(visible: true)
    }

    func syncFrameToScreens() {
        let unionFrame = Self.allScreensUnionFrame()
        guard !unionFrame.isEmpty else { return }
        window.level = NSWindow.Level(rawValue: StickyWindow.wallpaperLevel.rawValue + 1)
        if window.frame != unionFrame {
            window.setFrame(unionFrame, display: true)
        }
        let targetSize = window.frame.size
        if canvasView.frame.size != targetSize || canvasView.frame.origin != .zero {
            canvasView.frame = NSRect(origin: .zero, size: targetSize)
        }
        canvasView.needsDisplay = true
    }

    func setVisible(_ visible: Bool) {
        if !visible && isDrawingMode {
            isDrawingMode = false
        }
        syncVisibility(visible: visible)
    }

    func clearSelection() {
        applySelection([])
    }

    func selectAllStrokes() {
        guard !strokes.isEmpty else { return }
        if tool != .select {
            tool = .select
            delegate?.drawingCanvasDidChangeTool(.select)
        }
        applySelection(Set(strokes.map(\.id)))
    }

    func deleteSelectedStrokes() {
        guard !selectedStrokeIDs.isEmpty else { return }
        pushUndoSnapshot()
        let toRemove = selectedStrokeIDs
        strokes.removeAll { toRemove.contains($0.id) }
        canvasView.strokes = strokes
        applySelection([])
        delegate?.drawingCanvasDidUpdateStrokes(strokes)
    }

    func recolorSelectedStrokes(to color: PenColor) {
        guard !selectedStrokeIDs.isEmpty else { return }
        let needsChange = strokes.contains { selectedStrokeIDs.contains($0.id) && $0.color != color }
        guard needsChange else { return }
        pushUndoSnapshot()
        for i in strokes.indices where selectedStrokeIDs.contains(strokes[i].id) {
            strokes[i].color = color
        }
        canvasView.strokes = strokes
        delegate?.drawingCanvasDidUpdateStrokes(strokes)
    }

    func nudgeSelectedStrokes(screenDeltaX: CGFloat, screenDeltaY: CGFloat) {
        guard !selectedStrokeIDs.isEmpty else { return }
        let scale = max(displayTransform.scale, 0.1)
        var delta = NSPoint(x: screenDeltaX / scale, y: screenDeltaY / scale)
        let movingStrokes = strokes.filter { selectedStrokeIDs.contains($0.id) }
        if !displayTransform.isIdentity, let bounds = canonicalClampBounds {
            delta = DrawingStroke.clampedTranslation(dx: delta.x, dy: delta.y, for: movingStrokes, inside: bounds)
        }
        guard abs(delta.x) > 0.0001 || abs(delta.y) > 0.0001 else { return }

        pushUndoSnapshot()
        for i in strokes.indices where selectedStrokeIDs.contains(strokes[i].id) {
            strokes[i] = strokes[i].translated(dx: delta.x, dy: delta.y)
        }
        canvasView.strokes = strokes
        delegate?.drawingCanvasDidUpdateStrokes(strokes)
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        strokes = previous
        canvasView.strokes = strokes
        pruneSelectionToExistingStrokes()
        delegate?.drawingCanvasDidUpdateStrokes(strokes)
    }

    func clearAll() {
        guard !strokes.isEmpty else { return }
        pushUndoSnapshot()
        strokes = []
        canvasView.strokes = []
        applySelection([])
        delegate?.drawingCanvasDidUpdateStrokes(strokes)
    }

    // MARK: - Private

    private func applySelection(_ newSelection: Set<UUID>) {
        guard newSelection != selectedStrokeIDs else { return }
        selectedStrokeIDs = newSelection
        canvasView.selectedStrokeIDs = newSelection
        delegate?.drawingCanvasDidChangeSelection(newSelection)
    }

    private func pruneSelectionToExistingStrokes() {
        guard !selectedStrokeIDs.isEmpty else { return }
        let validIDs = Set(strokes.map(\.id))
        let pruned = selectedStrokeIDs.intersection(validIDs)
        if pruned != selectedStrokeIDs {
            applySelection(pruned)
        }
    }

    private func beginMoveSelected() {
        moveStartStrokes = strokes
        didPushMoveUndo = false
    }

    private func dragMoveSelected(screenDeltaX: CGFloat, screenDeltaY: CGFloat) {
        guard let baseStrokes = moveStartStrokes, !selectedStrokeIDs.isEmpty else { return }
        let scale = max(displayTransform.scale, 0.1)
        var delta = NSPoint(x: screenDeltaX / scale, y: screenDeltaY / scale)
        let movingBase = baseStrokes.filter { selectedStrokeIDs.contains($0.id) }
        if !displayTransform.isIdentity, let bounds = canonicalClampBounds {
            delta = DrawingStroke.clampedTranslation(dx: delta.x, dy: delta.y, for: movingBase, inside: bounds)
        }
        if !didPushMoveUndo {
            undoStack.append(baseStrokes)
            if undoStack.count > maxUndoSteps {
                undoStack.removeFirst(undoStack.count - maxUndoSteps)
            }
            didPushMoveUndo = true
        }
        strokes = baseStrokes.map { stroke in
            selectedStrokeIDs.contains(stroke.id)
                ? stroke.translated(dx: delta.x, dy: delta.y)
                : stroke
        }
        canvasView.strokes = strokes
    }

    private func endMoveSelected(didMove: Bool) {
        let shouldCommit = didMove && didPushMoveUndo
        moveStartStrokes = nil
        didPushMoveUndo = false
        if shouldCommit {
            delegate?.drawingCanvasDidUpdateStrokes(strokes)
        }
    }

    private func appendStroke(_ stroke: DrawingStroke) {
        pushUndoSnapshot()
        strokes.append(stroke)
        canvasView.strokes = strokes
        delegate?.drawingCanvasDidUpdateStrokes(strokes)
    }

    private var didSnapshotCurrentEraseGesture = false

    private func eraseStrokes(at screenPoint: NSPoint, radius: CGFloat, recordUndo: Bool) -> Bool {
        if recordUndo {
            didSnapshotCurrentEraseGesture = false
        }
        let canonicalPoint = displayTransform.invert(screenPoint)
        let canonicalRadius = radius / displayTransform.scale
        let matchingIndices = strokes.indices.filter {
            strokes[$0].intersects(point: canonicalPoint, radius: canonicalRadius)
        }
        guard !matchingIndices.isEmpty else { return false }

        if !didSnapshotCurrentEraseGesture {
            pushUndoSnapshot()
            didSnapshotCurrentEraseGesture = true
        }
        let toRemove = Set(matchingIndices)
        strokes = strokes.enumerated().compactMap { toRemove.contains($0.offset) ? nil : $0.element }
        canvasView.strokes = strokes
        return true
    }

    private func pushUndoSnapshot() {
        undoStack.append(strokes)
        if undoStack.count > maxUndoSteps {
            undoStack.removeFirst(undoStack.count - maxUndoSteps)
        }
    }

    private func updateWindowInteractivity() {
        syncFrameToScreens()
        window.ignoresMouseEvents = !isDrawingMode
        canvasView.isDrawingMode = isDrawingMode
        if isDrawingMode {
            window.level = NSWindow.Level(rawValue: StickyWindow.wallpaperLevel.rawValue + 1)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.invalidateCursorRects(for: canvasView)
        } else {
            window.level = NSWindow.Level(rawValue: StickyWindow.wallpaperLevel.rawValue + 1)
            if strokes.isEmpty {
                window.orderOut(nil)
            } else {
                window.orderFront(nil)
            }
        }
    }

    private func syncVisibility(visible: Bool) {
        syncFrameToScreens()
        if !visible {
            window.orderOut(nil)
            return
        }
        if isDrawingMode || !strokes.isEmpty {
            window.orderFront(nil)
        } else {
            window.orderOut(nil)
        }
    }

    private static func allScreensUnionFrame() -> NSRect {
        let union = NSScreen.screens.reduce(NSRect.zero) { partial, screen in
            partial.isEmpty ? screen.frame : partial.union(screen.frame)
        }
        return union.isEmpty ? NSRect(x: 0, y: 0, width: 1440, height: 900) : union
    }
}

// MARK: - Window

private final class DrawingCanvasWindow: NSWindow {
    var onEscapeKey: (() -> Void)?
    var onUndoKey: (() -> Void)?
    var onDeleteKey: (() -> Void)?
    var onSelectAllKey: (() -> Void)?
    var onNudgeKey: ((CGFloat, CGFloat) -> Void)?
    var onDecreaseSizeKey: (() -> Void)?
    var onIncreaseSizeKey: (() -> Void)?
    var onSelectToolKey: ((DrawingTool) -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        level = NSWindow.Level(rawValue: StickyWindow.wallpaperLevel.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onEscapeKey?()
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 { // Backspace / Forward Delete
            onDeleteKey?()
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Arrow keys to nudge selected strokes
        let nudgeStep: CGFloat = flags.contains(.shift) ? 10.0 : 1.0
        switch event.keyCode {
        case 123: // Left
            onNudgeKey?(-nudgeStep, 0)
            return
        case 124: // Right
            onNudgeKey?(nudgeStep, 0)
            return
        case 125: // Down
            onNudgeKey?(0, -nudgeStep)
            return
        case 126: // Up
            onNudgeKey?(0, nudgeStep)
            return
        default:
            break
        }

        if flags.contains(.command) {
            if chars == "z" {
                onUndoKey?()
                return
            }
            if chars == "a" {
                onSelectAllKey?()
                return
            }
        }
        if flags.isEmpty {
            if chars == "[" {
                onDecreaseSizeKey?()
                return
            }
            if chars == "]" {
                onIncreaseSizeKey?()
                return
            }
            if chars == "v" || chars == "s" {
                onSelectToolKey?(.select)
                return
            }
            if chars == "e" {
                onSelectToolKey?(.eraser)
                return
            }
            if chars == "p" {
                onSelectToolKey?(.pen)
                return
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags.contains(.command) {
            if chars == "z" {
                onUndoKey?()
                return true
            }
            if chars == "a" {
                onSelectAllKey?()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - Canvas View

private final class DrawingCanvasView: NSView {
    var strokes: [DrawingStroke] = [] {
        didSet { needsDisplay = true }
    }
    var selectedStrokeIDs: Set<UUID> = [] {
        didSet { needsDisplay = true }
    }
    var displayTransform: CanvasTransform = .identity {
        didSet { needsDisplay = true }
    }
    var canonicalClampBounds: NSRect?
    var isDrawingMode: Bool = false {
        didSet {
            if !isDrawingMode {
                hoveredStrokeID = nil
                marqueeAnchor = nil
                marqueeScreenRect = nil
                isDraggingSelection = false
            }
            needsDisplay = true
        }
    }
    var tool: DrawingTool = .pen {
        didSet {
            if tool != .select {
                hoveredStrokeID = nil
                marqueeAnchor = nil
                marqueeScreenRect = nil
                isDraggingSelection = false
            }
            needsDisplay = true
        }
    }
    var penColor: PenColor = .yellow
    var lineWidth: Double = DrawingStroke.defaultLineWidth

    var onFinishStroke: ((DrawingStroke) -> Void)?
    var onEraseAtPoint: ((NSPoint, CGFloat, Bool) -> Bool)?
    var onFinishEraseGesture: ((Bool) -> Void)?
    var onSelectionChanged: ((Set<UUID>) -> Void)?
    var onBeginMoveSelected: (() -> Void)?
    var onDragMoveSelected: ((CGFloat, CGFloat) -> Void)?
    var onEndMoveSelected: ((Bool) -> Void)?

    private var activeStroke: DrawingStroke?
    private var eraserCursorPoint: NSPoint?
    private var didEraseInCurrentGesture = false

    // Select tool state
    private var hoveredStrokeID: UUID?
    private var marqueeAnchor: NSPoint?
    private var marqueeBaseSelection: Set<UUID> = []
    private var marqueeScreenRect: NSRect?
    private var dragMoveAnchor: NSPoint?
    private var isDraggingSelection = false
    private var didMoveSelectionBeyondThreshold = false
    private var pendingSingleSelectOnMouseUpID: UUID?
    private var hoverTrackingArea: NSTrackingArea?

    private var eraserRadius: CGFloat {
        max(12, CGFloat(lineWidth) * 1.4)
    }

    private let selectHitScreenRadius: CGFloat = 8.0

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func resetCursorRects() {
        guard isDrawingMode else { return }
        let cursor = makeToolCursor()
        addCursorRect(bounds, cursor: cursor)
    }

    override func mouseMoved(with event: NSEvent) {
        guard isDrawingMode, tool == .select else { return }
        updateHoverState(at: NSEvent.mouseLocation)
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredStrokeID != nil {
            hoveredStrokeID = nil
            needsDisplay = true
        }
    }

    private func updateHoverState(at screenPoint: NSPoint) {
        let hitID = hitTestStroke(at: screenPoint, preferSelected: true)
        if hitID != hoveredStrokeID {
            hoveredStrokeID = hitID
            needsDisplay = true
        }
        if !isDraggingSelection {
            (hitID != nil ? NSCursor.openHand : NSCursor.arrow).set()
        }
    }

    private func hitTestStroke(at screenPoint: NSPoint, preferSelected: Bool) -> UUID? {
        let canonicalPoint = displayTransform.invert(screenPoint)
        let canonicalRadius = selectHitScreenRadius / max(displayTransform.scale, 0.1)

        if preferSelected, !selectedStrokeIDs.isEmpty {
            for stroke in strokes.reversed() where selectedStrokeIDs.contains(stroke.id) {
                if stroke.intersects(point: canonicalPoint, radius: canonicalRadius) {
                    return stroke.id
                }
            }
        }

        for stroke in strokes.reversed() {
            if stroke.intersects(point: canonicalPoint, radius: canonicalRadius) {
                return stroke.id
            }
        }
        return nil
    }

    private func canonicalPoint(from screenPoint: NSPoint) -> NSPoint {
        var point = displayTransform.invert(screenPoint)
        if !displayTransform.isIdentity, let bounds = canonicalClampBounds {
            point = CanvasTransform.clampPoint(point, inside: bounds)
        }
        return point
    }

    override func mouseDown(with event: NSEvent) {
        guard isDrawingMode else { return }
        let screenPoint = NSEvent.mouseLocation

        switch tool {
        case .select:
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let isCommandHeld = flags.contains(.command)

            if let hitID = hitTestStroke(at: screenPoint, preferSelected: !isCommandHeld) {
                if isCommandHeld {
                    var next = selectedStrokeIDs
                    if next.contains(hitID) {
                        next.remove(hitID)
                    } else {
                        next.insert(hitID)
                    }
                    selectedStrokeIDs = next
                    onSelectionChanged?(next)
                } else {
                    if !selectedStrokeIDs.contains(hitID) {
                        selectedStrokeIDs = [hitID]
                        onSelectionChanged?(selectedStrokeIDs)
                        pendingSingleSelectOnMouseUpID = nil
                    } else if selectedStrokeIDs.count > 1 {
                        pendingSingleSelectOnMouseUpID = hitID
                    } else {
                        pendingSingleSelectOnMouseUpID = nil
                    }
                    dragMoveAnchor = screenPoint
                    isDraggingSelection = true
                    didMoveSelectionBeyondThreshold = false
                    onBeginMoveSelected?()
                    NSCursor.closedHand.set()
                }
            } else {
                if !isCommandHeld && !selectedStrokeIDs.isEmpty {
                    selectedStrokeIDs = []
                    onSelectionChanged?([])
                }
                marqueeAnchor = screenPoint
                marqueeBaseSelection = isCommandHeld ? selectedStrokeIDs : []
                marqueeScreenRect = nil
            }
            needsDisplay = true

        case .pen:
            let canonicalPoint = canonicalPoint(from: screenPoint)
            let canonicalWidth = DrawingStroke.clampedLineWidth(lineWidth / Double(displayTransform.scale))
            activeStroke = DrawingStroke(
                points: [DrawingPoint(point: canonicalPoint)],
                color: penColor,
                lineWidth: canonicalWidth
            )
            needsDisplay = true

        case .eraser:
            didEraseInCurrentGesture = false
            eraserCursorPoint = screenPoint
            if onEraseAtPoint?(screenPoint, eraserRadius, true) == true {
                didEraseInCurrentGesture = true
            }
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDrawingMode else { return }
        let screenPoint = NSEvent.mouseLocation

        switch tool {
        case .select:
            if isDraggingSelection, let anchor = dragMoveAnchor {
                let dx = screenPoint.x - anchor.x
                let dy = screenPoint.y - anchor.y
                if !didMoveSelectionBeyondThreshold {
                    guard abs(dx) >= 2.0 || abs(dy) >= 2.0 else { return }
                    didMoveSelectionBeyondThreshold = true
                    pendingSingleSelectOnMouseUpID = nil
                }
                onDragMoveSelected?(dx, dy)
                return
            }

            if let anchor = marqueeAnchor {
                let dx = abs(screenPoint.x - anchor.x)
                let dy = abs(screenPoint.y - anchor.y)
                guard dx > 2 || dy > 2 else { return }

                let rect = NSRect(
                    x: min(anchor.x, screenPoint.x),
                    y: min(anchor.y, screenPoint.y),
                    width: dx,
                    height: dy
                )
                marqueeScreenRect = rect

                let p1 = displayTransform.invert(NSPoint(x: rect.minX, y: rect.minY))
                let p2 = displayTransform.invert(NSPoint(x: rect.maxX, y: rect.maxY))
                let canonicalRect = NSRect(
                    x: min(p1.x, p2.x),
                    y: min(p1.y, p2.y),
                    width: abs(p2.x - p1.x),
                    height: abs(p2.y - p1.y)
                )

                var hitIDs = marqueeBaseSelection
                for stroke in strokes where stroke.intersects(rect: canonicalRect) {
                    hitIDs.insert(stroke.id)
                }
                if hitIDs != selectedStrokeIDs {
                    selectedStrokeIDs = hitIDs
                    onSelectionChanged?(hitIDs)
                }
                needsDisplay = true
            }

        case .pen:
            guard var current = activeStroke else { return }
            let canonicalPoint = canonicalPoint(from: screenPoint)
            if let last = current.points.last {
                let lastScreen = displayTransform.apply(to: last.nsPoint)
                let dx = screenPoint.x - lastScreen.x
                let dy = screenPoint.y - lastScreen.y
                guard (dx * dx + dy * dy) >= 2.25 else { return }
            }
            current.points.append(DrawingPoint(point: canonicalPoint))
            activeStroke = current
            needsDisplay = true

        case .eraser:
            eraserCursorPoint = screenPoint
            if onEraseAtPoint?(screenPoint, eraserRadius, false) == true {
                didEraseInCurrentGesture = true
            }
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isDrawingMode else { return }

        switch tool {
        case .select:
            if isDraggingSelection {
                let moved = didMoveSelectionBeyondThreshold
                let singleID = pendingSingleSelectOnMouseUpID
                isDraggingSelection = false
                dragMoveAnchor = nil
                didMoveSelectionBeyondThreshold = false
                pendingSingleSelectOnMouseUpID = nil
                onEndMoveSelected?(moved)

                if !moved, let singleID {
                    selectedStrokeIDs = [singleID]
                    onSelectionChanged?(selectedStrokeIDs)
                }
                updateHoverState(at: NSEvent.mouseLocation)
            }
            if marqueeAnchor != nil {
                marqueeAnchor = nil
                marqueeBaseSelection = []
                marqueeScreenRect = nil
                needsDisplay = true
                updateHoverState(at: NSEvent.mouseLocation)
            }

        case .pen:
            if let finished = activeStroke {
                activeStroke = nil
                onFinishStroke?(finished)
                needsDisplay = true
            }

        case .eraser:
            eraserCursorPoint = nil
            let didErase = didEraseInCurrentGesture
            didEraseInCurrentGesture = false
            onFinishEraseGesture?(didErase)
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let origin = window?.frame.origin else { return }

        let showSelection = isDrawingMode && tool == .select

        for stroke in strokes {
            let isSelected = showSelection && selectedStrokeIDs.contains(stroke.id)
            let isHovered = showSelection && !isSelected && hoveredStrokeID == stroke.id && marqueeAnchor == nil
            if isSelected {
                drawStrokeHalo(stroke, windowOrigin: origin, color: NSColor.controlAccentColor.withAlphaComponent(0.45), extraWidth: 8)
                drawStrokeHalo(stroke, windowOrigin: origin, color: NSColor.white.withAlphaComponent(0.85), extraWidth: 3)
            } else if isHovered {
                drawStrokeHalo(stroke, windowOrigin: origin, color: NSColor.white.withAlphaComponent(0.38), extraWidth: 5)
            }
            drawStroke(stroke, windowOrigin: origin)
        }
        if let activeStroke {
            drawStroke(activeStroke, windowOrigin: origin)
        }

        if showSelection, !selectedStrokeIDs.isEmpty {
            drawSelectionBoundingBox(windowOrigin: origin)
        }

        if showSelection, let rect = marqueeScreenRect, rect.width > 1 || rect.height > 1 {
            let localRect = NSRect(
                x: rect.origin.x - origin.x,
                y: rect.origin.y - origin.y,
                width: rect.width,
                height: rect.height
            )
            let accent = NSColor.controlAccentColor
            accent.withAlphaComponent(0.14).setFill()
            let path = NSBezierPath(roundedRect: localRect, xRadius: 4, yRadius: 4)
            path.fill()

            accent.withAlphaComponent(0.80).setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }

        if isDrawingMode, tool == .eraser, let pt = eraserCursorPoint {
            let local = NSPoint(x: pt.x - origin.x, y: pt.y - origin.y)
            let r = eraserRadius
            let circleRect = NSRect(x: local.x - r, y: local.y - r, width: r * 2, height: r * 2)
            let ring = NSBezierPath(ovalIn: circleRect)
            NSColor.white.withAlphaComponent(0.18).setFill()
            ring.fill()
            NSColor.white.withAlphaComponent(0.85).setStroke()
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }

    private func drawSelectionBoundingBox(windowOrigin: NSPoint) {
        var combinedDisplayRect: NSRect?
        for stroke in strokes where selectedStrokeIDs.contains(stroke.id) {
            guard let canonicalBox = stroke.boundingBox else { continue }
            let p1 = displayTransform.apply(to: NSPoint(x: canonicalBox.minX, y: canonicalBox.minY))
            let p2 = displayTransform.apply(to: NSPoint(x: canonicalBox.maxX, y: canonicalBox.maxY))
            let displayRect = NSRect(
                x: min(p1.x, p2.x) - windowOrigin.x,
                y: min(p1.y, p2.y) - windowOrigin.y,
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )
            combinedDisplayRect = combinedDisplayRect?.union(displayRect) ?? displayRect
        }
        guard let box = combinedDisplayRect else { return }

        let padded = box.insetBy(dx: -8, dy: -8)
        let borderPath = NSBezierPath(roundedRect: padded, xRadius: 6, yRadius: 6)

        NSColor.black.withAlphaComponent(0.28).setStroke()
        borderPath.lineWidth = 2.5
        borderPath.stroke()

        let accent = NSColor.controlAccentColor
        accent.withAlphaComponent(0.95).setStroke()
        borderPath.lineWidth = 1.5
        let pattern: [CGFloat] = [5, 4]
        borderPath.setLineDash(pattern, count: pattern.count, phase: 0)
        borderPath.stroke()

        // Corner indicator dots
        let corners = [
            NSPoint(x: padded.minX, y: padded.minY),
            NSPoint(x: padded.maxX, y: padded.minY),
            NSPoint(x: padded.minX, y: padded.maxY),
            NSPoint(x: padded.maxX, y: padded.maxY),
        ]
        let dotR: CGFloat = 3.5
        for corner in corners {
            let dotRect = NSRect(x: corner.x - dotR, y: corner.y - dotR, width: dotR * 2, height: dotR * 2)
            let dot = NSBezierPath(ovalIn: dotRect)
            NSColor.white.setFill()
            dot.fill()
            accent.setStroke()
            dot.lineWidth = 1.4
            dot.stroke()
        }
    }

    private func buildStrokePath(_ stroke: DrawingStroke, windowOrigin: NSPoint) -> NSBezierPath? {
        guard stroke.points.count >= 2 else { return nil }
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round

        let localPoints = stroke.points.map { pt -> NSPoint in
            let screenPt = displayTransform.apply(to: pt.nsPoint)
            return NSPoint(x: screenPt.x - windowOrigin.x, y: screenPt.y - windowOrigin.y)
        }

        path.move(to: localPoints[0])
        if localPoints.count == 2 {
            path.line(to: localPoints[1])
        } else {
            for i in 1..<(localPoints.count - 1) {
                let mid = NSPoint(
                    x: (localPoints[i].x + localPoints[i + 1].x) * 0.5,
                    y: (localPoints[i].y + localPoints[i + 1].y) * 0.5
                )
                path.curve(
                    to: mid,
                    controlPoint1: localPoints[i],
                    controlPoint2: localPoints[i]
                )
            }
            path.line(to: localPoints[localPoints.count - 1])
        }
        return path
    }

    private func drawStrokeHalo(_ stroke: DrawingStroke, windowOrigin: NSPoint, color: NSColor, extraWidth: CGFloat) {
        guard !stroke.points.isEmpty else { return }
        let width = displayTransform.applyLineWidth(stroke.lineWidth) + extraWidth

        if stroke.points.count == 1 {
            let screenPt = displayTransform.apply(to: stroke.points[0].nsPoint)
            let local = NSPoint(x: screenPt.x - windowOrigin.x, y: screenPt.y - windowOrigin.y)
            let dotRect = NSRect(x: local.x - width / 2, y: local.y - width / 2, width: width, height: width)
            color.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return
        }

        guard let path = buildStrokePath(stroke, windowOrigin: windowOrigin) else { return }
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }

    private func drawStroke(_ stroke: DrawingStroke, windowOrigin: NSPoint) {
        guard !stroke.points.isEmpty else { return }
        let color = stroke.color.nsColor
        let width = displayTransform.applyLineWidth(stroke.lineWidth)

        if stroke.points.count == 1 {
            let screenPt = displayTransform.apply(to: stroke.points[0].nsPoint)
            let local = NSPoint(x: screenPt.x - windowOrigin.x, y: screenPt.y - windowOrigin.y)
            let dotRect = NSRect(x: local.x - width / 2, y: local.y - width / 2, width: width, height: width)
            color.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return
        }

        guard let path = buildStrokePath(stroke, windowOrigin: windowOrigin) else { return }
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }

    private func makeToolCursor() -> NSCursor {
        switch tool {
        case .select:
            return hoveredStrokeID != nil ? .openHand : .arrow

        case .pen:
            let diameter = min(max(CGFloat(lineWidth) + 4, 10), 28)
            let size = diameter + 4
            let image = NSImage(size: NSSize(width: size, height: size))
            image.lockFocus()
            let rect = NSRect(x: 2, y: 2, width: diameter, height: diameter)
            let circle = NSBezierPath(ovalIn: rect)
            penColor.nsColor.setFill()
            circle.fill()
            let outlineColor: NSColor = (penColor == .black) ? .white : NSColor(calibratedWhite: 0.1, alpha: 0.85)
            outlineColor.setStroke()
            circle.lineWidth = 1.4
            circle.stroke()
            image.unlockFocus()
            return NSCursor(image: image, hotSpot: NSPoint(x: size / 2, y: size / 2))

        case .eraser:
            let diameter = min(max(eraserRadius * 2, 18), 44)
            let size = diameter + 4
            let image = NSImage(size: NSSize(width: size, height: size))
            image.lockFocus()
            let rect = NSRect(x: 2, y: 2, width: diameter, height: diameter)
            let circle = NSBezierPath(ovalIn: rect)
            NSColor.white.withAlphaComponent(0.22).setFill()
            circle.fill()
            NSColor.black.withAlphaComponent(0.75).setStroke()
            circle.lineWidth = 2.0
            circle.stroke()
            NSColor.white.withAlphaComponent(0.95).setStroke()
            circle.lineWidth = 1.0
            circle.stroke()
            image.unlockFocus()
            return NSCursor(image: image, hotSpot: NSPoint(x: size / 2, y: size / 2))
        }
    }
}
