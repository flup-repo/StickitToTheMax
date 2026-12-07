import AppKit
import ServiceManagement

enum SettingsSection: Int, CaseIterable {
    case general
    case backup
    case agents
    case updates

    var title: String {
        switch self {
        case .general: return "General"
        case .backup:  return "Backup & Transfer"
        case .agents:  return "AI Agents"
        case .updates: return "Updates"
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .backup:  return "archivebox"
        case .agents:  return "sparkles"
        case .updates: return "arrow.triangle.2.circlepath"
        }
    }
}

struct SettingsViewState {
    var appVersion: String
    var launchAtLoginStatus: SMAppService.Status
    var stickiesVisible: Bool
    var displayScale: CGFloat
    var isDisplayScaleIdentity: Bool
    var totalStickyCount: Int
    var activeStickyCount: Int
    var doneStickyCount: Int
    var pictureStickyCount: Int
    var drawingStrokeCount: Int
    var autoCheckUpdates: Bool
    var updateStatus: UpdateStatus
    var lastBackupMessage: String?
    var agentBridgeEnabled: Bool
    var agentBridgeListening: Bool
    var mcpConfigJSON: String
    var agentSocketPath: String
}

protocol SettingsWindowControllerDelegate: AnyObject {
    func settingsDidToggleLaunchAtLogin(_ enabled: Bool)
    func settingsDidRequestOpenLoginItems()
    func settingsDidToggleStickiesVisible(_ visible: Bool)
    func settingsDidRequestResetLayoutScale()
    func settingsDidRequestExportBackup()
    func settingsDidRequestImportBackup()
    func settingsDidRequestDeleteDoneStickies()
    func settingsDidRequestClearAllDrawings()
    func settingsDidToggleAutoCheckUpdates(_ enabled: Bool)
    func settingsDidRequestCheckForUpdates()
    func settingsDidToggleAgentBridge(_ enabled: Bool)
    func settingsDidCopyMCPConfig()
}

// MARK: - Theme Palette (matches dark macOS Settings design)

private enum SettingsTheme {
    static let sidebarBackground = NSColor(srgbRed: 0.043, green: 0.043, blue: 0.051, alpha: 1.0)
    static let detailBackground = NSColor(srgbRed: 0.082, green: 0.082, blue: 0.090, alpha: 1.0)
    static let cardBackground = NSColor(srgbRed: 0.106, green: 0.106, blue: 0.116, alpha: 1.0)
    static let cardBorder = NSColor(white: 1.0, alpha: 0.08)
    static let hairline = NSColor(white: 1.0, alpha: 0.065)
    static let sidebarActiveFill = NSColor(srgbRed: 0.155, green: 0.155, blue: 0.172, alpha: 1.0)
    static let sidebarHoverFill = NSColor(srgbRed: 0.102, green: 0.102, blue: 0.114, alpha: 1.0)
    static let primaryText = NSColor(srgbRed: 0.945, green: 0.945, blue: 0.960, alpha: 1.0)
    static let secondaryText = NSColor(srgbRed: 0.560, green: 0.560, blue: 0.595, alpha: 1.0)
    static let mutedText = NSColor(srgbRed: 0.455, green: 0.455, blue: 0.490, alpha: 1.0)
    static let iconTint = NSColor(srgbRed: 0.640, green: 0.640, blue: 0.675, alpha: 1.0)
    static let pillFill = NSColor(srgbRed: 0.145, green: 0.145, blue: 0.162, alpha: 1.0)
    static let pillHoverFill = NSColor(srgbRed: 0.195, green: 0.195, blue: 0.218, alpha: 1.0)
    static let pillBorder = NSColor(white: 1.0, alpha: 0.13)
    static let accentFill = NSColor(srgbRed: 0.235, green: 0.455, blue: 0.960, alpha: 1.0)
    static let accentHoverFill = NSColor(srgbRed: 0.295, green: 0.515, blue: 0.980, alpha: 1.0)
    static let destructiveText = NSColor(srgbRed: 1.0, green: 0.45, blue: 0.42, alpha: 1.0)
}

// MARK: - SettingsWindowController

