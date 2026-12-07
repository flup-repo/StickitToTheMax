import Foundation
import XCTest
@testable import StickitToTheMax

final class StickyStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StickitToTheMaxTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testSaveAndLoadRoundTrip() {
        let fileURL = tempDir.appendingPathComponent("stickies.json")
        let store = StickyStore(fileURL: fileURL)

        XCTAssertNil(store.load(), "Fresh store should return nil before any save")

        let workNote = StickyNote(
            title: "Work",
            body: "Ship MVP",
            color: .blue,
            isDone: false,
            frame: StickyFrame(x: 100, y: 200, width: 260, height: 220)
        )
        let personalNote = StickyNote(
            title: "Personal",
            body: "Buy coffee",
            color: .yellow,
            isDone: true,
            frame: StickyFrame(x: 400, y: 200, width: 300, height: 180)
        )

        store.saveImmediately([workNote, personalNote])

        let loaded = store.load()
        XCTAssertEqual(loaded?.count, 2)
        XCTAssertEqual(loaded?[0].id, workNote.id)
        XCTAssertEqual(loaded?[0].title, "Work")
        XCTAssertEqual(loaded?[0].color, .blue)
        XCTAssertEqual(loaded?[0].isDone, false)
        XCTAssertEqual(loaded?[0].frame, workNote.frame)

