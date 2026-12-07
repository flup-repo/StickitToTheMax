import Foundation

/// Lightweight CLI subcommand interface (`StickitToTheMax --cli <subcommand> ...`)
/// sharing the same live-first IPC + disk-fallback executor as `--mcp`.
public enum AgentCLI {
    @discardableResult
    public static func run(arguments: [String], executor: AgentCommandExecutor = AgentCommandExecutor()) -> Int32 {
        guard let subcommand = arguments.first else {
            printUsage()
            return 0
        }

        let rest = Array(arguments.dropFirst())
        switch subcommand {
        case "help", "-h", "--help":
            printUsage()
            return 0

        case "mcp-config":
            print(MCPConfigHelper.mcpConfigJSON())
            return 0

        case "workspace":
            let includeStrokes = rest.contains("--strokes")
            return executeAndPrint(
                AgentRequest(command: "get_workspace", params: ["include_strokes": .bool(includeStrokes)]),
                executor: executor
            )

        case "list":
            var params: [String: JSONValue] = [:]
            if let color = optionValue("--color", in: rest) { params["color"] = .string(color) }
            if let query = optionValue("--query", in: rest) { params["query"] = .string(query) }
            if rest.contains("--done") { params["is_done"] = .bool(true) }
            if rest.contains("--active") { params["is_done"] = .bool(false) }
            if rest.contains("--images") { params["is_image"] = .bool(true) }
            return executeAndPrint(AgentRequest(command: "list_stickies", params: params), executor: executor)

        case "get":
            guard let id = rest.first else {
                writeStderr("Usage: StickitToTheMax --cli get <uuid>\n")
                return 2
            }
            return executeAndPrint(AgentRequest(command: "get_sticky", params: ["id": .string(id)]), executor: executor)

        case "add":
            var params: [String: JSONValue] = [:]
            if let title = optionValue("--title", in: rest) { params["title"] = .string(title) }
            if let body = optionValue("--body", in: rest) { params["body"] = .string(body) }
            if let color = optionValue("--color", in: rest) { params["color"] = .string(color) }
            if let nearID = optionValue("--near", in: rest) { params["near_id"] = .string(nearID) }
            if rest.contains("--done") { params["is_done"] = .bool(true) }
            if let v = doubleOption("--font-size", in: rest) { params["font_size"] = .double(v) }
            if let v = doubleOption("--x", in: rest) { params["x"] = .double(v) }
            if let v = doubleOption("--y", in: rest) { params["y"] = .double(v) }
            if let v = doubleOption("--width", in: rest) { params["width"] = .double(v) }
            if let v = doubleOption("--height", in: rest) { params["height"] = .double(v) }
            return executeAndPrint(AgentRequest(command: "create_sticky", params: params), executor: executor)

        case "add-picture":
            guard let path = rest.first, !path.hasPrefix("--") else {
                writeStderr("Usage: StickitToTheMax --cli add-picture <image-path> [--title <t>] [--color <c>]\n")
                return 2
            }
            var params: [String: JSONValue] = ["image_path": .string(path)]
            if let title = optionValue("--title", in: rest) { params["title"] = .string(title) }
            if let color = optionValue("--color", in: rest) { params["color"] = .string(color) }
            return executeAndPrint(AgentRequest(command: "create_picture_sticky", params: params), executor: executor)

        case "update":
            guard let id = rest.first, !id.hasPrefix("--") else {
                writeStderr("Usage: StickitToTheMax --cli update <uuid> [--title <t>] [--body <b>] [--color <c>] [--done|--active] [--x <n> --y <n> --width <n> --height <n>]\n")
                return 2
            }
            var params: [String: JSONValue] = ["id": .string(id)]
            if let title = optionValue("--title", in: rest) { params["title"] = .string(title) }
            if let body = optionValue("--body", in: rest) { params["body"] = .string(body) }
            if let color = optionValue("--color", in: rest) { params["color"] = .string(color) }
            if rest.contains("--done") { params["is_done"] = .bool(true) }
            if rest.contains("--active") { params["is_done"] = .bool(false) }
            if let v = doubleOption("--font-size", in: rest) { params["font_size"] = .double(v) }
            if let v = doubleOption("--x", in: rest) { params["x"] = .double(v) }
            if let v = doubleOption("--y", in: rest) { params["y"] = .double(v) }
            if let v = doubleOption("--width", in: rest) { params["width"] = .double(v) }
            if let v = doubleOption("--height", in: rest) { params["height"] = .double(v) }
            return executeAndPrint(AgentRequest(command: "update_sticky", params: params), executor: executor)

        case "delete":
            let ids = rest.filter { !$0.hasPrefix("--") }
            guard !ids.isEmpty else {
                writeStderr("Usage: StickitToTheMax --cli delete <uuid> [<uuid>...]\n")
                return 2
            }
            return executeAndPrint(
                AgentRequest(command: "delete_stickies", params: ["ids": .array(ids.map { .string($0) })]),
                executor: executor
            )

        case "delete-done":
            return executeAndPrint(AgentRequest(command: "delete_done_stickies"), executor: executor)

        case "arrange":
            guard let mode = rest.first, !mode.hasPrefix("--") else {
                writeStderr("Usage: StickitToTheMax --cli arrange <grid|columns_by_color|row|column|cascade> [--columns <n>] [--spacing <n>] [--padding <n>] [--sort-by <color|title|created_at|updated_at|is_done>] [--ids <id1,id2>]\n")
                return 2
            }
            var params: [String: JSONValue] = ["mode": .string(mode)]
            if let cols = intOption("--columns", in: rest) { params["columns"] = .int(cols) }
            if let spacing = doubleOption("--spacing", in: rest) { params["spacing"] = .double(spacing) }
            if let padding = doubleOption("--padding", in: rest) { params["padding"] = .double(padding) }
            if let sortBy = optionValue("--sort-by", in: rest) { params["sort_by"] = .string(sortBy) }
            if let idsRaw = optionValue("--ids", in: rest) {
                let ids = idsRaw.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                params["ids"] = .array(ids.map { .string($0) })
            }
            return executeAndPrint(AgentRequest(command: "arrange_stickies", params: params), executor: executor)

        case "visibility":
            guard let arg = rest.first?.lowercased(), (arg == "show" || arg == "hide") else {
                writeStderr("Usage: StickitToTheMax --cli visibility <show|hide>\n")
                return 2
            }
            return executeAndPrint(
                AgentRequest(command: "set_stickies_visibility", params: ["visible": .bool(arg == "show")]),
                executor: executor
            )

        case "drawings":
            let includePoints = rest.contains("--points")
            return executeAndPrint(
                AgentRequest(command: "list_drawings", params: ["include_points": .bool(includePoints)]),
                executor: executor
            )

        case "clear-drawings":
            return executeAndPrint(
                AgentRequest(command: "delete_drawings", params: ["clear_all": .bool(true)]),
                executor: executor
            )

        default:
            writeStderr("Unknown subcommand: \(subcommand)\n")
            printUsage()
            return 2
        }
    }