final class SettingsWindowController: NSWindowController {
    weak var delegate: SettingsWindowControllerDelegate?

    private var state: SettingsViewState
    private var selectedSection: SettingsSection = .general

    private var sidebarButtons: [SettingsSection: SidebarNavButton] = [:]
    private let versionLabel = NSTextField(labelWithString: "")
    private let footerStatusButton = NSButton()
    private let headerTitleLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let contentStack = NSStackView()

    // Live-updated controls so state refreshes don't jump scroll position unnecessarily
    private var launchAtLoginSwitch: NSSwitch?
    private var launchAtLoginSubtitle: NSTextField?
    private var approveLoginButton: SettingsActionButton?
    private var visibilitySwitch: NSSwitch?
    private var scaleSubtitle: NSTextField?
    private var resetScaleButton: SettingsActionButton?

    private var workspaceSummaryValue: NSTextField?
    private var backupStatusBanner: NSTextField?
    private var deleteDoneSubtitle: NSTextField?
    private var deleteDoneButton: SettingsActionButton?
    private var clearDrawingsSubtitle: NSTextField?
    private var clearDrawingsButton: SettingsActionButton?

    private var autoCheckSwitch: NSSwitch?
    private var updateStatusSubtitle: NSTextField?
    private var checkUpdatesButton: SettingsActionButton?

    private var agentBridgeSwitch: NSSwitch?
    private var agentBridgeSubtitle: NSTextField?
    private var copyMCPButton: SettingsActionButton?
    private var mcpConfigLabel: NSTextField?

    init(state: SettingsViewState) {
        self.state = state

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "StickitToTheMax Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 440)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = SettingsTheme.sidebarBackground
        window.center()

        super.init(window: window)
        buildUI()
        selectSection(.general)
        refreshUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present(section: SettingsSection? = nil) {
        if let section {
            selectSection(section)
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func update(state: SettingsViewState) {
        self.state = state
        refreshUI()
    }

    // MARK: - UI Construction

    private func buildUI() {
        guard let root = window?.contentView else { return }
        root.wantsLayer = true
        root.layer?.backgroundColor = SettingsTheme.sidebarBackground.cgColor

        // Left Sidebar
        let sidebar = NSView()
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.wantsLayer = true
        sidebar.layer?.backgroundColor = SettingsTheme.sidebarBackground.cgColor
        root.addSubview(sidebar)

        let navStack = NSStackView()
        navStack.orientation = .vertical
        navStack.alignment = .leading
        navStack.spacing = 4
        navStack.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(navStack)

        for section in SettingsSection.allCases {
            let button = SidebarNavButton(title: section.title, symbolName: section.symbolName) { [weak self] in
                self?.selectSection(section)
            }
            sidebarButtons[section] = button
            navStack.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: navStack.widthAnchor).isActive = true
        }

        // Sidebar bottom footer (Version + update status, matching reference screenshot)
        versionLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        versionLabel.textColor = SettingsTheme.mutedText
        versionLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(versionLabel)

        footerStatusButton.isBordered = false
        footerStatusButton.bezelStyle = .inline
        footerStatusButton.alignment = .left
        footerStatusButton.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        footerStatusButton.contentTintColor = SettingsTheme.secondaryText
        footerStatusButton.target = self
        footerStatusButton.action = #selector(handleFooterStatusClicked)
        footerStatusButton.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(footerStatusButton)

        // Vertical hairline divider between sidebar & detail pane
        let sidebarDivider = makeHairline(vertical: true)
        root.addSubview(sidebarDivider)

        // Right Detail Pane
        let detailPane = NSView()
        detailPane.translatesAutoresizingMaskIntoConstraints = false
        detailPane.wantsLayer = true
        detailPane.layer?.backgroundColor = SettingsTheme.detailBackground.cgColor
        root.addSubview(detailPane)

        // Top Header Bar
        let headerBar = NSView()
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        detailPane.addSubview(headerBar)

        headerTitleLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        headerTitleLabel.textColor = SettingsTheme.primaryText
        headerTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(headerTitleLabel)

        let headerDivider = makeHairline(vertical: false)
        detailPane.addSubview(headerDivider)

        // Scrollable Content Area
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        detailPane.addSubview(scrollView)

        let documentView = FlippedView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 18
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 204),

            navStack.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 46),
            navStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
            navStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -10),

