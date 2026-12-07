import Foundation
import XCTest
@testable import StickitToTheMax

final class AgentInterfaceTests: XCTestCase {
    private var tempDir: URL!
    private var stickyStore: StickyStore!
    private var drawingStore: DrawingStore!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StickitAgentTests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        stickyStore = StickyStore(fileURL: tempDir.appendingPathComponent("stickies.json"))
        drawingStore = DrawingStore(fileURL: tempDir.appendingPathComponent("drawings.json"))
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - StickyLayoutEngine Tests

    func testGridArrangePlacesNotesTopToBottomLeftToRight() throws {
        let canvas = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let notes = (0..<4).map { idx in
            StickyNote(
                title: "Note \(idx)",
                color: .yellow,
                frame: StickyFrame(x: 500, y: 500, width: 260, height: 200)
            )
        }

        let arranged = try StickyLayoutEngine.arrange(
            notes: notes,
            params: ArrangeParams(mode: .grid, columns: 2, spacing: 20, padding: 40),
            canvasBounds: canvas,
            clampBounds: nil
        )

        XCTAssertEqual(arranged.count, 4)
        // Row 0: x = 40, x = 40 + 260 + 20 = 320; y = (900 - 40) - 200 = 660
        XCTAssertEqual(arranged[0].frame.x, 40)
        XCTAssertEqual(arranged[0].frame.y, 660)
        XCTAssertEqual(arranged[1].frame.x, 320)
        XCTAssertEqual(arranged[1].frame.y, 660)
        // Row 1: y = 660 - 20 - 200 = 440
        XCTAssertEqual(arranged[2].frame.x, 40)
        XCTAssertEqual(arranged[2].frame.y, 440)
        XCTAssertEqual(arranged[3].frame.x, 320)
        XCTAssertEqual(arranged[3].frame.y, 440)
    }

    func testColumnsByColorGroupsIntoDistinctColumns() throws {
        let canvas = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let n1 = StickyNote(title: "B1", color: .blue, frame: StickyFrame(x: 0, y: 0, width: 240, height: 180))
        let n2 = StickyNote(title: "Y1", color: .yellow, frame: StickyFrame(x: 0, y: 0, width: 240, height: 180))
        let n3 = StickyNote(title: "B2", color: .blue, frame: StickyFrame(x: 0, y: 0, width: 240, height: 180))

        let arranged = try StickyLayoutEngine.arrange(
            notes: [n1, n2, n3],
            params: ArrangeParams(mode: .columnsByColor, spacing: 20, padding: 40),
            canvasBounds: canvas,
            clampBounds: nil
        )

        // Yellow comes before Blue in StickyColor.allCases
        let yellowNote = arranged[1]
        let blue1 = arranged[0]
        let blue2 = arranged[2]

        XCTAssertEqual(yellowNote.frame.x, 40)
        XCTAssertEqual(blue1.frame.x, 40 + 240 + 20)
        XCTAssertEqual(blue2.frame.x, blue1.frame.x)
        XCTAssertLessThan(blue2.frame.y, blue1.frame.y, "Second blue note should be stacked below first in AppKit y-up coordinates")
    }

    func testCustomArrangeAndClamping() throws {
        let canvas = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let note = StickyNote(title: "Move me", color: .green, frame: StickyFrame(x: 100, y: 100, width: 260, height: 200))

        let arranged = try StickyLayoutEngine.arrange(
            notes: [note],
            params: ArrangeParams(
                mode: .custom,
                placements: [CustomStickyPlacement(id: note.id, x: 5000, y: -500, width: 50, height: 50)]
            ),
            canvasBounds: canvas,
            clampBounds: canvas
        )

        // Size clamped to StickyNote.minSize, position clamped inside canvas
        XCTAssertEqual(arranged[0].frame.width, Double(StickyNote.minSize.width))
        XCTAssertEqual(arranged[0].frame.height, Double(StickyNote.minSize.height))
        XCTAssertEqual(arranged[0].frame.x, Double(canvas.maxX - StickyNote.minSize.width))
        XCTAssertEqual(arranged[0].frame.y, 0)
    }

    // MARK: - Unix Domain Socket IPC + Disk Fallback Tests

    func testIPCRoundTripAndDiskFallbackWhenServerStops() throws {
        let socketURL = tempDir.appendingPathComponent("test.sock")
        let backend = DiskWorkspaceBackend(stickyStore: stickyStore, drawingStore: drawingStore)
        let router = WorkspaceCommandRouter(backend: backend)

        let server = AgentIPCServer(socketURL: socketURL) { request in
            var resp = router.handle(request)
            if resp.ok, let result = resp.result {
                resp = .success(result, mode: "live_test_server")
            }
            return resp
        }
        XCTAssertTrue(server.start(), "IPC server should start cleanly")
        defer { server.stop() }

        let executor = AgentCommandExecutor(socketURL: socketURL, fallbackBackend: backend)

        // 1. Live IPC path
        let createResp = executor.execute(AgentRequest(
            command: "create_sticky",
            params: ["title": .string("IPC Note"), "body": .string("Via socket"), "color": .string("purple")]
        ))
        XCTAssertTrue(createResp.ok)
        XCTAssertEqual(createResp.mode, "live_test_server")

        // 2. Stop server -> verify seamless fallback to disk_fallback
        server.stop()

        let listResp = executor.execute(AgentRequest(
            command: "list_stickies",
            params: ["color": .string("purple")]
        ))
        XCTAssertTrue(listResp.ok)
        XCTAssertEqual(listResp.mode, "disk_fallback")
        let notes = try listResp.result?.decode([StickyNote].self)
        XCTAssertEqual(notes?.count, 1)
        XCTAssertEqual(notes?.first?.title, "IPC Note")
    }

