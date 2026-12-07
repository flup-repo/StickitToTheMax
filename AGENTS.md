# StickitToTheMax — Agent Context

Lightweight native macOS (`macOS 13+`) menu-bar (`LSUIElement`) app built with **pure Swift & AppKit** (zero third-party dependencies) that pins color-coded to-do stickies, pictures, and freehand drawings strictly to the desktop wallpaper layer.

## Repository Layout

- `Sources/StickitToTheMax/Agent/` — `AgentModels.swift`, `StickyLayoutEngine.swift`, `WorkspaceCommandHandler.swift`, `AgentIPC.swift` (POSIX Unix socket IPC + disk fallback), `MCPServer.swift` (`--mcp` stdio JSON-RPC 2.0), `AgentCLI.swift` (`--cli` subcommands)
- `Sources/StickitToTheMax/App/` — `AppDelegate.swift` (lifecycle, menu bar, multi-select, screen/power observers, live `WorkspaceBackend`), `UpdateManager.swift` (GitHub Releases DMG updater)
- `Sources/StickitToTheMax/Models/` — `StickyNote.swift`, `DrawingStroke.swift`, `CanvasTransform.swift`
- `Sources/StickitToTheMax/Storage/` — `StickyStore.swift`, `DrawingStore.swift`, `BackupArchive.swift`
- `Sources/StickitToTheMax/UI/` — `StickyWindow.swift`, `StickyWindowController.swift`, `StickyContentView.swift`, `DrawingCanvasOverlay.swift`, `DrawingToolbarWindow.swift`, `MarqueeSelectionOverlay.swift`, `SettingsWindowController.swift`
- `Tests/StickitToTheMaxTests/` — `StickyStoreTests.swift`, `AgentInterfaceTests.swift` (XCTest unit test suite)
- `scripts/bundle.sh` — builds release `.app` bundle at `build/StickitToTheMax.app`
- `scripts/create-dmg.sh` — builds release `.dmg` installer at `build/StickitToTheMax-<version>.dmg`
- `docs/index.html` — GitHub Pages website & interactive preview

## Critical Architecture & macOS AppKit Invariants

1. **Wallpaper Window Layer**
   - Stickies sit at `CGWindowLevelForKey(.desktopIconWindow) + 1` with `[.canJoinAllSpaces, .stationary, .ignoresCycle]`; the drawing overlay sits at `wallpaperLevel + 1`.
   - Both `StickyWindow` and `DrawingCanvasWindow` override `constrainFrameRect(_:to:)` to return `frameRect` untouched so AppKit does not shove windows away from the menu bar, Dock, or dual-monitor seams.

2. **Canonical Coordinates & Multi-Monitor (`CanvasTransform`)**
   - Persisted `stickies.json` and `drawings.json` store **1:1 canonical coordinates** (the home/ultrawide monitor layout, e.g. `3440×1440`).
   - Switching to a smaller monitor (e.g. `1800×1169` MacBook Retina) applies a non-destructive uniform `CanvasTransform` (`scale`, `offsetX`, `offsetY`) to both stickies and strokes together.
   - **Never overwrite `note.frame` from OS-initiated window events**: macOS WindowServer synthetically fires `windowDidMove`, `windowDidResize`, **and** `windowWillStartLiveResize` / `windowDidEndLiveResize` on `.resizable` windows during display switches without any mouse press. `StickyWindowController` guards native live-resize commits with an active user mouse press on that window and `!isScreenTransitionActive`.
   - **Never inflate canonical sizes under display scale**: New stickies always use 1:1 canonical sizes; resizing happens in canonical coordinates clamped to `StickyNote.minSize...StickyNote.maxSize`; moves, resizes, and drawing points under a non-identity transform are clamped to `referenceCanvasFrame` so switching back to the larger monitor always restores exact `.identity` (1:1).
   - When multiple monitors are connected, `CanvasTransform.fit` selects the connected display that maximizes fit scale (preferring 1:1 on an external monitor over shrinking onto a smaller primary MacBook screen).

3. **Persistence & Live User Data**
   - Runtime data lives in `~/Library/Application Support/StickitToTheMax/` (`stickies.json`, `drawings.json`, `images/`).
   - Always back up `stickies.json` and `drawings.json` before running any destructive test against live data.
   - The user typically runs `build/StickitToTheMax.app` directly; quit it before running `./scripts/bundle.sh` or `./scripts/create-dmg.sh`, then relaunch with `open build/StickitToTheMax.app`.

## Build, Test & Release Workflow

```bash
# Run unit tests
swift test

# Rebuild and relaunch local app bundle
osascript -e 'tell application "StickitToTheMax" to quit' 2>/dev/null || true
./scripts/bundle.sh
open build/StickitToTheMax.app

# Build release DMG
./scripts/create-dmg.sh
```

### Release Checklist (`vX.Y.Z`)
1. Create a branch (`release/vX.Y.Z-<slug>`) from `main`.
2. Bump `APP_VERSION` in `scripts/bundle.sh` and `scripts/create-dmg.sh`.
3. Run `./scripts/create-dmg.sh` and check exact DMG size (`ls -lh build/StickitToTheMax-X.Y.Z.dmg`).
4. Update `README.md` and `docs/index.html` (version badges, download URLs, release notes links, and DMG size). Verify no stale version strings remain (`git grep`).
5. Run `swift test`, commit, push, and open a PR with `gh pr create`.
6. Once merged, pull `main` and publish the GitHub Release with the `.dmg` attached:
   `gh release create vX.Y.Z build/StickitToTheMax-X.Y.Z.dmg --target main --title "StickitToTheMax vX.Y.Z" --notes "..."`