            footerStatusButton.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 16),
            footerStatusButton.trailingAnchor.constraint(lessThanOrEqualTo: sidebar.trailingAnchor, constant: -12),
            footerStatusButton.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -16),

            versionLabel.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 16),
            versionLabel.trailingAnchor.constraint(lessThanOrEqualTo: sidebar.trailingAnchor, constant: -12),
            versionLabel.bottomAnchor.constraint(equalTo: footerStatusButton.topAnchor, constant: -3),

            sidebarDivider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarDivider.topAnchor.constraint(equalTo: root.topAnchor),
            sidebarDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebarDivider.widthAnchor.constraint(equalToConstant: 1),

            detailPane.leadingAnchor.constraint(equalTo: sidebarDivider.trailingAnchor),
            detailPane.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            detailPane.topAnchor.constraint(equalTo: root.topAnchor),
            detailPane.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            headerBar.leadingAnchor.constraint(equalTo: detailPane.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: detailPane.trailingAnchor),
            headerBar.topAnchor.constraint(equalTo: detailPane.topAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 52),

            headerTitleLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 24),
            headerTitleLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor, constant: 2),

            headerDivider.leadingAnchor.constraint(equalTo: detailPane.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: detailPane.trailingAnchor),
            headerDivider.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.leadingAnchor.constraint(equalTo: detailPane.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: detailPane.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: detailPane.bottomAnchor),

            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 20),
            contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 24),
            contentStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -24),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -24),
        ])
    }

    // MARK: - Section Switching

    private func selectSection(_ section: SettingsSection) {
        selectedSection = section
        headerTitleLabel.stringValue = section.title

        for (sec, button) in sidebarButtons {
            button.isActive = (sec == section)
        }

        rebuildDetailContent()
        refreshUI()
    }

    private func rebuildDetailContent() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        launchAtLoginSwitch = nil
        launchAtLoginSubtitle = nil
        approveLoginButton = nil
        visibilitySwitch = nil
        scaleSubtitle = nil
        resetScaleButton = nil
        workspaceSummaryValue = nil
        backupStatusBanner = nil
        deleteDoneSubtitle = nil
        deleteDoneButton = nil
        clearDrawingsSubtitle = nil
        clearDrawingsButton = nil
        autoCheckSwitch = nil
        updateStatusSubtitle = nil
        checkUpdatesButton = nil
        agentBridgeSwitch = nil
        agentBridgeSubtitle = nil
        copyMCPButton = nil
        mcpConfigLabel = nil

        switch selectedSection {
        case .general:
            buildGeneralSection()
        case .backup:
            buildBackupSection()
        case .agents:
            buildAgentsSection()
        case .updates:
            buildUpdatesSection()
        }
    }

    // MARK: - Section Builders

    private func buildGeneralSection() {
        let loginSwitch = NSSwitch()
        loginSwitch.target = self
        loginSwitch.action = #selector(handleLaunchAtLoginSwitch(_:))
        self.launchAtLoginSwitch = loginSwitch

        let approveBtn = SettingsActionButton(title: "Approve…", style: .secondary) { [weak self] in
            self?.delegate?.settingsDidRequestOpenLoginItems()
        }
        self.approveLoginButton = approveBtn

        let loginRightStack = NSStackView(views: [approveBtn, loginSwitch])
        loginRightStack.orientation = .horizontal
        loginRightStack.spacing = 8
        loginRightStack.alignment = .centerY

        let (loginRow, loginSub) = makeRow(
            symbol: "power",
            title: "Launch at login",
            subtitle: "Start StickitToTheMax automatically when you sign in",
            accessory: loginRightStack
        )
        self.launchAtLoginSubtitle = loginSub

        let visSwitch = NSSwitch()
        visSwitch.target = self
        visSwitch.action = #selector(handleVisibilitySwitch(_:))
        self.visibilitySwitch = visSwitch

        let (visRow, _) = makeRow(
            symbol: "eye",
            title: "Show stickies on wallpaper",
            subtitle: "Toggle visibility of all stickies and wallpaper drawings",
            accessory: visSwitch
        )

        let shortcutBadge = SettingsKeycapBadge(text: "⌥ ⇧ D")
        let (shortcutRow, _) = makeRow(
            symbol: "keyboard",
            title: "Drawing mode shortcut",
            subtitle: "Global hotkey to toggle freehand drawing on your wallpaper",
            accessory: shortcutBadge
        )

        let primaryCard = SettingsCardView(rows: [loginRow, visRow, shortcutRow])
        addFullWidth(primaryCard)

        // Display & Layout section
        addSectionHeader("Display & Layout")

        let resetBtn = SettingsActionButton(title: "Reset to 100%", style: .secondary) { [weak self] in
            self?.delegate?.settingsDidRequestResetLayoutScale()
        }
        self.resetScaleButton = resetBtn

        let (scaleRow, scaleSub) = makeRow(
            symbol: "display",
            title: "Layout scale",
            subtitle: "100% (1:1 native layout)",
            accessory: resetBtn
        )
        self.scaleSubtitle = scaleSub

        let displayCard = SettingsCardView(rows: [scaleRow])
        addFullWidth(displayCard)
    }

    private func buildBackupSection() {
        let summaryValue = NSTextField(labelWithString: "")
        summaryValue.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        summaryValue.textColor = SettingsTheme.primaryText
        summaryValue.alignment = .right
        self.workspaceSummaryValue = summaryValue

        let (summaryRow, _) = makeRow(
            symbol: "square.stack.3d.up",
            title: "Current workspace",
            subtitle: "Stickies, picture attachments, and drawings stored on this Mac",
            accessory: summaryValue
        )

        let exportBtn = SettingsActionButton(title: "Export…", style: .primary) { [weak self] in
            self?.delegate?.settingsDidRequestExportBackup()
        }
        let (exportRow, _) = makeRow(
            symbol: "square.and.arrow.up",
            title: "Export backup",
            subtitle: "Save all stickies, pictures, and drawings to a compact .zip archive",
            accessory: exportBtn
        )

        let importBtn = SettingsActionButton(title: "Import…", style: .secondary) { [weak self] in
            self?.delegate?.settingsDidRequestImportBackup()
        }
        let (importRow, _) = makeRow(
            symbol: "square.and.arrow.down",
            title: "Import backup",
            subtitle: "Transfer or restore from a StickitToTheMax .zip backup file",
            accessory: importBtn
        )

        let transferCard = SettingsCardView(rows: [summaryRow, exportRow, importRow])
        addFullWidth(transferCard)

        let statusBanner = NSTextField(wrappingLabelWithString: "")
        statusBanner.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        statusBanner.textColor = SettingsTheme.secondaryText
        statusBanner.isHidden = true
        self.backupStatusBanner = statusBanner
        addFullWidth(statusBanner)

        // Cleanup section
        addSectionHeader("Cleanup")

        let deleteDoneBtn = SettingsActionButton(title: "Delete Done", style: .destructive) { [weak self] in
            self?.delegate?.settingsDidRequestDeleteDoneStickies()
        }
        self.deleteDoneButton = deleteDoneBtn

        let (deleteDoneRow, deleteDoneSub) = makeRow(
            symbol: "checkmark.circle",
            title: "Delete completed stickies",
            subtitle: "No completed stickies",
            accessory: deleteDoneBtn
        )
        self.deleteDoneSubtitle = deleteDoneSub

        let clearDrawingsBtn = SettingsActionButton(title: "Clear Drawings", style: .destructive) { [weak self] in
            self?.delegate?.settingsDidRequestClearAllDrawings()
        }
        self.clearDrawingsButton = clearDrawingsBtn

        let (clearDrawingsRow, clearDrawingsSub) = makeRow(
            symbol: "scribble.variable",
            title: "Clear all wallpaper drawings",
            subtitle: "No drawings on wallpaper",
            accessory: clearDrawingsBtn
        )
        self.clearDrawingsSubtitle = clearDrawingsSub

        let cleanupCard = SettingsCardView(rows: [deleteDoneRow, clearDrawingsRow])
        addFullWidth(cleanupCard)
    }

    private func buildAgentsSection() {
        let bridgeSwitch = NSSwitch()
        bridgeSwitch.target = self
        bridgeSwitch.action = #selector(handleAgentBridgeSwitch(_:))
        self.agentBridgeSwitch = bridgeSwitch

        let (bridgeRow, bridgeSub) = makeRow(
            symbol: "bolt.horizontal.circle",
            title: "Enable live AI agent bridge",
            subtitle: "Allow local MCP and CLI tools to read, edit, and arrange stickies in real time",
            accessory: bridgeSwitch
        )
        self.agentBridgeSubtitle = bridgeSub

        let copyBtn = SettingsActionButton(title: "Copy Config", style: .primary) { [weak self] in
            guard let self else { return }
            self.delegate?.settingsDidCopyMCPConfig()
            self.copyMCPButton?.titleText = "Copied!"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                self?.copyMCPButton?.titleText = "Copy Config"
            }
        }
        self.copyMCPButton = copyBtn

        let (mcpRow, _) = makeRow(
            symbol: "puzzlepiece.extension",
            title: "MCP Server (stdio)",
            subtitle: "Paste into Claude Desktop, Cursor, Antigravity, or Claude Code — launched automatically on demand",
            accessory: copyBtn
        )

        let bridgeCard = SettingsCardView(rows: [bridgeRow, mcpRow])
        addFullWidth(bridgeCard)

        addSectionHeader("MCP Configuration Snippet")

        let snippetContainer = NSView()
        snippetContainer.translatesAutoresizingMaskIntoConstraints = false
        let snippetLabel = NSTextField(wrappingLabelWithString: state.mcpConfigJSON)
        snippetLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        snippetLabel.textColor = SettingsTheme.primaryText
        snippetLabel.isSelectable = true
        snippetLabel.translatesAutoresizingMaskIntoConstraints = false
        snippetContainer.addSubview(snippetLabel)
        self.mcpConfigLabel = snippetLabel

        NSLayoutConstraint.activate([
            snippetLabel.leadingAnchor.constraint(equalTo: snippetContainer.leadingAnchor, constant: 16),
            snippetLabel.trailingAnchor.constraint(equalTo: snippetContainer.trailingAnchor, constant: -16),
            snippetLabel.topAnchor.constraint(equalTo: snippetContainer.topAnchor, constant: 12),
            snippetLabel.bottomAnchor.constraint(equalTo: snippetContainer.bottomAnchor, constant: -12),
        ])

        let snippetCard = SettingsCardView(rows: [snippetContainer])
        addFullWidth(snippetCard)

        addSectionHeader("CLI Subcommands")

        let cliContainer = NSView()
        cliContainer.translatesAutoresizingMaskIntoConstraints = false
        let cliExamples = """
        \(MCPConfigHelper.currentExecutablePath()) --cli workspace
        \(MCPConfigHelper.currentExecutablePath()) --cli add --title "Sprint" --body "Review PR" --color blue
        \(MCPConfigHelper.currentExecutablePath()) --cli arrange columns_by_color
        """
        let cliLabel = NSTextField(wrappingLabelWithString: cliExamples)
        cliLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        cliLabel.textColor = SettingsTheme.secondaryText
        cliLabel.isSelectable = true
        cliLabel.translatesAutoresizingMaskIntoConstraints = false
        cliContainer.addSubview(cliLabel)

        NSLayoutConstraint.activate([
            cliLabel.leadingAnchor.constraint(equalTo: cliContainer.leadingAnchor, constant: 16),
            cliLabel.trailingAnchor.constraint(equalTo: cliContainer.trailingAnchor, constant: -16),
            cliLabel.topAnchor.constraint(equalTo: cliContainer.topAnchor, constant: 12),
            cliLabel.bottomAnchor.constraint(equalTo: cliContainer.bottomAnchor, constant: -12),
        ])

        let cliCard = SettingsCardView(rows: [cliContainer])
        addFullWidth(cliCard)
    }

    private func buildUpdatesSection() {
        let autoSwitch = NSSwitch()
        autoSwitch.target = self
        autoSwitch.action = #selector(handleAutoCheckSwitch(_:))
        self.autoCheckSwitch = autoSwitch

        let (autoRow, _) = makeRow(
            symbol: "arrow.clockwise",
            title: "Automatically check for updates",
            subtitle: "Periodically check GitHub Releases for new versions of StickitToTheMax",
            accessory: autoSwitch
        )

        let checkBtn = SettingsActionButton(title: "Check Now", style: .secondary) { [weak self] in
            self?.delegate?.settingsDidRequestCheckForUpdates()
        }
        self.checkUpdatesButton = checkBtn

        let (checkRow, checkSub) = makeRow(
            symbol: "arrow.down.circle",
            title: "Software update",
            subtitle: "",
            accessory: checkBtn
        )
        self.updateStatusSubtitle = checkSub

        let updatesCard = SettingsCardView(rows: [autoRow, checkRow])
        addFullWidth(updatesCard)
    }

    // MARK: - Refresh State

    private func refreshUI() {
        // Sidebar footer
        versionLabel.stringValue = "Version \(state.appVersion)"
        let footerText: String
        switch state.updateStatus {
        case .idle:
            footerText = "Check for updates"
        case .checking:
            footerText = "Checking for updates…"
        case .downloading(let v):
            footerText = "Downloading v\(v)…"
        case .installing(let v):
            footerText = "Installing v\(v)…"
        }
        footerStatusButton.attributedTitle = NSAttributedString(
            string: footerText,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                .foregroundColor: SettingsTheme.secondaryText,
            ]
        )

        // General controls
        launchAtLoginSwitch?.state = (state.launchAtLoginStatus == .enabled) ? .on : .off
        let needsApproval = state.launchAtLoginStatus == .requiresApproval
        approveLoginButton?.isHidden = !needsApproval
        launchAtLoginSubtitle?.stringValue = needsApproval
            ? "Approval required in System Settings → Login Items"
            : "Start StickitToTheMax automatically when you sign in"

        visibilitySwitch?.state = state.stickiesVisible ? .on : .off

        if state.isDisplayScaleIdentity {
            scaleSubtitle?.stringValue = "100% — native 1:1 layout on current display"
            resetScaleButton?.isEnabled = false
        } else {
            let pct = Int(round(state.displayScale * 100))
            scaleSubtitle?.stringValue = "Currently scaled to \(pct)% to fit this screen. Reset bakes positions to 100%."
            resetScaleButton?.isEnabled = true
        }

        // Backup controls
        var summaryParts: [String] = [
            "\(state.totalStickyCount) \(state.totalStickyCount == 1 ? "sticky" : "stickies")"
        ]
        if state.pictureStickyCount > 0 {
            summaryParts.append("\(state.pictureStickyCount) \(state.pictureStickyCount == 1 ? "pic" : "pics")")
        }
        summaryParts.append("\(state.drawingStrokeCount) \(state.drawingStrokeCount == 1 ? "stroke" : "strokes")")
        workspaceSummaryValue?.stringValue = summaryParts.joined(separator: " · ")

        if let msg = state.lastBackupMessage, !msg.isEmpty {
            backupStatusBanner?.stringValue = msg
            backupStatusBanner?.isHidden = false
        } else {
            backupStatusBanner?.isHidden = true
        }

        deleteDoneSubtitle?.stringValue = state.doneStickyCount > 0
            ? "\(state.doneStickyCount) completed \(state.doneStickyCount == 1 ? "sticky" : "stickies") ready to remove"
            : "No completed stickies"
        deleteDoneButton?.isEnabled = state.doneStickyCount > 0

        clearDrawingsSubtitle?.stringValue = state.drawingStrokeCount > 0
            ? "\(state.drawingStrokeCount) drawing \(state.drawingStrokeCount == 1 ? "stroke" : "strokes") on wallpaper"
            : "No drawings on wallpaper"
        clearDrawingsButton?.isEnabled = state.drawingStrokeCount > 0

        // AI Agents controls
        agentBridgeSwitch?.state = state.agentBridgeEnabled ? .on : .off
        if state.agentBridgeEnabled {
            agentBridgeSubtitle?.stringValue = state.agentBridgeListening
                ? "Active — listening on local user-only socket (live updates enabled)"
                : "Enabled — starting local socket listener…"
        } else {
            agentBridgeSubtitle?.stringValue = "Disabled — MCP & CLI will still work via disk fallback when invoked"
        }
        mcpConfigLabel?.stringValue = state.mcpConfigJSON

        // Updates controls
        autoCheckSwitch?.state = state.autoCheckUpdates ? .on : .off
        switch state.updateStatus {
        case .idle:
            updateStatusSubtitle?.stringValue = "StickitToTheMax v\(state.appVersion) is installed"
            checkUpdatesButton?.titleText = "Check Now"
            checkUpdatesButton?.isEnabled = true
        case .checking:
            updateStatusSubtitle?.stringValue = "Checking GitHub Releases…"
            checkUpdatesButton?.titleText = "Checking…"
            checkUpdatesButton?.isEnabled = false
        case .downloading(let version):
            updateStatusSubtitle?.stringValue = "Downloading v\(version)…"
            checkUpdatesButton?.titleText = "Downloading…"
            checkUpdatesButton?.isEnabled = false
        case .installing(let version):
            updateStatusSubtitle?.stringValue = "Installing v\(version)…"
            checkUpdatesButton?.titleText = "Installing…"
            checkUpdatesButton?.isEnabled = false
        }
    }

    // MARK: - Helpers

    private func addFullWidth(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    private func addSectionHeader(_ title: String) {
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        label.textColor = SettingsTheme.secondaryText
        label.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(label)
        contentStack.setCustomSpacing(8, after: label)
    }

    private func makeRow(
        symbol: String,
        title: String,
        subtitle: String?,
        accessory: NSView
    ) -> (NSView, NSTextField?) {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        iconView.image = image
        iconView.contentTintColor = SettingsTheme.iconTint
        row.addSubview(iconView)

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(textStack)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = SettingsTheme.primaryText
        titleLabel.lineBreakMode = .byTruncatingTail
        textStack.addArrangedSubview(titleLabel)

        var subtitleLabel: NSTextField?
        if let subtitle {
            let sub = NSTextField(wrappingLabelWithString: subtitle)
            sub.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
            sub.textColor = SettingsTheme.secondaryText
            sub.maximumNumberOfLines = 2
            textStack.addArrangedSubview(sub)
            subtitleLabel = sub
        }

        accessory.translatesAutoresizingMaskIntoConstraints = false
        accessory.setContentHuggingPriority(.required, for: .horizontal)
        accessory.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.addSubview(accessory)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            iconView.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            textStack.topAnchor.constraint(equalTo: row.topAnchor, constant: 12),
            textStack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -12),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: accessory.leadingAnchor, constant: -16),

            accessory.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            accessory.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            row.heightAnchor.constraint(greaterThanOrEqualToConstant: subtitle == nil ? 46 : 56),
        ])

        return (row, subtitleLabel)
    }

    private func makeHairline(vertical: Bool) -> NSView {
        let line = NSView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.wantsLayer = true
        line.layer?.backgroundColor = SettingsTheme.hairline.cgColor
        return line
    }

    // MARK: - Actions

    @objc private func handleLaunchAtLoginSwitch(_ sender: NSSwitch) {
        delegate?.settingsDidToggleLaunchAtLogin(sender.state == .on)
    }

    @objc private func handleVisibilitySwitch(_ sender: NSSwitch) {
        delegate?.settingsDidToggleStickiesVisible(sender.state == .on)
    }

    @objc private func handleAutoCheckSwitch(_ sender: NSSwitch) {
        delegate?.settingsDidToggleAutoCheckUpdates(sender.state == .on)
    }

    @objc private func handleAgentBridgeSwitch(_ sender: NSSwitch) {
        delegate?.settingsDidToggleAgentBridge(sender.state == .on)
    }

    @objc private func handleFooterStatusClicked() {
        selectSection(.updates)
    }
}