    // MARK: - MCP JSON-RPC 2.0 Protocol Tests

    func testMCPProtocolInitializeToolsListCallAndResources() throws {
        let socketURL = tempDir.appendingPathComponent("unused.sock")
        let backend = DiskWorkspaceBackend(stickyStore: stickyStore, drawingStore: drawingStore)
        let executor = AgentCommandExecutor(socketURL: socketURL, fallbackBackend: backend)
        let server = MCPServer(executor: executor, serverVersion: "1.1.0")

        // initialize
        let initReq = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#.data(using: .utf8)!
        let initRespData = try XCTUnwrap(server.handleMessage(initReq))
        let initResp = try JSONDecoder().decode(JSONValue.self, from: initRespData)
        XCTAssertEqual(initResp["result"]?["protocolVersion"]?.stringValue, "2025-03-26")
        XCTAssertEqual(initResp["result"]?["serverInfo"]?["name"]?.stringValue, "stickittothemax")

        // notification returns nil
        let notifReq = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.data(using: .utf8)!
        XCTAssertNil(server.handleMessage(notifReq))

        // tools/list
        let listReq = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.data(using: .utf8)!
        let listRespData = try XCTUnwrap(server.handleMessage(listReq))
        let listResp = try JSONDecoder().decode(JSONValue.self, from: listRespData)
        let tools = try XCTUnwrap(listResp["result"]?["tools"]?.arrayValue)
        XCTAssertGreaterThanOrEqual(tools.count, 13)

        // tools/call -> create_sticky
        let callReq = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"create_sticky","arguments":{"title":"MCP Task","body":"Test body","color":"pink"}}}"#.data(using: .utf8)!
        let callRespData = try XCTUnwrap(server.handleMessage(callReq))
        let callResp = try JSONDecoder().decode(JSONValue.self, from: callRespData)
        XCTAssertEqual(callResp["result"]?["isError"]?.boolValue, false)
        let text = try XCTUnwrap(callResp["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        XCTAssertTrue(text.contains("MCP Task"))

        // tools/call -> add_drawing_stroke & list_drawings
        let drawReq = #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"add_drawing_stroke","arguments":{"points":[{"x":100,"y":200},{"x":300,"y":400}],"color":"blue","line_width":6}}}"#.data(using: .utf8)!
        let drawRespData = try XCTUnwrap(server.handleMessage(drawReq))
        let drawResp = try JSONDecoder().decode(JSONValue.self, from: drawRespData)
        XCTAssertEqual(drawResp["result"]?["isError"]?.boolValue, false)
        XCTAssertEqual(drawingStore.load().count, 1)

        // resources/read
        let resReq = #"{"jsonrpc":"2.0","id":5,"method":"resources/read","params":{"uri":"stickittothemax://workspace"}}"#.data(using: .utf8)!
        let resRespData = try XCTUnwrap(server.handleMessage(resReq))
        let resResp = try JSONDecoder().decode(JSONValue.self, from: resRespData)
        let resText = try XCTUnwrap(resResp["result"]?["contents"]?.arrayValue?.first?["text"]?.stringValue)
        XCTAssertTrue(resText.contains("MCP Task"))

        // unknown method returns -32601
        let badReq = #"{"jsonrpc":"2.0","id":6,"method":"does/not/exist"}"#.data(using: .utf8)!
        let badRespData = try XCTUnwrap(server.handleMessage(badReq))
        let badResp = try JSONDecoder().decode(JSONValue.self, from: badRespData)
        XCTAssertEqual(badResp["error"]?["code"]?.intValue, -32601)
    }

    // MARK: - CLI Subcommand Tests

    func testCLISubcommandsEndToEnd() {
        let socketURL = tempDir.appendingPathComponent("unused-cli.sock")
        let backend = DiskWorkspaceBackend(stickyStore: stickyStore, drawingStore: drawingStore)
        let executor = AgentCommandExecutor(socketURL: socketURL, fallbackBackend: backend)

        XCTAssertEqual(AgentCLI.run(arguments: ["add", "--title", "CLI Sticky", "--body", "Hello", "--color", "orange"], executor: executor), 0)
        let saved = stickyStore.load() ?? []
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved[0].title, "CLI Sticky")
        XCTAssertEqual(saved[0].color, .orange)

        XCTAssertEqual(AgentCLI.run(arguments: ["update", saved[0].id.uuidString, "--done", "--title", "Updated CLI"], executor: executor), 0)
        let updated = stickyStore.load() ?? []
        XCTAssertEqual(updated[0].isDone, true)
        XCTAssertEqual(updated[0].title, "Updated CLI")

        XCTAssertEqual(AgentCLI.run(arguments: ["arrange", "grid", "--columns", "2"], executor: executor), 0)
        XCTAssertEqual(AgentCLI.run(arguments: ["delete-done"], executor: executor), 0)
        XCTAssertEqual((stickyStore.load() ?? []).count, 0)
    }
}