        XCTAssertEqual(loaded?[1].id, personalNote.id)
        XCTAssertEqual(loaded?[1].title, "Personal")
        XCTAssertEqual(loaded?[1].color, .yellow)
        XCTAssertEqual(loaded?[1].isDone, true)
    }

    func testEmptyArrayPersistsDistinctFromNil() {
        let fileURL = tempDir.appendingPathComponent("stickies.json")
        let store = StickyStore(fileURL: fileURL)

        store.saveImmediately([])
        let loaded = store.load()
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.count, 0)
    }

    func testAllStickyColorsHaveValidDisplayNames() {
        XCTAssertEqual(StickyColor.allCases.count, 6)
        for color in StickyColor.allCases {
            XCTAssertFalse(color.displayName.isEmpty)
        }
    }

    func testWallpaperWindowLevelIsStrictlyBelowNormalWindows() {
        let wallpaperLevel = StickyWindow.wallpaperLevel.rawValue
        let normalLevel = NSWindow.Level.normal.rawValue
        XCTAssertLessThan(wallpaperLevel, normalLevel)
    }

    func testFontSizePersistsAndClamps() {
        let fileURL = tempDir.appendingPathComponent("stickies.json")
        let store = StickyStore(fileURL: fileURL)

        let bigNote = StickyNote(
            title: "Big",
            body: "Large text",
            fontSize: 99.0,
            frame: StickyFrame(x: 10, y: 10, width: 260, height: 220)
        )
        let smallNote = StickyNote(
            title: "Small",
            body: "Tiny text",
            fontSize: 2.0,
            frame: StickyFrame(x: 300, y: 10, width: 260, height: 220)
        )
        XCTAssertEqual(bigNote.fontSize, StickyNote.maxFontSize)
        XCTAssertEqual(smallNote.fontSize, StickyNote.minFontSize)

        store.saveImmediately([bigNote, smallNote])
        let loaded = store.load()
        XCTAssertEqual(loaded?[0].fontSize, StickyNote.maxFontSize)
        XCTAssertEqual(loaded?[1].fontSize, StickyNote.minFontSize)
    }

    func testLegacyJSONWithoutFontSizeDefaultsCleanly() throws {
        let fileURL = tempDir.appendingPathComponent("legacy.json")
        let legacyJSON = """
        [
          {
            "body": "Legacy item",
            "color": "yellow",
            "createdAt": "2026-11-25T07:00:00Z",
            "frame": { "height": 220, "width": 260, "x": 100, "y": 200 },
            "id": "11111111-1111-1111-1111-111111111111",
            "isDone": false,
            "title": "Personal",
            "updatedAt": "2026-11-25T07:00:00Z"
          }
        ]
        """
        try legacyJSON.write(to: fileURL, atomically: true, encoding: .utf8)

        let store = StickyStore(fileURL: fileURL)
        let loaded = store.load()
        XCTAssertEqual(loaded?.count, 1)
        XCTAssertEqual(loaded?[0].fontSize, StickyNote.defaultFontSize)
    }

    func testStickyGeometryBottomRightResizeAnchorsTopLeft() {
        let initial = NSRect(x: 100, y: 200, width: 260, height: 220)
        let resized = StickyGeometry.resizedRect(from: initial, edge: .bottomRight, deltaX: 40, deltaY: 30)

        XCTAssertEqual(resized.origin.x, 100)
        XCTAssertEqual(resized.maxY, initial.maxY)
        XCTAssertEqual(resized.width, 300)
        XCTAssertEqual(resized.height, 250)
    }

    func testStickyGeometryLeftEdgeResizeAnchorsRightEdgeAndClamps() {
        let initial = NSRect(x: 100, y: 200, width: 260, height: 220)
        let shrunk = StickyGeometry.resizedRect(from: initial, edge: .left, deltaX: 500, deltaY: 0)

        XCTAssertEqual(shrunk.width, StickyNote.minSize.width)
        XCTAssertEqual(shrunk.maxX, initial.maxX)
        XCTAssertEqual(shrunk.origin.y, initial.origin.y)
        XCTAssertEqual(shrunk.height, initial.height)
    }

    func testDrawingStoreSaveLoadAndClamping() {
        let fileURL = tempDir.appendingPathComponent("drawings.json")
        let store = DrawingStore(fileURL: fileURL)

        XCTAssertTrue(store.load().isEmpty)

        let stroke = DrawingStroke(
            points: [DrawingPoint(x: 10, y: 20), DrawingPoint(x: 110, y: 120)],
            color: .pink,
            lineWidth: 99.0
        )
        XCTAssertEqual(stroke.lineWidth, DrawingStroke.maxLineWidth)

        store.saveImmediately([stroke])
        let loaded = store.load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0], stroke)
    }

    func testDrawingStrokeHitTestingForEraser() {
        let stroke = DrawingStroke(
            points: [DrawingPoint(x: 0, y: 0), DrawingPoint(x: 100, y: 0)],
            color: .yellow,
            lineWidth: 4.0
        )
        XCTAssertTrue(stroke.intersects(point: NSPoint(x: 50, y: 6), radius: 10))
        XCTAssertFalse(stroke.intersects(point: NSPoint(x: 50, y: 30), radius: 10))
        XCTAssertFalse(stroke.intersects(point: NSPoint(x: 130, y: 0), radius: 10))
    }

    func testPictureStickyPersistenceAndImageFileLifecycle() throws {
        let fileURL = tempDir.appendingPathComponent("stickies.json")
        let store = StickyStore(fileURL: fileURL)

        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47])
        let filename = try store.saveImageData(fakePNG, fileExtension: "png")
        let savedImageURL = store.imageURL(for: filename)
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedImageURL.path))

        let note = StickyNote(
            title: "Photo",
            imageFilename: filename,
            frame: StickyFrame(x: 50, y: 60, width: 320, height: 240)
        )
        XCTAssertTrue(note.isImageSticky)
        store.saveImmediately([note])

        let loaded = store.load()
        XCTAssertEqual(loaded?.count, 1)
        XCTAssertEqual(loaded?[0].imageFilename, filename)
        XCTAssertTrue(loaded?[0].isImageSticky == true)

        store.deleteImage(filename: filename)
        XCTAssertFalse(FileManager.default.fileExists(atPath: savedImageURL.path))
    }

    func testPictureStickyCornerResizePreservesAspectRatio() {
        let chrome: CGFloat = 45
        // 2:1 landscape image: 300w x 150h body => 300 x 195 window
        let initial = NSRect(x: 100, y: 200, width: 300, height: 195)
        let resized = StickyGeometry.resizedRect(
            from: initial,
            edge: .bottomRight,
            deltaX: 100,
            deltaY: 0,
            imageAspectRatio: 2.0,
            chromeHeight: chrome
        )
        XCTAssertEqual(resized.width, 400, accuracy: 0.5)
        XCTAssertEqual(resized.height, 200 + chrome, accuracy: 0.5)
        XCTAssertEqual(resized.maxY, initial.maxY, accuracy: 0.5)
    }

    func testCanvasTransformPreservesOrderAndDrawingAlignmentAcrossMonitors() {
        let externalScreen = NSRect(x: 0, y: 0, width: 3440, height: 1410)
        let macbookScreen = NSRect(x: 0, y: 0, width: 1800, height: 1130)

        let leftSticky = StickyNote(
            title: "Personal",
            frame: StickyFrame(x: 1200, y: 900, width: 260, height: 180)
        )
        let rightSticky = StickyNote(
            title: "Work",
            frame: StickyFrame(x: 2900, y: 900, width: 260, height: 180)
        )
        let bottomSticky = StickyNote(
            title: "Picture",
            frame: StickyFrame(x: 1200, y: 300, width: 320, height: 220)
        )
        // Arrow connecting bottom of leftSticky (1330, 900) to top of bottomSticky (1330, 520)
        let arrow = DrawingStroke(
            points: [DrawingPoint(x: 1330, y: 900), DrawingPoint(x: 1330, y: 520)],
            color: .yellow,
            lineWidth: 4.0
        )

        // On external monitor, everything fits -> identity transform
        let externalTransform = CanvasTransform.fit(
            notes: [leftSticky, rightSticky, bottomSticky],
            strokes: [arrow],
            visibleScreenFrames: [externalScreen],
            fallbackVisibleFrame: externalScreen
        )
        XCTAssertTrue(externalTransform.isIdentity)

        // Switching to MacBook -> fits uniformly inside 1800x1130
        let macbookTransform = CanvasTransform.fit(
            notes: [leftSticky, rightSticky, bottomSticky],
            strokes: [arrow],
            visibleScreenFrames: [macbookScreen],
            fallbackVisibleFrame: macbookScreen
        )
        XCTAssertLessThan(macbookTransform.scale, 1.0)

        let dispLeft = macbookTransform.apply(to: leftSticky.frame.nsRect)
        let dispRight = macbookTransform.apply(to: rightSticky.frame.nsRect)
        let dispBottom = macbookTransform.apply(to: bottomSticky.frame.nsRect)
        let dispArrowStart = macbookTransform.apply(to: arrow.points[0].nsPoint)
        let dispArrowEnd = macbookTransform.apply(to: arrow.points[1].nsPoint)

        // Relative order preserved
        XCTAssertLessThan(dispLeft.maxX, dispRight.minX)
        XCTAssertGreaterThan(dispLeft.minY, dispBottom.maxY)

        // Everything stays inside MacBook visible frame
        XCTAssertTrue(macbookScreen.contains(dispLeft))
        XCTAssertTrue(macbookScreen.contains(dispRight))
        XCTAssertTrue(macbookScreen.contains(dispBottom))
        XCTAssertTrue(macbookScreen.contains(dispArrowStart))
        XCTAssertTrue(macbookScreen.contains(dispArrowEnd))

        // Arrow remains aligned horizontally with leftSticky's center
        XCTAssertEqual(dispArrowStart.x, dispLeft.midX, accuracy: 1.5)
        XCTAssertEqual(dispArrowEnd.x, dispLeft.midX, accuracy: 1.5)

        // Inverse transform round-trips cleanly back to canonical coordinates
        let roundTripped = macbookTransform.invert(dispArrowStart)
        XCTAssertEqual(roundTripped.x, 1330, accuracy: 0.5)
        XCTAssertEqual(roundTripped.y, 900, accuracy: 0.5)
    }

    func testCanvasTransformStaysIdentityWhenStickyAndDrawingNearMenuBarOrDock() {
        let fullFrame = NSRect(x: 0, y: 0, width: 3440, height: 1440)
        let visibleFrame = NSRect(x: 0, y: 70, width: 3440, height: 1340)

        let topSticky = StickyNote(
            title: "Personal",
            frame: StickyFrame(x: 250, y: 1280, width: 251, height: 140) // maxY = 1420 > visibleFrame.maxY (1410)
        )
        let bottomSticky = StickyNote(
            title: "Work",
            frame: StickyFrame(x: 900, y: 20, width: 260, height: 160) // minY = 20 < visibleFrame.minY (70)
        )
        let stroke = DrawingStroke(
            points: [DrawingPoint(x: 375, y: 1415), DrawingPoint(x: 375, y: 40)],
            color: .yellow,
            lineWidth: 4.0
        )

        let transform = CanvasTransform.fit(
            notes: [topSticky, bottomSticky],
            strokes: [stroke],
            screenFrames: [fullFrame],
            visibleScreenFrames: [visibleFrame],
            fallbackVisibleFrame: visibleFrame
        )
        XCTAssertTrue(transform.isIdentity, "Stickies and drawings inside screen.frame should remain 1:1 identity")
    }

    func testCanvasTransformMinimalShiftPreservesUnaffectedAxisAndDrawingAlignment() {
        let fullFrame = NSRect(x: 0, y: 0, width: 3440, height: 1440)
        let visibleFrame = NSRect(x: 0, y: 0, width: 3440, height: 1410)

        // Left-aligned stickies where only Y extends above the screen
        let topSticky = StickyNote(
            title: "Personal",
            frame: StickyFrame(x: 254, y: 1476, width: 251, height: 140)
        )
        let wideSticky = StickyNote(
            title: "Work",
            frame: StickyFrame(x: 914, y: 1343, width: 686, height: 172)
        )
        let bottomSticky = StickyNote(
            title: "Done",
            frame: StickyFrame(x: 127, y: 575, width: 241, height: 160)
        )
        let arrow = DrawingStroke(
            points: [DrawingPoint(x: 379.5, y: 1476), DrawingPoint(x: 379.5, y: 735)],
            color: .blue,
            lineWidth: 4.0
        )

        let transform = CanvasTransform.fit(
            notes: [topSticky, wideSticky, bottomSticky],
            strokes: [arrow],
            screenFrames: [fullFrame],
            visibleScreenFrames: [visibleFrame],
            fallbackVisibleFrame: visibleFrame
        )

        XCTAssertEqual(transform.scale, 1.0, accuracy: 0.0001)
        XCTAssertEqual(transform.offsetX, 0.0, accuracy: 0.0001, "Unaffected X axis must not be centered")
        XCTAssertLessThan(transform.offsetY, 0.0, "Out-of-bounds Y axis should be nudged down into view")

        let dispTop = transform.apply(to: topSticky.frame.nsRect)
        let dispArrowStart = transform.apply(to: arrow.points[0].nsPoint)
        XCTAssertEqual(dispTop.origin.x, 254, accuracy: 0.5)
        XCTAssertEqual(dispArrowStart.x, dispTop.midX, accuracy: 0.5)
        XCTAssertEqual(dispArrowStart.y, dispTop.minY, accuracy: 0.5)
        XCTAssertLessThanOrEqual(dispTop.maxY, visibleFrame.maxY)
    }

    func testCanvasTransformStaysIdentityWhenSpanningTwoMonitors() {
        let leftScreen = NSRect(x: 0, y: 0, width: 1800, height: 1169)
        let rightScreen = NSRect(x: 1800, y: 0, width: 3440, height: 1440)

        let seamSticky = StickyNote(
            title: "Seam",
            frame: StickyFrame(x: 1700, y: 500, width: 260, height: 220)
        )
        let seamStroke = DrawingStroke(
            points: [DrawingPoint(x: 1750, y: 600), DrawingPoint(x: 1900, y: 600)],
            color: .yellow,
            lineWidth: 4.0
        )

        let transform = CanvasTransform.fit(
            notes: [seamSticky],
            strokes: [seamStroke],
            screenFrames: [leftScreen, rightScreen],
            visibleScreenFrames: [leftScreen, rightScreen],
            fallbackVisibleFrame: leftScreen
        )
        XCTAssertTrue(transform.isIdentity)
    }

    func testNativeLiveResizeCommitsAndNotifiesDelegate() {
        final class SpyDelegate: StickyWindowControllerDelegate {
            var committedNote: StickyNote?
            func stickyControllerDidUpdate(_ note: StickyNote) {}
            func stickyControllerDidCommitFrame(_ note: StickyNote) { committedNote = note }
            func stickyControllerDidRequestNew(near note: StickyNote) {}
            func stickyControllerDidRequestDelete(_ note: StickyNote) {}
            func stickyControllerDidCommandClick(id: UUID) {}
            func stickyControllerDidPlainClick(id: UUID) {}
            func stickyControllerDidRequestClearSelection() {}
            func stickyControllerDidBeginMove(id: UUID) {}
            func stickyControllerDidDragMove(deltaX: CGFloat, deltaY: CGFloat) {}
            func stickyControllerDidEndMove() {}
            func stickyControllerDidBeginResize(id: UUID, edge: StickyResizeEdge) {}
            func stickyControllerDidDragResize(edge: StickyResizeEdge, deltaX: CGFloat, deltaY: CGFloat) {}
            func stickyControllerDidEndResize() {}
            func stickyControllerDidAdjustFontSize(id: UUID, delta: Double) {}
            func stickyControllerDidResetFontSize(id: UUID) {}
        }

        let note = StickyNote(
            title: "Work",
            body: "Resizable",
            frame: StickyFrame(x: 300, y: 400, width: 260, height: 220)
        )
        let controller = StickyWindowController(note: note)
        let spy = SpyDelegate()
        controller.delegate = spy

        let resizedFrame = NSRect(x: 300, y: 480, width: 420, height: 140)
        controller.isUserMouseResizeActive = { true }
        controller.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification, object: controller.window))
        controller.window?.setFrame(resizedFrame, display: false)
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: controller.window))

        XCTAssertEqual(spy.committedNote?.frame.width, 420)
        XCTAssertEqual(spy.committedNote?.frame.height, 140)
        XCTAssertEqual(spy.committedNote?.frame.x, 300)
        XCTAssertEqual(spy.committedNote?.frame.y, 480)
    }

    func testSystemLiveResizeDuringMonitorSwitchDoesNotCorruptCanonicalFrame() {
        let note = StickyNote(
            title: "Work",
            body: "Protected",
            frame: StickyFrame(x: 300, y: 400, width: 260, height: 220)
        )
        let controller = StickyWindowController(note: note)
        let scaled = CanvasTransform(scale: 0.7446, offsetX: 100, offsetY: 50)
        controller.applyDisplayTransform(scaled)

        // Simulate macOS firing BOTH windowWillStartLiveResize and windowDidEndLiveResize
        // during a monitor switch with NO mouse button pressed (defaultIsUserMouseResizeActive == false)
        controller.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification, object: controller.window))
        controller.window?.setFrame(NSRect(x: 50, y: 50, width: 260, height: 220), display: false)
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: controller.window))

        XCTAssertEqual(controller.note.frame, note.frame, "OS-initiated live resize during monitor switch must not corrupt canonical frame")
    }

    func testCanvasTransformPrefersExternalMonitorWhenMacBookIsPrimary() {
        let macbookScreen = NSRect(x: 0, y: 0, width: 1800, height: 1131)
        let externalScreen = NSRect(x: -3440, y: -168, width: 3440, height: 1410)

        let leftSticky = StickyNote(
            title: "Personal",
            frame: StickyFrame(x: 200, y: 300, width: 260, height: 180)
        )
        let rightSticky = StickyNote(
            title: "Work",
            frame: StickyFrame(x: 2900, y: 1000, width: 260, height: 180)
        )

        let transform = CanvasTransform.fit(
            notes: [leftSticky, rightSticky],
            strokes: [],
            screenFrames: [macbookScreen, externalScreen],
            visibleScreenFrames: [macbookScreen, externalScreen],
            fallbackVisibleFrame: macbookScreen
        )

        XCTAssertEqual(transform.scale, 1.0, accuracy: 0.0001, "Should keep 1:1 scale on the connected external monitor instead of shrinking onto smaller primary MacBook")
        let dispLeft = transform.apply(to: leftSticky.frame.nsRect)
        let dispRight = transform.apply(to: rightSticky.frame.nsRect)
        XCTAssertTrue(externalScreen.contains(dispLeft))
        XCTAssertTrue(externalScreen.contains(dispRight))
    }

    func testScaledMoveAndResizeStayClampedToReferenceCanvasAndReturnIdentityOnExternal() {
        let externalFull = NSRect(x: 0, y: 0, width: 3440, height: 1440)
        let externalVisible = NSRect(x: 0, y: 0, width: 3440, height: 1410)
        let macbookVisible = NSRect(x: 0, y: 0, width: 1800, height: 1131)

        let leftSticky = StickyNote(
            title: "Left",
            frame: StickyFrame(x: 100, y: 200, width: 260, height: 180)
        )
        let rightSticky = StickyNote(
            title: "Right",
            frame: StickyFrame(x: 3000, y: 1000, width: 260, height: 180)
        )

        let macTransform = CanvasTransform.fit(
            notes: [leftSticky, rightSticky],
            strokes: [],
            screenFrames: [macbookVisible],
            visibleScreenFrames: [macbookVisible],
            fallbackVisibleFrame: macbookVisible
        )
        XCTAssertLessThan(macTransform.scale, 0.7)

        let controller = StickyWindowController(note: leftSticky)
        controller.canonicalClampBounds = externalFull
        controller.applyDisplayTransform(macTransform)

        // Drag sticky to the very top of the taller 16:10 MacBook screen (which would invert to y > 1440 without clamping)
        if let current = controller.window?.frame {
            controller.setFrameProgrammatically(NSRect(x: current.origin.x, y: 1020, width: current.width, height: current.height))
        }
        let movedNote = controller.commitMovedFrameToModel()
        XCTAssertLessThanOrEqual(movedNote.frame.y + movedNote.frame.height, externalFull.maxY + 0.5)
        XCTAssertGreaterThanOrEqual(movedNote.frame.y, externalFull.minY - 0.5)

        // Commit an oversized resize -> must stay clamped to StickyNote.maxSize and externalFull
        let resizedNote = controller.commitCanonicalFrame(NSRect(x: 2800, y: 1300, width: 1800, height: 400))
        XCTAssertLessThanOrEqual(resizedNote.frame.width, Double(StickyNote.maxSize.width))
        XCTAssertLessThanOrEqual(resizedNote.frame.x + resizedNote.frame.width, externalFull.maxX + 0.5)
        XCTAssertLessThanOrEqual(resizedNote.frame.y + resizedNote.frame.height, externalFull.maxY + 0.5)

        // Switching back to external 3440x1440 must return exact .identity
        let backTransform = CanvasTransform.fit(
            notes: [resizedNote, rightSticky],
            strokes: [],
            screenFrames: [externalFull],
            visibleScreenFrames: [externalVisible],
            fallbackVisibleFrame: externalVisible
        )
        XCTAssertTrue(backTransform.isIdentity, "Returning to external monitor must restore exact 1:1 identity")
    }

    func testBakeNormalizesCorruptedOversizedLayoutToIdentity() {
        let externalFull = NSRect(x: 0, y: 0, width: 3440, height: 1440)
        let externalVisible = NSRect(x: 0, y: 0, width: 3440, height: 1410)

        let corruptedNote = StickyNote(
            title: "Work",
            frame: StickyFrame(x: 3431, y: 2620, width: 1623.4, height: 391.3)
        )
        let stroke = DrawingStroke(
            points: [DrawingPoint(x: 0, y: 705), DrawingPoint(x: 856, y: 1625.9)],
            color: .yellow,
            lineWidth: 4.0
        )

        XCTAssertTrue(CanvasTransform.hasCorruptedOversizedNotes([corruptedNote]))

        let fitTransform = CanvasTransform.fit(
            notes: [corruptedNote],
            strokes: [stroke],
            screenFrames: [externalFull],
            visibleScreenFrames: [externalVisible],
            fallbackVisibleFrame: externalVisible
        )
        XCTAssertLessThan(fitTransform.scale, 1.0)

        let baked = CanvasTransform.bake(transform: fitTransform, notes: [corruptedNote], strokes: [stroke])
        XCTAssertFalse(CanvasTransform.hasCorruptedOversizedNotes(baked.notes))

        let postBakeTransform = CanvasTransform.fit(
            notes: baked.notes,
            strokes: baked.strokes,
            screenFrames: [externalFull],
            visibleScreenFrames: [externalVisible],
            fallbackVisibleFrame: externalVisible
        )
        XCTAssertTrue(postBakeTransform.isIdentity, "Baked layout should render at 1:1 identity on external monitor")
    }

    func testCommitMovedFramePreservesCanonicalSizeUnderDisplayScale() {
        let note = StickyNote(
            title: "Personal",
            body: "Scaled move",
            frame: StickyFrame(x: 400, y: 600, width: 195, height: 145)
        )
        let controller = StickyWindowController(note: note)
        let scaled = CanvasTransform(scale: 0.6, offsetX: 100, offsetY: 50)
        controller.applyDisplayTransform(scaled)

        // Move window by (+60, +30) in display space => (+100, +50) in canonical space
        if let current = controller.window?.frame {
            controller.setFrameProgrammatically(current.offsetBy(dx: 60, dy: 30))
        }
        let updated = controller.commitMovedFrameToModel()

        XCTAssertEqual(updated.frame.width, 195, accuracy: 0.001, "Moving must never alter canonical width")
        XCTAssertEqual(updated.frame.height, 145, accuracy: 0.001, "Moving must never alter canonical height")
        XCTAssertEqual(updated.frame.x, 500, accuracy: 1.5)
        XCTAssertEqual(updated.frame.y, 650, accuracy: 1.5)
    }

    func testSemanticVersionParsingAndComparison() {
        let v100 = SemanticVersion(string: "v1.0.0")
        let v101 = SemanticVersion(string: "1.0.1")
        let v120 = SemanticVersion(string: "v1.2.0")
        let v1100 = SemanticVersion(string: "v1.10.0")
        let v200 = SemanticVersion(string: "2.0")

        XCTAssertNotNil(v100)
        XCTAssertEqual(v100, SemanticVersion(major: 1, minor: 0, patch: 0))
        XCTAssertLessThan(v100!, v101!)
        XCTAssertLessThan(v101!, v120!)
        XCTAssertLessThan(v120!, v1100!)
        XCTAssertLessThan(v1100!, v200!)
        XCTAssertNil(SemanticVersion(string: "invalid"))
    }

    func testGitHubReleaseDecodesDMGAsset() throws {
        let json = """
        {
          "tag_name": "v1.1.0",
          "name": "StickitToTheMax v1.1.0",
          "html_url": "https://github.com/flup-repo/StickitToTheMax/releases/tag/v1.1.0",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "checksums.txt",
              "browser_download_url": "https://example.com/checksums.txt",
              "size": 128
            },
            {
              "name": "StickitToTheMax-1.1.0.dmg",
              "browser_download_url": "https://example.com/StickitToTheMax-1.1.0.dmg",
              "size": 405000
            }
          ]
        }
        """
        let release = try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
        XCTAssertEqual(release.version, SemanticVersion(major: 1, minor: 1, patch: 0))
        XCTAssertEqual(release.dmgAsset?.name, "StickitToTheMax-1.1.0.dmg")
        XCTAssertEqual(release.dmgAsset?.browserDownloadURL.absoluteString, "https://example.com/StickitToTheMax-1.1.0.dmg")
    }

    func testDrawingStrokeMarqueeRectIntersection() {
        // Long vertical divider line (endpoints far outside the marquee)
        let verticalLine = DrawingStroke(
            points: [DrawingPoint(x: 1000, y: 0), DrawingPoint(x: 1000, y: 1400)],
            color: .yellow,
            lineWidth: 4.0
        )
        let crossingMarquee = NSRect(x: 950, y: 600, width: 100, height: 100)
        XCTAssertTrue(verticalLine.intersects(rect: crossingMarquee), "Marquee crossing middle of segment must select it")

        let besideMarquee = NSRect(x: 800, y: 600, width: 100, height: 100)
        XCTAssertFalse(verticalLine.intersects(rect: besideMarquee))

        // Diagonal line: marquee sits in its empty corner (inside boundingBox, outside actual segment)
        let diagonal = DrawingStroke(
            points: [DrawingPoint(x: 0, y: 0), DrawingPoint(x: 400, y: 400)],
            color: .blue,
            lineWidth: 4.0
        )
        let emptyCornerMarquee = NSRect(x: 320, y: 10, width: 70, height: 70)
        XCTAssertFalse(diagonal.intersects(rect: emptyCornerMarquee), "Empty corner of diagonal bounding box must not falsely select")

        let diagonalCrossMarquee = NSRect(x: 180, y: 180, width: 40, height: 40)
        XCTAssertTrue(diagonal.intersects(rect: diagonalCrossMarquee))

        // Single-point dot
        let dot = DrawingStroke(points: [DrawingPoint(x: 50, y: 50)], color: .pink, lineWidth: 6.0)
        XCTAssertTrue(dot.intersects(rect: NSRect(x: 40, y: 40, width: 20, height: 20)))
        XCTAssertFalse(dot.intersects(rect: NSRect(x: 100, y: 100, width: 20, height: 20)))
    }

    func testDrawingStrokeTranslationAndClampedGroupMove() {
        let s1 = DrawingStroke(
            points: [DrawingPoint(x: 100, y: 100), DrawingPoint(x: 200, y: 100)],
            color: .yellow,
            lineWidth: 4.0
        )
        let s2 = DrawingStroke(
            points: [DrawingPoint(x: 300, y: 200), DrawingPoint(x: 400, y: 200)],
            color: .blue,
            lineWidth: 4.0
        )

        let moved = s1.translated(dx: 25, dy: -15)
        XCTAssertEqual(moved.id, s1.id)
        XCTAssertEqual(moved.points[0].x, 125, accuracy: 0.001)
        XCTAssertEqual(moved.points[0].y, 85, accuracy: 0.001)
        XCTAssertEqual(moved.points[1].x, 225, accuracy: 0.001)

        // Clamp group move inside 0..500 x 0..300 bounds (s2 maxX is 402 with lineWidth/2)
        let bounds = NSRect(x: 0, y: 0, width: 500, height: 300)
        let clamped = DrawingStroke.clampedTranslation(dx: 250, dy: 250, for: [s1, s2], inside: bounds)
        XCTAssertEqual(clamped.x, 98, accuracy: 0.001, "Group should stop cleanly at maxX without squishing")
        XCTAssertEqual(clamped.y, 98, accuracy: 0.001, "Group should stop cleanly at maxY without squishing")

        let m1 = s1.translated(dx: clamped.x, dy: clamped.y)
        let m2 = s2.translated(dx: clamped.x, dy: clamped.y)
        // Relative distance between s1 and s2 preserved exactly
        XCTAssertEqual(m2.points[0].x - m1.points[0].x, 200, accuracy: 0.001)
        XCTAssertEqual(m2.points[0].y - m1.points[0].y, 100, accuracy: 0.001)
    }

    func testDrawingOverlaySelectNudgeRecolorDeleteAndUndo() {
        let overlay = DrawingCanvasOverlay()
        let line1 = DrawingStroke(
            points: [DrawingPoint(x: 100, y: 100), DrawingPoint(x: 100, y: 500)],
            color: .yellow,
            lineWidth: 4.0
        )
        let line2 = DrawingStroke(
            points: [DrawingPoint(x: 400, y: 100), DrawingPoint(x: 400, y: 500)],
            color: .blue,
            lineWidth: 4.0
        )
        overlay.setStrokes([line1, line2])
        overlay.selectAllStrokes()
        XCTAssertEqual(overlay.tool, .select)
        XCTAssertEqual(overlay.selectedStrokeIDs, Set([line1.id, line2.id]))

        // Nudge both strokes together
        overlay.nudgeSelectedStrokes(screenDeltaX: 20, screenDeltaY: -10)
        XCTAssertEqual(overlay.strokes[0].points[0].x, 120, accuracy: 0.001)
        XCTAssertEqual(overlay.strokes[1].points[0].x, 420, accuracy: 0.001)
        XCTAssertEqual(overlay.strokes[0].points[0].y, 90, accuracy: 0.001)

        // Recolor selected strokes
        overlay.recolorSelectedStrokes(to: .green)
        XCTAssertTrue(overlay.strokes.allSatisfy { $0.color == .green })

        // Delete selected strokes
        overlay.deleteSelectedStrokes()
        XCTAssertTrue(overlay.strokes.isEmpty)
        XCTAssertTrue(overlay.selectedStrokeIDs.isEmpty)

        // Undo restores deleted strokes, then previous colors, then original positions
        overlay.undo()
        XCTAssertEqual(overlay.strokes.count, 2)
        XCTAssertTrue(overlay.strokes.allSatisfy { $0.color == .green })

        overlay.undo()
        XCTAssertEqual(overlay.strokes[0].color, .yellow)
        XCTAssertEqual(overlay.strokes[1].color, .blue)

        overlay.undo()
        XCTAssertEqual(overlay.strokes[0].points[0].x, 100, accuracy: 0.001)
        XCTAssertEqual(overlay.strokes[1].points[0].x, 400, accuracy: 0.001)
    }

    func testBackupExportAndImportReplaceRoundTripWithPicturesAndDrawings() throws {
        let sourceDir = tempDir.appendingPathComponent("source", isDirectory: true)
        let destDir = tempDir.appendingPathComponent("dest", isDirectory: true)
        let sourceStickyStore = StickyStore(fileURL: sourceDir.appendingPathComponent("stickies.json"))
        let destStickyStore = StickyStore(fileURL: destDir.appendingPathComponent("stickies.json"))
        let destDrawingStore = DrawingStore(fileURL: destDir.appendingPathComponent("drawings.json"))

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x42, 0x42])
        let picFilename = try sourceStickyStore.saveImageData(pngBytes, fileExtension: "png")
        // Also create an unreferenced orphan image that should NOT be exported
        _ = try sourceStickyStore.saveImageData(Data([1, 2, 3, 4]), fileExtension: "png")

        let textNote = StickyNote(
            title: "Work",
            body: "Transfer this note",
            color: .blue,
            isDone: false,
            fontSize: 16,
            frame: StickyFrame(x: 120, y: 340, width: 280, height: 210)
        )
        let picNote = StickyNote(
            title: "Diagram",
            body: "",
            color: .yellow,
            imageFilename: picFilename,
            frame: StickyFrame(x: 600, y: 200, width: 320, height: 240)
        )
        let stroke = DrawingStroke(
            points: [DrawingPoint(x: 100, y: 100), DrawingPoint(x: 500, y: 400)],
            color: .orange,
            lineWidth: 6.0
        )
        let refFrame = NSRect(x: 0, y: 0, width: 3440, height: 1440)

        let archiveURL = tempDir.appendingPathComponent("backup.zip")
        let exportSummary = try BackupArchive.exportBackup(
            notes: [textNote, picNote],
            strokes: [stroke],
            imagesDirectoryURL: sourceStickyStore.imagesDirectoryURL,
            referenceCanvasFrame: refFrame,
            appVersion: "1.4.0",
            to: archiveURL
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveURL.path))
        XCTAssertEqual(exportSummary.stickyCount, 2)
        XCTAssertEqual(exportSummary.pictureCount, 1, "Only referenced images should be exported")
        XCTAssertEqual(exportSummary.drawingStrokeCount, 1)
        XCTAssertGreaterThan(exportSummary.archiveSizeBytes, 0)

        // Seed destination with an old picture sticky that should be cleaned up on replace
        let oldImageFilename = try destStickyStore.saveImageData(Data([9, 9, 9]), fileExtension: "png")
        let oldNote = StickyNote(
            title: "Old",
            imageFilename: oldImageFilename,
            frame: StickyFrame(x: 10, y: 10, width: 200, height: 160)
        )
        destStickyStore.saveImmediately([oldNote])

        let contents = try BackupArchive.readBackup(from: archiveURL)
        XCTAssertEqual(contents.manifest?.formatVersion, BackupManifest.currentFormatVersion)
        XCTAssertEqual(contents.manifest?.appVersion, "1.4.0")
        XCTAssertEqual(contents.notes.count, 2)
        XCTAssertEqual(contents.strokes.count, 1)
        XCTAssertEqual(contents.images.count, 1)
        XCTAssertEqual(contents.referenceCanvasFrame, refFrame)

        let result = try BackupArchive.applyImport(
            contents: contents,
            mode: .replace,
            existingNotes: [oldNote],
            existingStrokes: [],
            existingReferenceCanvasFrame: nil,
            stickyStore: destStickyStore,
            drawingStore: destDrawingStore
        )

        XCTAssertEqual(result.notes.count, 2)
        XCTAssertEqual(result.strokes, [stroke])
        XCTAssertEqual(result.importedPictureCount, 1)
        XCTAssertEqual(result.referenceCanvasFrame, refFrame)

        let importedPicNote = try XCTUnwrap(result.notes.first(where: { $0.title == "Diagram" }))
        let importedPicName = try XCTUnwrap(importedPicNote.imageFilename)
        let importedPicData = try Data(contentsOf: destStickyStore.imageURL(for: importedPicName))
        XCTAssertEqual(importedPicData, pngBytes)

        // Old unreferenced image should have been removed after replace
        XCTAssertFalse(FileManager.default.fileExists(atPath: destStickyStore.imageURL(for: oldImageFilename).path))

        // Verify persisted JSON on destination
        XCTAssertEqual(destStickyStore.load()?.count, 2)
        XCTAssertEqual(destDrawingStore.load().count, 1)
    }

    func testBackupImportMergeAvoidsIDAndImageCollisions() throws {
        let dir = tempDir.appendingPathComponent("merge", isDirectory: true)
        let stickyStore = StickyStore(fileURL: dir.appendingPathComponent("stickies.json"))
        let drawingStore = DrawingStore(fileURL: dir.appendingPathComponent("drawings.json"))

        let imgBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02])
        let imgFile = try stickyStore.saveImageData(imgBytes, fileExtension: "png")

        let existingNote = StickyNote(
            title: "Existing",
            body: "Keep me",
            imageFilename: imgFile,
            frame: StickyFrame(x: 50, y: 50, width: 260, height: 220)
        )
        let existingStroke = DrawingStroke(
            points: [DrawingPoint(x: 10, y: 10), DrawingPoint(x: 50, y: 50)],
            color: .yellow,
            lineWidth: 4.0
        )

        let archiveURL = tempDir.appendingPathComponent("self-backup.zip")
        try BackupArchive.exportBackup(
            notes: [existingNote],
            strokes: [existingStroke],
            imagesDirectoryURL: stickyStore.imagesDirectoryURL,
            referenceCanvasFrame: nil,
            appVersion: "1.4.0",
            to: archiveURL
        )

        let contents = try BackupArchive.readBackup(from: archiveURL)
        let result = try BackupArchive.applyImport(
            contents: contents,
            mode: .merge,
            existingNotes: [existingNote],
            existingStrokes: [existingStroke],
            existingReferenceCanvasFrame: NSRect(x: 0, y: 0, width: 1800, height: 1169),
            stickyStore: stickyStore,
            drawingStore: drawingStore
        )

        XCTAssertEqual(result.notes.count, 2)
        XCTAssertNotEqual(result.notes[0].id, result.notes[1].id, "Merged duplicate note ID must be regenerated")
        XCTAssertNotEqual(result.notes[0].imageFilename, result.notes[1].imageFilename, "Merged image must get a distinct filename")
        XCTAssertEqual(result.strokes.count, 2)
        XCTAssertNotEqual(result.strokes[0].id, result.strokes[1].id, "Merged duplicate stroke ID must be regenerated")
        XCTAssertEqual(result.referenceCanvasFrame, NSRect(x: 0, y: 0, width: 1800, height: 1169))
    }

    func testBackupImportRejectsInvalidZip() throws {
        let bogusFile = tempDir.appendingPathComponent("not-a-backup.zip")
        try Data("hello world".utf8).write(to: bogusFile)

        XCTAssertThrowsError(try BackupArchive.readBackup(from: bogusFile))
    }
}
