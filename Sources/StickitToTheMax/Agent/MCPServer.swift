import Foundation

public enum MCPConfigHelper {
    public static func currentExecutablePath() -> String {
        let raw = CommandLine.arguments.first ?? "/Applications/StickitToTheMax.app/Contents/MacOS/StickitToTheMax"
        return URL(fileURLWithPath: raw).standardizedFileURL.path
    }

    public static func mcpConfigJSON(executablePath: String = currentExecutablePath()) -> String {
        let config: JSONValue = .object([
            "mcpServers": .object([
                "stickittothemax": .object([
                    "command": .string(executablePath),
                    "args": .array([.string("--mcp")])
                ])
            ])
        ])
        return config.prettyJSONString()
    }
}

/// Pure-Swift Model Context Protocol (MCP) server over stdio (JSON-RPC 2.0).
public final class MCPServer {
    private let executor: AgentCommandExecutor
    private let serverVersion: String
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        executor: AgentCommandExecutor = AgentCommandExecutor(),
        serverVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0"
    ) {
        self.executor = executor
        self.serverVersion = serverVersion
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.sortedKeys]
        self.decoder = JSONDecoder()
    }

    /// Runs the stdio event loop until EOF on stdin.
    public func runStdioLoop() {
        // Ensure stdout is unbuffered so JSON-RPC responses flush immediately
        setbuf(stdout, nil)

        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8) else { continue }
            if let responseData = handleMessage(data) {
                var out = responseData
                out.append(0x0A) // '\n'
                FileHandle.standardOutput.write(out)
            }
        }
    }

    /// Processes a single JSON-RPC 2.0 message and returns an encoded response (or `nil` for notifications).
    public func handleMessage(_ data: Data) -> Data? {
        let rawObject: JSONValue
        do {
            rawObject = try decoder.decode(JSONValue.self, from: data)
        } catch {
            return encodeError(id: .null, code: -32700, message: "Parse error: \(error.localizedDescription)")
        }

        guard case .object(let msg) = rawObject else {
            return encodeError(id: .null, code: -32600, message: "Invalid Request: expected JSON object.")
        }

        let id = msg["id"]
        guard let method = msg["method"]?.stringValue else {
            // If this is a notification without method, ignore; otherwise invalid request
            guard let id else { return nil }
            return encodeError(id: id, code: -32600, message: "Invalid Request: missing `method`.")
        }

        let params = msg["params"]?.objectValue ?? [:]

        // Notifications have no `id` and must not receive a JSON-RPC response
        if id == nil {
            return nil
        }
        let requestID = id!

        switch method {
        case "initialize":
            let clientVersion = params["protocolVersion"]?.stringValue ?? "2024-11-05"
            let result: JSONValue = .object([
                "protocolVersion": .string(clientVersion),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)]),
                    "resources": .object(["subscribe": .bool(false), "listChanged": .bool(false)])
                ]),
                "serverInfo": .object([
                    "name": .string("stickittothemax"),
                    "version": .string(serverVersion)
                ]),
                "instructions": .string(
                    "StickitToTheMax manages desktop wallpaper sticky notes, picture stickies, and freehand drawings on macOS. " +
                    "Coordinates use canonical macOS AppKit coordinates (origin at bottom-left, y increases upward). " +
                    "Call `get_workspace` first to inspect existing stickies and canvas bounds before creating or arranging stickies."
                )
            ])
            return encodeResult(id: requestID, result: result)

        case "ping":
            return encodeResult(id: requestID, result: .object([:]))

        case "tools/list":
            return encodeResult(id: requestID, result: .object([
                "tools": .array(Self.toolDefinitions)
            ]))

        case "tools/call":
            guard let toolName = params["name"]?.stringValue else {
                return encodeError(id: requestID, code: -32602, message: "Missing required `name` in tools/call.")
            }
            let arguments = params["arguments"]?.objectValue ?? [:]
            let response = executor.execute(AgentRequest(command: toolName, params: arguments))
            if response.ok, let resultVal = response.result {
                let payload = JSONValue.object([
                    "mode": .string(response.mode ?? "unknown"),
                    "data": resultVal
                ])
                return encodeResult(id: requestID, result: .object([
                    "content": .array([
                        .object([
                            "type": .string("text"),
                            "text": .string(payload.prettyJSONString())
                        ])
                    ]),
                    "isError": .bool(false)
                ]))
            } else {
                let errorMsg = response.error ?? "Unknown error"
                return encodeResult(id: requestID, result: .object([
                    "content": .array([
                        .object([
                            "type": .string("text"),
                            "text": .string(errorMsg)
                        ])
                    ]),
                    "isError": .bool(true)
                ]))
            }

        case "resources/list":
            return encodeResult(id: requestID, result: .object([
                "resources": .array([
                    .object([
                        "uri": .string("stickittothemax://workspace"),
                        "name": .string("StickitToTheMax Workspace"),
                        "description": .string("Current wallpaper stickies, canvas bounds, and drawings summary."),
                        "mimeType": .string("application/json")
                    ])
                ])
            ]))

        case "resources/read":
            guard let uri = params["uri"]?.stringValue else {
                return encodeError(id: requestID, code: -32602, message: "Missing `uri` in resources/read.")
            }
            guard uri == "stickittothemax://workspace" else {
                return encodeError(id: requestID, code: -32002, message: "Resource not found: \(uri)")
            }
            let response = executor.execute(AgentRequest(command: "get_workspace", params: ["include_strokes": .bool(false)]))
            let text = response.result?.prettyJSONString() ?? "{}"
            return encodeResult(id: requestID, result: .object([
                "contents": .array([
                    .object([
                        "uri": .string(uri),
                        "mimeType": .string("application/json"),
                        "text": .string(text)
                    ])
                ])
            ]))

        default:
            return encodeError(id: requestID, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func encodeResult(id: JSONValue, result: JSONValue) -> Data? {
        let envelope: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result
        ])
        return try? encoder.encode(envelope)
    }

    private func encodeError(id: JSONValue, code: Int, message: String) -> Data? {
        let envelope: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .int(code),
                "message": .string(message)
            ])
        ])
        return try? encoder.encode(envelope)
    }

    // MARK: - Tool Schemas

    private static let colorEnum: JSONValue = .array(StickyColor.allCases.map { .string($0.rawValue) })
    private static let penColorEnum: JSONValue = .array(PenColor.allCases.map { .string($0.rawValue) })
    private static let arrangeModeEnum: JSONValue = .array(ArrangeMode.allCases.map { .string($0.rawValue) })
    private static let sortByEnum: JSONValue = .array(ArrangeSortBy.allCases.map { .string($0.rawValue) })

    private static let rectSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "x": .object(["type": .string("number")]),
            "y": .object(["type": .string("number")]),
            "width": .object(["type": .string("number")]),
            "height": .object(["type": .string("number")])
        ]),
        "required": .array([.string("x"), .string("y"), .string("width"), .string("height")])
    ])

    public static let toolDefinitions: [JSONValue] = [
        tool(
            name: "get_workspace",
            description: "Read the entire StickitToTheMax workspace: all stickies, canvas/screen bounds in canonical AppKit coordinates (y increases upward), visibility state, and drawing count (optionally full strokes).",
            properties: [
                "include_strokes": .object([
                    "type": .string("boolean"),
                    "description": .string("Include full drawing strokes and their points (default: false).")
                ])
            ]
        ),
        tool(
            name: "list_stickies",
            description: "List sticky notes with optional filters by color, done status, text query, or picture sticky flag.",
            properties: [
                "color": .object(["type": .string("string"), "enum": colorEnum]),
                "is_done": .object(["type": .string("boolean")]),
                "query": .object(["type": .string("string"), "description": .string("Case-insensitive substring search in title and body.")]),
                "is_image": .object(["type": .string("boolean"), "description": .string("Filter to picture stickies (true) or text stickies (false).")])
            ]
        ),
        tool(
            name: "get_sticky",
            description: "Get full details of a single sticky note by UUID.",
            properties: [
                "id": .object(["type": .string("string"), "description": .string("Sticky UUID.")])
            ],
            required: ["id"]
        ),
        tool(
            name: "create_sticky",
            description: "Create a new text sticky note on the wallpaper. Uses canonical coordinates (origin bottom-left, y increases upward); omit frame/x/y for automatic placement.",
            properties: [
                "title": .object(["type": .string("string")]),
                "body": .object(["type": .string("string")]),
                "color": .object(["type": .string("string"), "enum": colorEnum, "description": .string("Default: yellow.")]),
                "is_done": .object(["type": .string("boolean"), "description": .string("Default: false.")]),
                "font_size": .object(["type": .string("number"), "description": .string("Font size between 10 and 32 (default: 14).")]),
                "x": .object(["type": .string("number")]),
                "y": .object(["type": .string("number")]),
                "width": .object(["type": .string("number"), "description": .string("Width between 190 and 1200 (default: 260).")]),
                "height": .object(["type": .string("number"), "description": .string("Height between 140 and 1200 (default: 220).")]),
                "near_id": .object(["type": .string("string"), "description": .string("Optional UUID of an existing sticky to place the new sticky next to.")])
            ]
        ),
        tool(
            name: "create_picture_sticky",
            description: "Create a picture sticky from a local image file path.",
            properties: [
                "image_path": .object(["type": .string("string"), "description": .string("Absolute or ~-prefixed path to a local image file.")]),
                "title": .object(["type": .string("string")]),
                "color": .object(["type": .string("string"), "enum": colorEnum]),
                "frame": rectSchema
            ],
            required: ["image_path"]
        ),
        tool(
            name: "update_sticky",
            description: "Partially update an existing sticky's title, body, color, done state, font size, position (x, y), or size (width, height).",
            properties: [
                "id": .object(["type": .string("string"), "description": .string("Sticky UUID.")]),
                "title": .object(["type": .string("string")]),
                "body": .object(["type": .string("string")]),
                "color": .object(["type": .string("string"), "enum": colorEnum]),
                "is_done": .object(["type": .string("boolean")]),
                "font_size": .object(["type": .string("number")]),
                "x": .object(["type": .string("number")]),
                "y": .object(["type": .string("number")]),
                "width": .object(["type": .string("number")]),
                "height": .object(["type": .string("number")])
            ],
            required: ["id"]
        ),
        tool(
            name: "delete_stickies",
            description: "Delete one or more stickies by UUID.",
            properties: [
                "id": .object(["type": .string("string"), "description": .string("Single sticky UUID to delete.")]),
                "ids": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("Array of sticky UUIDs to delete.")])
            ]
        ),
        tool(
            name: "delete_done_stickies",
            description: "Delete all stickies currently marked as done.",
            properties: [:]
        ),
        tool(
            name: "arrange_stickies",
            description: "Arrange stickies cleanly on the wallpaper using a layout mode (grid, columns_by_color, row, column, cascade) or atomic custom placements.",
            properties: [
                "mode": .object(["type": .string("string"), "enum": arrangeModeEnum]),
                "ids": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("Optional subset of sticky UUIDs to arrange (defaults to all stickies).")]),
                "columns": .object(["type": .string("integer"), "description": .string("Column count for `grid` mode (optional; auto-calculated if omitted).")]),
                "spacing": .object(["type": .string("number"), "description": .string("Gap between stickies in points (default: 20).")]),
                "padding": .object(["type": .string("number"), "description": .string("Outer margin from canvas edges in points (default: 40).")]),
                "sort_by": .object(["type": .string("string"), "enum": sortByEnum]),
                "area": rectSchema,
                "placements": .object([
                    "type": .string("array"),
                    "description": .string("Required when mode is `custom`: explicit positions/sizes for each sticky."),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "id": .object(["type": .string("string")]),
                            "x": .object(["type": .string("number")]),
                            "y": .object(["type": .string("number")]),
                            "width": .object(["type": .string("number")]),
                            "height": .object(["type": .string("number")])
                        ]),
                        "required": .array([.string("id"), .string("x"), .string("y")])
                    ])
                ])
            ],
            required: ["mode"]
        ),
        tool(
            name: "set_stickies_visibility",
            description: "Show or hide all stickies and wallpaper drawings.",
            properties: [
                "visible": .object(["type": .string("boolean")])
            ],
            required: ["visible"]
        ),
        tool(
            name: "list_drawings",
            description: "List freehand wallpaper drawing strokes with color, line width, point count, and bounding box.",
            properties: [
                "include_points": .object(["type": .string("boolean"), "description": .string("Include full point arrays (default: false).")])
            ]
        ),
        tool(
            name: "add_drawing_stroke",
            description: "Add a freehand drawing stroke (line, box, divider, arrow) to the wallpaper drawing layer in canonical coordinates.",
            properties: [
                "points": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "x": .object(["type": .string("number")]),
                            "y": .object(["type": .string("number")])
                        ]),
                        "required": .array([.string("x"), .string("y")])
                    ])
                ]),
                "color": .object(["type": .string("string"), "enum": penColorEnum, "description": .string("Default: yellow.")]),
                "line_width": .object(["type": .string("number"), "description": .string("Stroke width between 2 and 24 (default: 4).")])
            ],
            required: ["points"]
        ),
        tool(
            name: "delete_drawings",
            description: "Delete specific drawing strokes by UUID or clear all drawings.",
            properties: [
                "ids": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "clear_all": .object(["type": .string("boolean"), "description": .string("Set true to delete all drawing strokes.")])
            ]
        )
    ]

    private static func tool(
        name: String,
        description: String,
        properties: [String: JSONValue],
        required: [String] = []
    ) -> JSONValue {
        var schema: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(properties)
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        return .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": .object(schema)
        ])
    }
}