// MARK: - Supporting Views

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class SettingsCardView: NSView {
    init(rows: [NSView]) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = SettingsTheme.cardBackground.cgColor
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = SettingsTheme.cardBorder.cgColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        for (index, row) in rows.enumerated() {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            if index < rows.count - 1 {
                let dividerContainer = NSView()
                dividerContainer.translatesAutoresizingMaskIntoConstraints = false
                let line = NSView()
                line.translatesAutoresizingMaskIntoConstraints = false
                line.wantsLayer = true
                line.layer?.backgroundColor = SettingsTheme.hairline.cgColor
                dividerContainer.addSubview(line)

                stack.addArrangedSubview(dividerContainer)
                NSLayoutConstraint.activate([
                    dividerContainer.widthAnchor.constraint(equalTo: stack.widthAnchor),
                    dividerContainer.heightAnchor.constraint(equalToConstant: 1),
                    line.leadingAnchor.constraint(equalTo: dividerContainer.leadingAnchor, constant: 16),
                    line.trailingAnchor.constraint(equalTo: dividerContainer.trailingAnchor, constant: -16),
                    line.topAnchor.constraint(equalTo: dividerContainer.topAnchor),
                    line.bottomAnchor.constraint(equalTo: dividerContainer.bottomAnchor),
                ])
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class SidebarNavButton: NSView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let onClick: () -> Void
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    var isActive: Bool = false {
        didSet { updateAppearance() }
    }

    init(title: String, symbolName: String, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 7

        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        iconView.image = image
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onClick()
        }
    }

    private func updateAppearance() {
        if isActive {
            layer?.backgroundColor = SettingsTheme.sidebarActiveFill.cgColor
            titleLabel.textColor = SettingsTheme.primaryText
            iconView.contentTintColor = SettingsTheme.primaryText
        } else if isHovered {
            layer?.backgroundColor = SettingsTheme.sidebarHoverFill.cgColor
            titleLabel.textColor = SettingsTheme.primaryText
            iconView.contentTintColor = SettingsTheme.iconTint
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            titleLabel.textColor = SettingsTheme.secondaryText
            iconView.contentTintColor = SettingsTheme.iconTint
        }
    }
}

private final class SettingsActionButton: NSView {
    enum Style {
        case primary
        case secondary
        case destructive
    }

    private let style: Style
    private let label = NSTextField(labelWithString: "")
    private let onClick: () -> Void
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    var titleText: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    var isEnabled: Bool = true {
        didSet { updateAppearance() }
    }

    init(title: String, style: Style, onClick: @escaping () -> Void) {
        self.style = style
        self.onClick = onClick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1

        label.stringValue = title
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onClick()
        }
    }

    private func updateAppearance() {
        alphaValue = isEnabled ? 1.0 : 0.42

        switch style {
        case .primary:
            layer?.backgroundColor = (isHovered && isEnabled
                ? SettingsTheme.accentHoverFill
                : SettingsTheme.accentFill).cgColor
            layer?.borderColor = NSColor.clear.cgColor
            label.textColor = .white
        case .secondary:
            layer?.backgroundColor = (isHovered && isEnabled
                ? SettingsTheme.pillHoverFill
                : SettingsTheme.pillFill).cgColor
            layer?.borderColor = SettingsTheme.pillBorder.cgColor
            label.textColor = SettingsTheme.primaryText
        case .destructive:
            layer?.backgroundColor = (isHovered && isEnabled
                ? SettingsTheme.pillHoverFill
                : SettingsTheme.pillFill).cgColor
            layer?.borderColor = SettingsTheme.pillBorder.cgColor
            label.textColor = SettingsTheme.destructiveText
        }
    }
}

private final class SettingsKeycapBadge: NSView {
    init(text: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = SettingsTheme.pillFill.cgColor
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = SettingsTheme.pillBorder.cgColor

        let label = NSTextField(labelWithString: text)
        label.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        label.textColor = SettingsTheme.primaryText
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