    private static func executeAndPrint(_ request: AgentRequest, executor: AgentCommandExecutor) -> Int32 {
        let response = executor.execute(request)
        if response.ok, let result = response.result {
            print(result.prettyJSONString())
            return 0
        } else {
            writeStderr("Error: \(response.error ?? "Unknown error")\n")
            return 1
        }
    }

    private static func optionValue(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func doubleOption(_ flag: String, in args: [String]) -> Double? {
        guard let raw = optionValue(flag, in: args) else { return nil }
        return Double(raw)
    }

    private static func intOption(_ flag: String, in args: [String]) -> Int? {
        guard let raw = optionValue(flag, in: args) else { return nil }
        return Int(raw)
    }

    private static func writeStderr(_ text: String) {
        if let data = text.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }

    private static func printUsage() {
        let text = """
        StickitToTheMax CLI & MCP Interface

        Usage:
          StickitToTheMax --mcp                      Run MCP JSON-RPC 2.0 server over stdio
          StickitToTheMax --cli <subcommand> [args]  Run a single CLI command (JSON output)

        Subcommands:
          workspace [--strokes]
          list [--color <c>] [--done|--active] [--query <q>] [--images]
          get <uuid>
          add [--title <t>] [--body <b>] [--color <c>] [--done] [--font-size <n>]
              [--x <n> --y <n> --width <n> --height <n>] [--near <uuid>]
          add-picture <image-path> [--title <t>] [--color <c>]
          update <uuid> [--title <t>] [--body <b>] [--color <c>] [--done|--active]
                 [--font-size <n>] [--x <n> --y <n> --width <n> --height <n>]
          delete <uuid> [<uuid>...]
          delete-done
          arrange <grid|columns_by_color|row|column|cascade>
                  [--columns <n>] [--spacing <n>] [--padding <n>]
                  [--sort-by <color|title|created_at|updated_at|is_done>] [--ids <id1,id2>]
          visibility <show|hide>
          drawings [--points]
          clear-drawings
          mcp-config
          help
        """
        print(text)
    }
}
