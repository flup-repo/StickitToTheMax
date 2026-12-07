import AppKit
import Carbon.HIToolbox
import ServiceManagement
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, StickyWindowControllerDelegate, DrawingCanvasOverlayDelegate, DrawingToolbarDelegate, UpdateManagerDelegate, SettingsWindowControllerDelegate {
    private let store: StickyStore
    private let drawingStore: DrawingStore
    private let updateManager: UpdateManager
    private var settingsWindowController: SettingsWindowController?
    private var lastBackupMessage: String?
    private var statusItem: NSStatusItem?
    private var controllers: [UUID: StickyWindowController] = [:]
    private var notes: [StickyNote] = []
    private var stickiesVisible = true

    // Wallpaper drawing & multi-monitor layout state
    private static let referenceCanvasDefaultsKey = "StickitToTheMax.referenceCanvasFrame"
    private static let agentBridgeEnabledDefaultsKey = "StickitToTheMax.agentBridgeEnabled"
    private let drawingCanvas = DrawingCanvasOverlay()
    private let drawingToolbar = DrawingToolbarWindow()
    private var displayTransform: CanvasTransform = .identity
    private var referenceCanvasFrame: NSRect?
    private var screenRefreshWorkItems: [DispatchWorkItem] = []
    private var drawHotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var agentIPCServer: AgentIPCServer?
    private lazy var agentRouter = WorkspaceCommandRouter(backend: self)

    // Multi-selection & group drag/resize state
    private var selectedIDs: Set<UUID> = []
    private var activeGroupFrames: [UUID: NSRect] = [:]
    private var activeGroupCanonicalFrames: [UUID: NSRect] = [:]
    private var activeGroupResizedCanonicalFrames: [UUID: NSRect] = [:]
    private let marqueeOverlay = MarqueeSelectionOverlay()
    private var marqueeAnchor: NSPoint?
    private var marqueeBaseSelection: Set<UUID> = []
    private var globalMouseMonitor: Any?
    private var localMouseUpMonitor: Any?

    override init() {
        self.store = StickyStore()
        self.drawingStore = DrawingStore()
        self.updateManager = UpdateManager()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        drawingCanvas.delegate = self
        drawingToolbar.toolbarDelegate = self
        updateManager.delegate = self

        setupEditMenu()
        setupStatusItem()
        observeScreenAndPowerChanges()
        loadInitialState()
        scheduleDisplayTransformRefreshes(delays: [0.4, 1.5])
        installDesktopMarqueeMonitor()
        registerDrawingHotKey()
        startAgentBridgeIfEnabled()
        updateManager.startIfAutoCheckEnabled()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopAgentBridge()
        cancelScheduledDisplayRefreshes()
        unregisterDrawingHotKey()
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseUpMonitor {
            NSEvent.removeMonitor(localMouseUpMonitor)
            self.localMouseUpMonitor = nil
        }
        store.saveImmediately(notes)
        drawingStore.saveImmediately(drawingCanvas.strokes)
    }

    // MARK: - Edit Menu (enables Cmd+C/V/X/A/Z in LSUIElement accessory apps)

    private func setupEditMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "StickitToTheMax")
        let settingsMenuItem = NSMenuItem(title: "Settings…", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsMenuItem.target = self
        appMenu.addItem(settingsMenuItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }

    // MARK: - Menu Bar

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "StickitToTheMax")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "StickitToTheMax — Wallpaper Stickies"
        }
        statusItem = item
        rebuildStatusMenu()
    }

    private func rebuildStatusMenu() {
        let menu = NSMenu()
        menu.delegate = self

        let header = NSMenuItem(title: "StickitToTheMax v\(updateManager.currentVersionString)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let newStickyItem = NSMenuItem(title: "New Sticky", action: #selector(handleNewDefaultSticky), keyEquivalent: "n")
        newStickyItem.target = self
        menu.addItem(newStickyItem)

        let newPictureItem = NSMenuItem(title: "New Picture Sticky…", action: #selector(handleNewPictureSticky), keyEquivalent: "i")
        newPictureItem.target = self
        menu.addItem(newPictureItem)

        let pastePictureItem = NSMenuItem(title: "Paste Picture Sticky", action: #selector(handlePastePictureSticky), keyEquivalent: "")
        pastePictureItem.target = self
        pastePictureItem.isEnabled = clipboardHasImage()
        menu.addItem(pastePictureItem)

        let presetRoot = NSMenuItem(title: "New with Category", action: nil, keyEquivalent: "")
        let presetMenu = NSMenu()
        for preset in StickyPreset.defaults {
            let item = NSMenuItem(
                title: "\(preset.title) (\(preset.color.displayName))",
                action: #selector(handleNewPresetSticky(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = preset
            presetMenu.addItem(item)
        }
        presetRoot.submenu = presetMenu
        menu.addItem(presetRoot)

        menu.addItem(.separator())

        let drawItem = NSMenuItem(
            title: drawingCanvas.isDrawingMode ? "Exit Drawing Mode" : "Draw on Wallpaper",
            action: #selector(handleToggleDrawingMode),
            keyEquivalent: "d"
        )
        drawItem.keyEquivalentModifierMask = [.option, .shift]
        drawItem.target = self
        drawItem.state = drawingCanvas.isDrawingMode ? .on : .off
        menu.addItem(drawItem)

        if !drawingCanvas.strokes.isEmpty {
            if !drawingCanvas.isDrawingMode {
                let selectDrawingsItem = NSMenuItem(
                    title: "Select & Move Drawings",
                    action: #selector(handleSelectDrawingsMode),
                    keyEquivalent: ""
                )
                selectDrawingsItem.target = self
                menu.addItem(selectDrawingsItem)
            }
            let clearDrawingsItem = NSMenuItem(
                title: "Clear All Drawings (\(drawingCanvas.strokes.count))",
                action: #selector(handleClearAllDrawings),
                keyEquivalent: ""
            )
            clearDrawingsItem.target = self
            menu.addItem(clearDrawingsItem)
        }

        menu.addItem(.separator())

        if notes.isEmpty {
            let emptyItem = NSMenuItem(title: "No stickies on wallpaper", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            let activeCount = notes.filter { !$0.isDone }.count
            let doneCount = notes.count - activeCount
            let summaryTitle = doneCount > 0
                ? "Stickies: \(activeCount) active, \(doneCount) done"
                : "Stickies: \(activeCount) active"
            let summaryItem = NSMenuItem(title: summaryTitle, action: nil, keyEquivalent: "")
            summaryItem.isEnabled = false
            menu.addItem(summaryItem)

            if doneCount > 0 {
                let clearDoneItem = NSMenuItem(
                    title: "Delete All Done Stickies (\(doneCount))",
                    action: #selector(handleDeleteAllDone),
                    keyEquivalent: ""
                )
                clearDoneItem.target = self
                menu.addItem(clearDoneItem)
            }
        }

        menu.addItem(.separator())

        let toggleVisibilityItem = NSMenuItem(
            title: stickiesVisible ? "Hide All Stickies" : "Show All Stickies",
            action: #selector(handleToggleVisibility),
            keyEquivalent: ""
        )
        toggleVisibilityItem.target = self
        menu.addItem(toggleVisibilityItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "Quit StickitToTheMax", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        refreshSettingsWindow()
    }

    func menuWillOpen(_ menu: NSMenu) {
        if let pasteItem = menu.items.first(where: { $0.action == #selector(handlePastePictureSticky) }) {
            pasteItem.isEnabled = clipboardHasImage()
        }
        refreshSettingsWindow()
    }

    // MARK: - Selection Management

    private func updateSelection(_ newSelection: Set<UUID>) {
        guard newSelection != selectedIDs else { return }
        selectedIDs = newSelection
        for (id, controller) in controllers {
            controller.setSelected(selectedIDs.contains(id))
        }
    }

    private func clearSelection() {
        updateSelection([])
    }

    private func targetIDs(for initiatorID: UUID) -> [UUID] {
        if selectedIDs.contains(initiatorID), selectedIDs.count > 1 {
            return Array(selectedIDs)
        }
        return [initiatorID]
    }

    // MARK: - Desktop Marquee Selection

    private func installDesktopMarqueeMonitor() {
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            if Thread.isMainThread {
                self?.handleGlobalMouseEvent(event)
            } else {
                DispatchQueue.main.async {
                    self?.handleGlobalMouseEvent(event)
                }
            }
        }

        localMouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            self?.finishMarqueeIfActive()
            return event
        }
    }

    private func finishMarqueeIfActive() {
        if marqueeAnchor != nil {
            marqueeAnchor = nil
            marqueeBaseSelection = []
            marqueeOverlay.hide()
        }
    }

    private func handleGlobalMouseEvent(_ event: NSEvent) {
        guard stickiesVisible, !drawingCanvas.isDrawingMode else { return }
        let location = NSEvent.mouseLocation

        switch event.type {
        case .leftMouseDown:
            // Ignore clicks over any sticky or over any normal app window
            let isOverSticky = controllers.values.contains { controller in
                controller.window?.frame.contains(location) == true
            }
            if isOverSticky || DesktopHitTest.isPointOverNormalWindow(location) {
                finishMarqueeIfActive()
                return
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let isCommandHeld = flags.contains(.command)
            marqueeAnchor = location
            marqueeBaseSelection = isCommandHeld ? selectedIDs : []
            if !isCommandHeld && !selectedIDs.isEmpty {
                clearSelection()
            }

        case .leftMouseDragged:
            guard let anchor = marqueeAnchor else { return }
            if (NSEvent.pressedMouseButtons & 1) == 0 {
                finishMarqueeIfActive()
                return
            }

            let dx = abs(location.x - anchor.x)
            let dy = abs(location.y - anchor.y)
            guard dx > 4 || dy > 4 else { return }

            let rect = NSRect(
                x: min(anchor.x, location.x),
                y: min(anchor.y, location.y),
                width: dx,
                height: dy
            )
            marqueeOverlay.update(screenRect: rect)

            var hitIDs = marqueeBaseSelection
            for (id, controller) in controllers {
                if let frame = controller.window?.frame, frame.intersects(rect) {
                    hitIDs.insert(id)
                }
            }
            updateSelection(hitIDs)

        case .leftMouseUp:
            finishMarqueeIfActive()

        default:
            break
        }
    }

    // MARK: - Loading & Lifecycle

    private func loadInitialState() {
        referenceCanvasFrame = loadSavedReferenceCanvasFrame()

        if let saved = store.load() {
            notes = saved
        } else {
            notes = makeStarterNotes()
            store.saveImmediately(notes)
        }

        var savedStrokes = drawingStore.load()
        displayTransform = computeDisplayTransform(notes: notes, strokes: savedStrokes)

        // Auto-heal legacy layouts corrupted by un-clamped display-to-canonical inversion
        // (where persisted stickies exceed StickyNote.maxSize).
        if CanvasTransform.hasCorruptedOversizedNotes(notes), !displayTransform.isIdentity {
            let baked = CanvasTransform.bake(transform: displayTransform, notes: notes, strokes: savedStrokes)
            notes = baked.notes
            savedStrokes = baked.strokes
            store.saveImmediately(notes)
            drawingStore.saveImmediately(savedStrokes)
            displayTransform = computeDisplayTransform(notes: notes, strokes: savedStrokes)
        }

        updateReferenceCanvasFrameIfIdentity(notes: notes, strokes: savedStrokes)
        let clampBounds = displayTransform.isIdentity ? nil : referenceCanvasFrame

        for note in notes {
            spawnController(for: note, focus: false)
        }
        drawingCanvas.canonicalClampBounds = clampBounds
        drawingCanvas.displayTransform = displayTransform
        drawingCanvas.setStrokes(savedStrokes)
        rebuildStatusMenu()
    }

    private func makeStarterNotes() -> [StickyNote] {
        let screenFrame = (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 36
        let width = CGFloat(StickyNote.defaultWidth)
        let height = CGFloat(StickyNote.defaultHeight)

        let workFrame = StickyFrame(rect: NSRect(
            x: screenFrame.maxX - width - margin,
            y: screenFrame.maxY - height - margin,
            width: width,
            height: height
        ))

        let personalFrame = StickyFrame(rect: NSRect(
            x: screenFrame.maxX - width - margin,
            y: screenFrame.maxY - (height * 2) - margin - 20,
            width: width,
            height: height
        ))

        return [
            StickyNote(
                title: "Work",
                body: "• Review project priorities\n• Reply to team updates\n• Prepare sprint notes",
                color: .blue,
                frame: workFrame
            ),
            StickyNote(
                title: "Personal",
                body: "• Groceries & errands\n• Evening workout\n• Click ✓ above to cross off when done!",
                color: .yellow,
                frame: personalFrame
            ),
        ]
    }

    private func spawnController(for note: StickyNote, focus: Bool) {
        let image: NSImage?
        if let filename = note.imageFilename {
            image = NSImage(contentsOf: store.imageURL(for: filename))
        } else {
            image = nil
        }
        let controller = StickyWindowController(note: note, image: image)
        controller.delegate = self
        controller.canonicalClampBounds = displayTransform.isIdentity ? nil : referenceCanvasFrame
        controllers[note.id] = controller
        controller.applyDisplayTransform(displayTransform)
        if stickiesVisible {
            controller.showOnDesktop(focus: focus)
        }
    }

    private func nextPlacementFrame(near reference: StickyNote? = nil) -> StickyFrame {
        let screenFrame = (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let canonicalWidth = CGFloat(StickyNote.defaultWidth)
        let canonicalHeight = CGFloat(StickyNote.defaultHeight)
        let displayWidth = max(120, canonicalWidth * displayTransform.scale)
        let displayHeight = max(90, canonicalHeight * displayTransform.scale)

        var origin: NSPoint
        if let ref = reference {
            let refDisplay = displayTransform.apply(to: ref.frame.nsRect)
            origin = NSPoint(x: refDisplay.origin.x - 28, y: refDisplay.origin.y - 28)
        } else {
            let offset = CGFloat(notes.count % 8) * 26
            origin = NSPoint(
                x: screenFrame.maxX - displayWidth - 48 - offset,
                y: screenFrame.maxY - displayHeight - 48 - offset
            )
        }

        origin.x = min(max(origin.x, screenFrame.minX + 16), screenFrame.maxX - displayWidth - 16)
        origin.y = min(max(origin.y, screenFrame.minY + 16), screenFrame.maxY - displayHeight - 16)

        let displayCenter = NSPoint(x: origin.x + displayWidth * 0.5, y: origin.y + displayHeight * 0.5)
        let canonicalCenter = displayTransform.invert(displayCenter)
        var canonicalRect = NSRect(
            x: canonicalCenter.x - canonicalWidth * 0.5,
            y: canonicalCenter.y - canonicalHeight * 0.5,
            width: canonicalWidth,
            height: canonicalHeight
        )
        if !displayTransform.isIdentity, let refBounds = referenceCanvasFrame {
            canonicalRect = CanvasTransform.clampRect(canonicalRect, inside: refBounds)
        }
        return StickyFrame(rect: canonicalRect)
    }

    private func createSticky(title: String, color: StickyColor, near reference: StickyNote? = nil) {
        let frame = nextPlacementFrame(near: reference)
        let note = StickyNote(title: title, body: "", color: color, frame: frame)
        notes.append(note)
        stickiesVisible = true
        clearSelection()
        spawnController(for: note, focus: true)
        store.saveImmediately(notes)
        rebuildStatusMenu()
    }

    private func createPictureSticky(image: NSImage, filename: String, title: String) {
        let screenFrame = (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let canonicalSize = StickyGeometry.initialImageStickySize(imageSize: image.size)
        let displayWidth = max(120, canonicalSize.width * displayTransform.scale)
        let displayHeight = max(90, canonicalSize.height * displayTransform.scale)
        let offset = CGFloat(notes.count % 8) * 26
        var origin = NSPoint(
            x: screenFrame.midX - displayWidth / 2 + offset,
            y: screenFrame.midY - displayHeight / 2 - offset
        )
        origin.x = min(max(origin.x, screenFrame.minX + 16), screenFrame.maxX - displayWidth - 16)
        origin.y = min(max(origin.y, screenFrame.minY + 16), screenFrame.maxY - displayHeight - 16)

        let displayCenter = NSPoint(x: origin.x + displayWidth * 0.5, y: origin.y + displayHeight * 0.5)
        let canonicalCenter = displayTransform.invert(displayCenter)
        var canonicalRect = NSRect(
            x: canonicalCenter.x - canonicalSize.width * 0.5,
            y: canonicalCenter.y - canonicalSize.height * 0.5,
            width: canonicalSize.width,
            height: canonicalSize.height
        )
        if !displayTransform.isIdentity, let refBounds = referenceCanvasFrame {
            canonicalRect = CanvasTransform.clampRect(canonicalRect, inside: refBounds)
        }
        let note = StickyNote(
            title: title,
            body: "",
            color: .yellow,
            imageFilename: filename,
            frame: StickyFrame(rect: canonicalRect)
        )
        notes.append(note)
        stickiesVisible = true
        clearSelection()
        spawnController(for: note, focus: false)
        store.saveImmediately(notes)
        rebuildStatusMenu()
    }

    private func removeSticky(id: UUID) {
        selectedIDs.remove(id)
        if let removed = notes.first(where: { $0.id == id }) {
            store.deleteImage(filename: removed.imageFilename)
        }
        if let controller = controllers.removeValue(forKey: id) {
            controller.window?.orderOut(nil)
            controller.close()
        }
        notes.removeAll { $0.id == id }
        store.saveImmediately(notes)
        rebuildStatusMenu()
    }

    // MARK: - Screen & Power Changes

    private func observeScreenAndPowerChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemWillPowerOff),
            name: NSWorkspace.willPowerOffNotification,
            object: nil
        )
    }

    @objc private func handleScreenParametersChanged() {
        setScreenTransitionActive(true)
        refreshDisplayTransform()
        // macOS WindowServer sometimes finishes repositioning/resizing windows slightly after
        // didChangeScreenParametersNotification fires; re-apply to lock alignment.
        scheduleDisplayTransformRefreshes(delays: [0.15, 0.45, 1.2])
    }

    @objc private func handleSystemDidWake() {
        setScreenTransitionActive(true)
        refreshDisplayTransform()
        scheduleDisplayTransformRefreshes(delays: [0.25, 0.7, 1.5])
    }

    @objc private func handleSystemWillPowerOff() {
        store.saveImmediately(notes)
        drawingStore.saveImmediately(drawingCanvas.strokes)
    }

    private func setScreenTransitionActive(_ active: Bool) {
        for controller in controllers.values {
            controller.isScreenTransitionActive = active
        }
    }

    private func cancelScheduledDisplayRefreshes() {
        for item in screenRefreshWorkItems {
            item.cancel()
        }
        screenRefreshWorkItems.removeAll()
    }

    private func scheduleDisplayTransformRefreshes(delays: [TimeInterval]) {
        cancelScheduledDisplayRefreshes()
        let lastIndex = delays.count - 1
        for (idx, delay) in delays.enumerated() {
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.refreshDisplayTransform()
                if idx == lastIndex {
                    self.setScreenTransitionActive(false)
                }
            }
            screenRefreshWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func computeDisplayTransform(notes: [StickyNote], strokes: [DrawingStroke]) -> CanvasTransform {
        let screens = NSScreen.screens
        guard let fallback = screens.first ?? NSScreen.main else { return .identity }
        return CanvasTransform.fit(
            notes: notes,
            strokes: strokes,
            screenFrames: screens.map(\.frame),
            visibleScreenFrames: screens.map(\.visibleFrame),
            fallbackVisibleFrame: fallback.visibleFrame
        )
    }

    private func loadSavedReferenceCanvasFrame() -> NSRect? {
        guard let raw = UserDefaults.standard.string(forKey: Self.referenceCanvasDefaultsKey) else {
            return nil
        }
        let rect = NSRectFromString(raw)
        return (rect.width > 100 && rect.height > 100) ? rect : nil
    }

    private func saveReferenceCanvasFrame(_ rect: NSRect) {
        referenceCanvasFrame = rect
        UserDefaults.standard.set(NSStringFromRect(rect), forKey: Self.referenceCanvasDefaultsKey)
    }

    private func updateReferenceCanvasFrameIfIdentity(notes: [StickyNote], strokes: [DrawingStroke]) {
        guard displayTransform.isIdentity else { return }
        let screens = NSScreen.screens.map(\.frame)
        guard !screens.isEmpty else { return }

        let targetBounds: NSRect
        if let content = CanvasTransform.contentBounds(notes: notes, strokes: strokes) {
            let matching = screens.filter { $0.insetBy(dx: -16, dy: -16).intersects(content) }
            let source = matching.isEmpty ? screens : matching
            targetBounds = source.reduce(NSRect.zero) { partial, rect in
                partial.isEmpty ? rect : partial.union(rect)
            }
        } else {
            targetBounds = screens[0]
        }

        if targetBounds.width > 100, targetBounds.height > 100, referenceCanvasFrame != targetBounds {
            saveReferenceCanvasFrame(targetBounds)
        }
    }

    /// Maps the canonical layout (stickies + drawings together) uniformly onto the current
    /// monitor setup without destructively overwriting saved positions. Switching back to a
    /// larger monitor restores the exact original layout.
    private func refreshDisplayTransform() {
        let nextTransform = computeDisplayTransform(notes: notes, strokes: drawingCanvas.strokes)
        let transformChanged = nextTransform != displayTransform
        displayTransform = nextTransform
        updateReferenceCanvasFrameIfIdentity(notes: notes, strokes: drawingCanvas.strokes)
        let clampBounds = nextTransform.isIdentity ? nil : referenceCanvasFrame

        drawingCanvas.canonicalClampBounds = clampBounds
        drawingCanvas.syncFrameToScreens()
        drawingCanvas.displayTransform = nextTransform
        if !drawingCanvas.isDrawingMode {
            drawingCanvas.setVisible(stickiesVisible)
        }
        for controller in controllers.values {
            controller.canonicalClampBounds = clampBounds
            controller.applyDisplayTransform(nextTransform)
            if stickiesVisible {
                controller.showOnDesktop(focus: false)
            }
        }
        if transformChanged {
            rebuildStatusMenu()
        }
    }

    @objc private func handleResetLayoutScale() {
        guard !displayTransform.isIdentity else { return }
        let baked = CanvasTransform.bake(
            transform: displayTransform,
            notes: notes,
            strokes: drawingCanvas.strokes
        )
        notes = baked.notes
        for note in notes {
            controllers[note.id]?.replaceNote(note)
        }
        drawingCanvas.setStrokes(baked.strokes)
        store.saveImmediately(notes)
        drawingStore.saveImmediately(baked.strokes)
        refreshDisplayTransform()
        rebuildStatusMenu()
    }

    // MARK: - Menu Actions

    @objc private func handleNewDefaultSticky() {
        createSticky(title: "", color: .yellow)
    }

    @objc private func handleNewPictureSticky() {
        setDrawingMode(false)
        NSApp.activate(ignoringOtherApps: true)

        let panel = NSOpenPanel()
        panel.title = "Choose a Picture for Your Sticky"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let image = NSImage(contentsOf: url) else { return }

        do {
            let filename = try store.importImage(from: url)
            let title = url.deletingPathExtension().lastPathComponent
            createPictureSticky(image: image, filename: filename, title: title)
        } catch {
            NSLog("StickitToTheMax: Failed to import image: %@", error.localizedDescription)
        }
    }

    private func clipboardHasImage() -> Bool {
        NSPasteboard.general.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    @objc private func handlePastePictureSticky() {
        guard let images = NSPasteboard.general.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
              let image = images.first,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let pngData = rep.representation(using: .png, properties: [:]) else {
            return
        }
        setDrawingMode(false)
        do {
            let filename = try store.saveImageData(pngData, fileExtension: "png")
            createPictureSticky(image: image, filename: filename, title: "Picture")
        } catch {
            NSLog("StickitToTheMax: Failed to save pasted image: %@", error.localizedDescription)
        }
    }

    @objc private func handleToggleDrawingMode() {
        setDrawingMode(!drawingCanvas.isDrawingMode)
    }

    @objc private func handleSelectDrawingsMode() {
        setDrawingMode(true, initialTool: .select)
    }

    // MARK: - Global Hotkey (Option + Shift + D)

    private func registerDrawingHotKey() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return noErr }
                let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    delegate.handleToggleDrawingMode()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &hotKeyHandlerRef
        )
        guard status == noErr else { return }

        let hotKeyID = EventHotKeyID(signature: 0x53544D58, id: 1) // "STMX"
        RegisterEventHotKey(
            UInt32(kVK_ANSI_D),
            UInt32(optionKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &drawHotKeyRef
        )
    }

    private func unregisterDrawingHotKey() {
        if let drawHotKeyRef {
            UnregisterEventHotKey(drawHotKeyRef)
            self.drawHotKeyRef = nil
        }
        if let hotKeyHandlerRef {
            RemoveEventHandler(hotKeyHandlerRef)
            self.hotKeyHandlerRef = nil
        }
    }

    @objc private func handleClearAllDrawings() {
        drawingCanvas.clearAll()
        syncDrawingToolbarState()
        rebuildStatusMenu()
    }

    private func setDrawingMode(_ enabled: Bool, initialTool: DrawingTool? = nil) {
        if enabled {
            if !stickiesVisible {
                stickiesVisible = true
                for controller in controllers.values {
                    controller.showOnDesktop(focus: false)
                }
            }
            clearSelection()
            finishMarqueeIfActive()
            if let initialTool {
                drawingCanvas.tool = initialTool
            }
            drawingCanvas.isDrawingMode = true
            syncDrawingToolbarState()
            drawingToolbar.showCenteredNearTop()
        } else {
            drawingCanvas.isDrawingMode = false
            drawingToolbar.orderOut(nil)
        }
        rebuildStatusMenu()
    }

    private func syncDrawingToolbarState() {
        drawingToolbar.updateState(
            tool: drawingCanvas.tool,
            color: drawingCanvas.penColor,
            lineWidth: drawingCanvas.lineWidth,
            canUndo: drawingCanvas.canUndo,
            hasStrokes: !drawingCanvas.strokes.isEmpty,
            selectedCount: drawingCanvas.selectedStrokeIDs.count
        )
    }

    @objc private func handleNewPresetSticky(_ sender: NSMenuItem) {
        guard let preset = sender.representedObject as? StickyPreset else { return }
        createSticky(title: preset.title, color: preset.color)
    }

    @objc private func handleDeleteAllDone() {
        let doneIDs = notes.filter(\.isDone).map(\.id)
        for id in doneIDs {
            selectedIDs.remove(id)
            if let controller = controllers.removeValue(forKey: id) {
                controller.window?.orderOut(nil)
                controller.close()
            }
        }
        notes.removeAll(where: \.isDone)
        store.saveImmediately(notes)
        rebuildStatusMenu()
    }

    @objc private func handleOpenSettings() {
        openSettings(section: nil)
    }

    private func openSettings(section: SettingsSection?) {
        if settingsWindowController == nil {
            let controller = SettingsWindowController(state: currentSettingsState())
            controller.delegate = self
            settingsWindowController = controller
        } else {
            settingsWindowController?.update(state: currentSettingsState())
        }
        settingsWindowController?.present(section: section)
    }

    private func currentSettingsState() -> SettingsViewState {
        let activeCount = notes.filter { !$0.isDone }.count
        let doneCount = notes.count - activeCount
        let pictureCount = notes.filter(\.isImageSticky).count
        return SettingsViewState(
            appVersion: updateManager.currentVersionString,
            launchAtLoginStatus: SMAppService.mainApp.status,
            stickiesVisible: stickiesVisible,
            displayScale: displayTransform.scale,
            isDisplayScaleIdentity: displayTransform.isIdentity,
            totalStickyCount: notes.count,
            activeStickyCount: activeCount,
            doneStickyCount: doneCount,
            pictureStickyCount: pictureCount,
            drawingStrokeCount: drawingCanvas.strokes.count,
            autoCheckUpdates: updateManager.isAutoCheckEnabled,
            updateStatus: updateManager.status,
            lastBackupMessage: lastBackupMessage,
            agentBridgeEnabled: isAgentBridgeEnabled,
            agentBridgeListening: agentIPCServer?.isListening ?? false,
            mcpConfigJSON: MCPConfigHelper.mcpConfigJSON(),
            agentSocketPath: AgentIPCPaths.defaultSocketURL.path
        )
    }

    private func refreshSettingsWindow() {
        settingsWindowController?.update(state: currentSettingsState())
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                } else {
                    try service.register()
                }
            } else {
                try service.unregister()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Could not update Launch at Login"
            alert.informativeText = "\(error.localizedDescription)\n\nMake sure you are running StickitToTheMax.app (ideally from /Applications)."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Open Login Items")
            alert.addButton(withTitle: "OK")
            if alert.runModal() == .alertFirstButtonReturn {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
        refreshSettingsWindow()
    }

    private func setStickiesVisibility(_ visible: Bool) {
        guard stickiesVisible != visible else { return }
        stickiesVisible = visible
        if !stickiesVisible {
            setDrawingMode(false)
            clearSelection()
            marqueeOverlay.hide()
        }
        drawingCanvas.setVisible(stickiesVisible)
        for controller in controllers.values {
            if stickiesVisible {
                controller.showOnDesktop(focus: false)
            } else {
                controller.window?.orderOut(nil)
            }
        }
        rebuildStatusMenu()
    }

    // MARK: - Backup Export & Import

    private func handleExportBackup() {
        store.saveImmediately(notes)
        drawingStore.saveImmediately(drawingCanvas.strokes)

        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.title = "Export StickitToTheMax Backup"
        panel.message = "Choose where to save your stickies, pictures, and drawings."
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = BackupArchive.defaultBackupFilename()
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        do {
            let summary = try BackupArchive.exportBackup(
                notes: notes,
                strokes: drawingCanvas.strokes,
                imagesDirectoryURL: store.imagesDirectoryURL,
                referenceCanvasFrame: referenceCanvasFrame,
                appVersion: updateManager.currentVersionString,
                to: destinationURL
            )
            let sizeText = ByteCountFormatter.string(fromByteCount: summary.archiveSizeBytes, countStyle: .file)
            let details = "\(summary.stickyCount) \(summary.stickyCount == 1 ? "sticky" : "stickies"), \(summary.pictureCount) \(summary.pictureCount == 1 ? "picture" : "pictures"), and \(summary.drawingStrokeCount) \(summary.drawingStrokeCount == 1 ? "drawing stroke" : "drawing strokes") (\(sizeText))"
            lastBackupMessage = "Last export: \(destinationURL.lastPathComponent) — \(details)."
            refreshSettingsWindow()

            let alert = NSAlert()
            alert.messageText = "Backup Exported"
            alert.informativeText = "Saved \(details) to \(destinationURL.lastPathComponent)."
            alert.alertStyle = .informational
            alert.addButton(withTitle: "Show in Finder")
            alert.addButton(withTitle: "OK")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Export Failed"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    private func handleImportBackup() {
        setDrawingMode(false)
        NSApp.activate(ignoringOtherApps: true)

        let panel = NSOpenPanel()
        panel.title = "Import StickitToTheMax Backup"
        panel.message = "Select a StickitToTheMax .zip backup archive exported from another computer."
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, let archiveURL = panel.url else { return }

        let contents: BackupContents
        do {
            contents = try BackupArchive.readBackup(from: archiveURL)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Import Failed"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }

        let summaryLine = "\(contents.notes.count) \(contents.notes.count == 1 ? "sticky" : "stickies"), \(contents.images.count) \(contents.images.count == 1 ? "picture" : "pictures"), and \(contents.strokes.count) \(contents.strokes.count == 1 ? "drawing stroke" : "drawing strokes")"

        let mode: BackupImportMode
        if notes.isEmpty && drawingCanvas.strokes.isEmpty {
            mode = .replace
        } else {
            let alert = NSAlert()
            alert.messageText = "Import Backup?"
            alert.informativeText = "\(archiveURL.lastPathComponent) contains \(summaryLine).\n\nWould you like to replace your current workspace or merge the imported content into it?"
            alert.alertStyle = .informational
            alert.addButton(withTitle: "Replace Current")
            alert.addButton(withTitle: "Merge")
            alert.addButton(withTitle: "Cancel")

            let response = alert.runModal()
            switch response {
            case .alertFirstButtonReturn:
                mode = .replace
            case .alertSecondButtonReturn:
                mode = .merge
            default:
                return
            }
        }

        do {
            let result = try BackupArchive.applyImport(
                contents: contents,
                mode: mode,
                existingNotes: notes,
                existingStrokes: drawingCanvas.strokes,
                existingReferenceCanvasFrame: referenceCanvasFrame,
                stickyStore: store,
                drawingStore: drawingStore
            )
            reloadWorkspaceAfterImport(result)
            let modeLabel = mode == .replace ? "Replaced workspace with" : "Merged"
            lastBackupMessage = "\(modeLabel) \(archiveURL.lastPathComponent) (\(summaryLine))."
            refreshSettingsWindow()

            let doneAlert = NSAlert()
            doneAlert.messageText = "Backup Imported"
            doneAlert.informativeText = "\(modeLabel) \(summaryLine)."
            doneAlert.alertStyle = .informational
            doneAlert.addButton(withTitle: "OK")
            doneAlert.runModal()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Import Failed"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    private func reloadWorkspaceAfterImport(_ result: BackupImportResult) {
        clearSelection()
        finishMarqueeIfActive()

        for controller in controllers.values {
            controller.window?.orderOut(nil)
            controller.close()
        }
        controllers.removeAll()

        notes = result.notes
        if let importedRef = result.referenceCanvasFrame, importedRef.width > 100, importedRef.height > 100 {
            saveReferenceCanvasFrame(importedRef)
        } else {
            referenceCanvasFrame = nil
            UserDefaults.standard.removeObject(forKey: Self.referenceCanvasDefaultsKey)
        }

        stickiesVisible = true
        displayTransform = computeDisplayTransform(notes: notes, strokes: result.strokes)
        updateReferenceCanvasFrameIfIdentity(notes: notes, strokes: result.strokes)
        let clampBounds = displayTransform.isIdentity ? nil : referenceCanvasFrame

        for note in notes {
            spawnController(for: note, focus: false)
        }
        drawingCanvas.canonicalClampBounds = clampBounds
        drawingCanvas.syncFrameToScreens()
        drawingCanvas.displayTransform = displayTransform
        drawingCanvas.setStrokes(result.strokes)
        drawingCanvas.setVisible(true)
        rebuildStatusMenu()
    }

    @objc private func handleToggleVisibility() {
        setStickiesVisibility(!stickiesVisible)
    }

    @objc private func handleQuit() {
        store.saveImmediately(notes)
        drawingStore.saveImmediately(drawingCanvas.strokes)
        NSApp.terminate(nil)
    }

    // MARK: - SettingsWindowControllerDelegate

    func settingsDidToggleLaunchAtLogin(_ enabled: Bool) {
        setLaunchAtLogin(enabled)
    }

    func settingsDidRequestOpenLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func settingsDidToggleStickiesVisible(_ visible: Bool) {
        setStickiesVisibility(visible)
    }

    func settingsDidRequestResetLayoutScale() {
        handleResetLayoutScale()
    }

    func settingsDidRequestExportBackup() {
        handleExportBackup()
    }

    func settingsDidRequestImportBackup() {
        handleImportBackup()
    }

    func settingsDidRequestDeleteDoneStickies() {
        handleDeleteAllDone()
    }

    func settingsDidRequestClearAllDrawings() {
        handleClearAllDrawings()
    }

    func settingsDidToggleAutoCheckUpdates(_ enabled: Bool) {
        updateManager.isAutoCheckEnabled = enabled
        refreshSettingsWindow()
    }

    func settingsDidRequestCheckForUpdates() {
        updateManager.checkForUpdates(userInitiated: true)
    }

    func settingsDidToggleAgentBridge(_ enabled: Bool) {
        isAgentBridgeEnabled = enabled
        if enabled {
            startAgentBridgeIfEnabled()
        } else {
            stopAgentBridge()
        }
        refreshSettingsWindow()
    }

    func settingsDidCopyMCPConfig() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(MCPConfigHelper.mcpConfigJSON(), forType: .string)
    }

    // MARK: - StickyWindowControllerDelegate

    func stickyControllerDidUpdate(_ note: StickyNote) {
        if let index = notes.firstIndex(where: { $0.id == note.id }) {
            let doneChanged = notes[index].isDone != note.isDone
            let colorChanged = notes[index].color != note.color
            notes[index] = note
            if doneChanged || colorChanged {
                store.saveImmediately(notes)
            } else {
                store.scheduleSave(notes)
            }
            if doneChanged {
                rebuildStatusMenu()
            }
        }
    }

    func stickyControllerDidCommitFrame(_ note: StickyNote) {
        if let index = notes.firstIndex(where: { $0.id == note.id }) {
            if notes[index] != note {
                notes[index] = note
                store.saveImmediately(notes)
            }
        }
    }

    func stickyControllerDidRequestNew(near note: StickyNote) {
        createSticky(title: note.title, color: note.color, near: note)
    }

    func stickyControllerDidRequestDelete(_ note: StickyNote) {
        let hasContent = note.isImageSticky || !note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !hasContent {
            removeSticky(id: note.id)
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Delete this sticky?"
        let label = note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled sticky" : "\"\(note.title)\""
        alert.informativeText = "\(label) will be permanently removed from your wallpaper."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")

        if alert.runModal() == .alertFirstButtonReturn {
            removeSticky(id: note.id)
        }
    }

    func stickyControllerDidCommandClick(id: UUID) {
        var next = selectedIDs
        if next.contains(id) {
            next.remove(id)
        } else {
            next.insert(id)
        }
        updateSelection(next)
    }

    func stickyControllerDidPlainClick(id: UUID) {
        if !selectedIDs.contains(id), !selectedIDs.isEmpty {
            clearSelection()
        }
    }

    func stickyControllerDidRequestClearSelection() {
        clearSelection()
    }

    func stickyControllerDidBeginMove(id: UUID) {
        let ids = targetIDs(for: id)
        activeGroupFrames = [:]
        for targetID in ids {
            if let frame = controllers[targetID]?.window?.frame {
                activeGroupFrames[targetID] = frame
            }
        }
    }

    func stickyControllerDidDragMove(deltaX: CGFloat, deltaY: CGFloat) {
        for (id, startFrame) in activeGroupFrames {
            let movedRect = NSRect(
                x: startFrame.origin.x + deltaX,
                y: startFrame.origin.y + deltaY,
                width: startFrame.width,
                height: startFrame.height
            )
            controllers[id]?.setFrameProgrammatically(movedRect)
        }
    }

    func stickyControllerDidEndMove() {
        commitActiveGroupFrames(isResize: false)
    }

    func stickyControllerDidBeginResize(id: UUID, edge: StickyResizeEdge) {
        let ids = targetIDs(for: id)
        activeGroupCanonicalFrames = [:]
        activeGroupResizedCanonicalFrames = [:]
        for targetID in ids {
            if let note = controllers[targetID]?.note {
                activeGroupCanonicalFrames[targetID] = note.frame.nsRect
            }
        }
    }

    func stickyControllerDidDragResize(edge: StickyResizeEdge, deltaX: CGFloat, deltaY: CGFloat) {
        let scale = max(displayTransform.scale, 0.1)
        let canonicalDeltaX = deltaX / scale
        let canonicalDeltaY = deltaY / scale
        let isSingle = activeGroupCanonicalFrames.count == 1
        for (id, startCanonicalFrame) in activeGroupCanonicalFrames {
            let controller = controllers[id]
            let aspectRatio = isSingle ? controller?.imageAspectRatio : nil
            var resizedCanonical = StickyGeometry.resizedRect(
                from: startCanonicalFrame,
                edge: edge,
                deltaX: canonicalDeltaX,
                deltaY: canonicalDeltaY,
                minSize: StickyNote.minSize,
                maxSize: StickyNote.maxSize,
                imageAspectRatio: aspectRatio
            )
            if !displayTransform.isIdentity, let refBounds = referenceCanvasFrame {
                resizedCanonical = CanvasTransform.clampRect(resizedCanonical, inside: refBounds)
            }
            activeGroupResizedCanonicalFrames[id] = resizedCanonical
            controller?.setFrameProgrammatically(displayTransform.apply(to: resizedCanonical))
        }
    }

    func stickyControllerDidEndResize() {
        var didChange = false
        for (id, canonicalRect) in activeGroupResizedCanonicalFrames {
            if let controller = controllers[id],
               let index = notes.firstIndex(where: { $0.id == id }) {
                let updated = controller.commitCanonicalFrame(canonicalRect)
                if notes[index] != updated {
                    notes[index] = updated
                    didChange = true
                }
            }
        }
        activeGroupCanonicalFrames = [:]
        activeGroupResizedCanonicalFrames = [:]
        if didChange {
            store.saveImmediately(notes)
        }
    }

    private func commitActiveGroupFrames(isResize: Bool) {
        var didChange = false
        for id in activeGroupFrames.keys {
            if let controller = controllers[id],
               let index = notes.firstIndex(where: { $0.id == id }) {
                let updated = isResize
                    ? controller.commitCurrentFrameToModel()
                    : controller.commitMovedFrameToModel()
                if notes[index] != updated {
                    notes[index] = updated
                    didChange = true
                }
            }
        }
        activeGroupFrames = [:]
        if didChange {
            store.saveImmediately(notes)
        }
    }

    func stickyControllerDidAdjustFontSize(id: UUID, delta: Double) {
        let ids = targetIDs(for: id)
        var didChange = false
        for targetID in ids {
            if let controller = controllers[targetID],
               let index = notes.firstIndex(where: { $0.id == targetID }) {
                controller.applyFontSize(controller.note.fontSize + delta)
                if notes[index] != controller.note {
                    notes[index] = controller.note
                    didChange = true
                }
            }
        }
        if didChange {
            store.saveImmediately(notes)
        }
    }

    func stickyControllerDidResetFontSize(id: UUID) {
        let ids = targetIDs(for: id)
        var didChange = false
        for targetID in ids {
            if let controller = controllers[targetID],
               let index = notes.firstIndex(where: { $0.id == targetID }) {
                controller.applyFontSize(StickyNote.defaultFontSize)
                if notes[index] != controller.note {
                    notes[index] = controller.note
                    didChange = true
                }
            }
        }
        if didChange {
            store.saveImmediately(notes)
        }
    }

    // MARK: - DrawingCanvasOverlayDelegate

    func drawingCanvasDidUpdateStrokes(_ strokes: [DrawingStroke]) {
        drawingStore.saveImmediately(strokes)
        syncDrawingToolbarState()
        rebuildStatusMenu()
    }

    func drawingCanvasDidRequestExit() {
        setDrawingMode(false)
    }

    func drawingCanvasDidChangeLineWidth(_ width: Double) {
        syncDrawingToolbarState()
    }

    func drawingCanvasDidChangeTool(_ tool: DrawingTool) {
        syncDrawingToolbarState()
    }

    func drawingCanvasDidChangeSelection(_ selectedIDs: Set<UUID>) {
        syncDrawingToolbarState()
    }

    // MARK: - DrawingToolbarDelegate

    func drawingToolbarDidSelectTool(_ tool: DrawingTool) {
        drawingCanvas.tool = tool
        syncDrawingToolbarState()
    }

    func drawingToolbarDidSelectColor(_ color: PenColor) {
        drawingCanvas.penColor = color
        if drawingCanvas.tool == .select && !drawingCanvas.selectedStrokeIDs.isEmpty {
            drawingCanvas.recolorSelectedStrokes(to: color)
        }
        syncDrawingToolbarState()
    }

    func drawingToolbarDidChangeLineWidth(_ width: Double) {
        drawingCanvas.lineWidth = width
        syncDrawingToolbarState()
    }

    func drawingToolbarDidRequestUndo() {
        drawingCanvas.undo()
        syncDrawingToolbarState()
    }

    func drawingToolbarDidRequestDeleteSelected() {
        drawingCanvas.deleteSelectedStrokes()
        syncDrawingToolbarState()
        rebuildStatusMenu()
    }

    func drawingToolbarDidRequestClearAll() {
        drawingCanvas.clearAll()
        syncDrawingToolbarState()
        rebuildStatusMenu()
    }

    func drawingToolbarDidRequestDone() {
        setDrawingMode(false)
    }

    // MARK: - UpdateManagerDelegate

    func updateManagerDidChangeStatus(_ status: UpdateStatus) {
        rebuildStatusMenu()
    }

    func updateManagerWillRelaunchForUpdate() {
        stopAgentBridge()
        store.saveImmediately(notes)
        drawingStore.saveImmediately(drawingCanvas.strokes)
    }

    // MARK: - AI Agent IPC Bridge

    private var isAgentBridgeEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.agentBridgeEnabledDefaultsKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.agentBridgeEnabledDefaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.agentBridgeEnabledDefaultsKey)
        }
    }

    private func startAgentBridgeIfEnabled() {
        guard isAgentBridgeEnabled else { return }
        if agentIPCServer == nil {
            agentIPCServer = AgentIPCServer { [weak self] request in
                guard let self else {
                    return .failure("StickitToTheMax is shutting down.")
                }
                if Thread.isMainThread {
                    return self.agentRouter.handle(request)
                }
                return DispatchQueue.main.sync {
                    self.agentRouter.handle(request)
                }
            }
        }
        agentIPCServer?.start()
        refreshSettingsWindow()
    }

    private func stopAgentBridge() {
        agentIPCServer?.stop()
    }
}

// MARK: - WorkspaceBackend (Live App)

extension AppDelegate: WorkspaceBackend {
    var modeName: String { "live_app" }

    private var activeCanonicalCanvasBounds: NSRect {
        if let ref = referenceCanvasFrame, ref.width > 100, ref.height > 100 {
            return ref
        }
        return (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    func getWorkspace(includeStrokes: Bool) -> WorkspaceSnapshot {
        let screens = NSScreen.screens
        let canvas = CanvasInfo(
            referenceCanvasFrame: referenceCanvasFrame.map { StickyFrame(rect: $0) },
            screenFrames: screens.map { StickyFrame(rect: $0.frame) },
            visibleScreenFrames: screens.map { StickyFrame(rect: $0.visibleFrame) },
            displayScale: Double(displayTransform.scale),
            isDisplayScaleIdentity: displayTransform.isIdentity,
            stickiesVisible: stickiesVisible,
            isLiveApp: true
        )
        let drawings = includeStrokes
            ? drawingCanvas.strokes.map { DrawingInfo(stroke: $0, includePoints: true) }
            : nil
        return WorkspaceSnapshot(
            canvas: canvas,
            stickies: notes,
            drawingCount: drawingCanvas.strokes.count,
            drawings: drawings
        )
    }

    func listStickies(filter: ListStickiesFilter) -> [StickyNote] {
        DiskWorkspaceBackend.filterNotes(notes, filter: filter)
    }

    func getSticky(id: UUID) -> StickyNote? {
        notes.first { $0.id == id }
    }

    func createSticky(_ params: CreateStickyParams) throws -> StickyNote {
        let frame: StickyFrame
        if let explicit = params.frame {
            let clampedSize = CanvasTransform.clampedStickySize(explicit.nsRect.size)
            var rect = NSRect(
                x: CGFloat(explicit.x),
                y: CGFloat(explicit.y),
                width: clampedSize.width,
                height: clampedSize.height
            )
            if !displayTransform.isIdentity, let refBounds = referenceCanvasFrame {
                rect = CanvasTransform.clampRect(rect, inside: refBounds)
            }
            frame = StickyFrame(rect: rect)
        } else {
            let nearNote = params.nearID.flatMap { id in notes.first(where: { $0.id == id }) }
            frame = nextPlacementFrame(near: nearNote)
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
        stickiesVisible = true
        clearSelection()
        spawnController(for: note, focus: false)
        store.saveImmediately(notes)
        rebuildStatusMenu()
        return note
    }

    func createPictureSticky(_ params: CreatePictureStickyParams) throws -> StickyNote {
        let sourceURL = URL(fileURLWithPath: (params.imagePath as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw WorkspaceCommandError.notFound("Image file not found: \(sourceURL.path)")
        }
        guard let image = NSImage(contentsOf: sourceURL) else {
            throw WorkspaceCommandError.invalidParameter("File is not a valid image: \(sourceURL.path)")
        }
        let filename = try store.importImage(from: sourceURL)
        let title = params.title ?? sourceURL.deletingPathExtension().lastPathComponent

        let frame: StickyFrame
        if let explicit = params.frame {
            let clampedSize = CanvasTransform.clampedStickySize(explicit.nsRect.size)
            var rect = NSRect(
                x: CGFloat(explicit.x),
                y: CGFloat(explicit.y),
                width: clampedSize.width,
                height: clampedSize.height
            )
            if !displayTransform.isIdentity, let refBounds = referenceCanvasFrame {
                rect = CanvasTransform.clampRect(rect, inside: refBounds)
            }
            frame = StickyFrame(rect: rect)
        } else {
            let screenFrame = (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let canonicalSize = StickyGeometry.initialImageStickySize(imageSize: image.size)
            let displayWidth = max(120, canonicalSize.width * displayTransform.scale)
            let displayHeight = max(90, canonicalSize.height * displayTransform.scale)
            let offset = CGFloat(notes.count % 8) * 26
            var origin = NSPoint(
                x: screenFrame.midX - displayWidth / 2 + offset,
                y: screenFrame.midY - displayHeight / 2 - offset
            )
            origin.x = min(max(origin.x, screenFrame.minX + 16), screenFrame.maxX - displayWidth - 16)
            origin.y = min(max(origin.y, screenFrame.minY + 16), screenFrame.maxY - displayHeight - 16)
            let displayCenter = NSPoint(x: origin.x + displayWidth * 0.5, y: origin.y + displayHeight * 0.5)
            let canonicalCenter = displayTransform.invert(displayCenter)
            var canonicalRect = NSRect(
                x: canonicalCenter.x - canonicalSize.width * 0.5,
                y: canonicalCenter.y - canonicalSize.height * 0.5,
                width: canonicalSize.width,
                height: canonicalSize.height
            )
            if !displayTransform.isIdentity, let refBounds = referenceCanvasFrame {
                canonicalRect = CanvasTransform.clampRect(canonicalRect, inside: refBounds)
            }
            frame = StickyFrame(rect: canonicalRect)
        }

        let note = StickyNote(
            title: title,
            body: "",
            color: params.color,
            imageFilename: filename,
            frame: frame
        )
        notes.append(note)
        stickiesVisible = true
        clearSelection()
        spawnController(for: note, focus: false)
        store.saveImmediately(notes)
        rebuildStatusMenu()
        return note
    }

    func updateSticky(_ params: UpdateStickyParams) throws -> StickyNote {
        guard let idx = notes.firstIndex(where: { $0.id == params.id }) else {
            throw WorkspaceCommandError.notFound("Sticky not found: \(params.id.uuidString)")
        }
        var updated = notes[idx]
        if let title = params.title { updated.title = title }
        if let body = params.body { updated.body = body }
        if let color = params.color { updated.color = color }
        if let isDone = params.isDone { updated.isDone = isDone }
        if let fontSize = params.fontSize { updated.fontSize = StickyNote.clampedFontSize(fontSize) }
        if params.x != nil || params.y != nil || params.width != nil || params.height != nil {
            let cur = updated.frame
            let clampedSize = CanvasTransform.clampedStickySize(NSSize(
                width: CGFloat(params.width ?? cur.width),
                height: CGFloat(params.height ?? cur.height)
            ))
            var rect = NSRect(
                x: CGFloat(params.x ?? cur.x),
                y: CGFloat(params.y ?? cur.y),
                width: clampedSize.width,
                height: clampedSize.height
            )
            if !displayTransform.isIdentity, let refBounds = referenceCanvasFrame {
                rect = CanvasTransform.clampRect(rect, inside: refBounds)
            }
            updated.frame = StickyFrame(rect: rect)
        }
        updated.updatedAt = Date()
        notes[idx] = updated

        if let controller = controllers[updated.id] {
            controller.replaceNote(updated)
            controller.applyDisplayTransform(displayTransform)
        }
        store.saveImmediately(notes)
        rebuildStatusMenu()
        return updated
    }

    func deleteStickies(ids: [UUID]) -> [UUID] {
        let idSet = Set(ids)
        var deleted: [UUID] = []
        for note in notes where idSet.contains(note.id) {
            selectedIDs.remove(note.id)
            store.deleteImage(filename: note.imageFilename)
            if let controller = controllers.removeValue(forKey: note.id) {
                controller.window?.orderOut(nil)
                controller.close()
            }
            deleted.append(note.id)
        }
        if !deleted.isEmpty {
            notes.removeAll { idSet.contains($0.id) }
            store.saveImmediately(notes)
            rebuildStatusMenu()
        }
        return deleted
    }

    func deleteDoneStickies() -> [UUID] {
        let doneIDs = notes.filter(\.isDone).map(\.id)
        return deleteStickies(ids: doneIDs)
    }

    func arrangeStickies(_ params: ArrangeParams) throws -> [StickyNote] {
        let clampBounds = displayTransform.isIdentity ? nil : referenceCanvasFrame
        let updated = try StickyLayoutEngine.arrange(
            notes: notes,
            params: params,
            canvasBounds: activeCanonicalCanvasBounds,
            clampBounds: clampBounds
        )
        notes = updated
        for note in notes {
            if let controller = controllers[note.id] {
                controller.replaceNote(note)
                controller.applyDisplayTransform(displayTransform)
            }
        }
        store.saveImmediately(notes)
        rebuildStatusMenu()
        return notes
    }

    func applyStickiesVisibility(_ visible: Bool) -> Bool {
        setStickiesVisibility(visible)
        return stickiesVisible
    }

    func listDrawings(includePoints: Bool) -> [DrawingInfo] {
        drawingCanvas.strokes.map { DrawingInfo(stroke: $0, includePoints: includePoints) }
    }

    func addDrawingStroke(_ params: AddDrawingParams) throws -> DrawingStroke {
        let clampedPoints: [DrawingPoint]
        if !displayTransform.isIdentity, let refBounds = referenceCanvasFrame {
            clampedPoints = params.points.map { pt in
                DrawingPoint(point: CanvasTransform.clampPoint(pt.nsPoint, inside: refBounds))
            }
        } else {
            clampedPoints = params.points
        }
        let stroke = DrawingStroke(points: clampedPoints, color: params.color, lineWidth: params.lineWidth)
        var allStrokes = drawingCanvas.strokes
        allStrokes.append(stroke)
        drawingCanvas.setStrokes(allStrokes)
        drawingStore.saveImmediately(allStrokes)
        syncDrawingToolbarState()
        rebuildStatusMenu()
        return stroke
    }

    func deleteDrawings(ids: [UUID]?, clearAll: Bool) -> Int {
        var allStrokes = drawingCanvas.strokes
        let before = allStrokes.count
        if clearAll {
            allStrokes.removeAll()
        } else if let ids {
            let idSet = Set(ids)
            allStrokes.removeAll { idSet.contains($0.id) }
        }
        let removed = before - allStrokes.count
        if removed > 0 {
            drawingCanvas.setStrokes(allStrokes)
            drawingStore.saveImmediately(allStrokes)
            syncDrawingToolbarState()
            rebuildStatusMenu()
        }
        return removed
    }
}
