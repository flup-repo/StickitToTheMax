import AppKit
import Foundation

let cliArguments = Array(CommandLine.arguments.dropFirst())

if cliArguments.first == "--mcp" {
    let server = MCPServer()
    server.runStdioLoop()
    exit(0)
}

if cliArguments.first == "--cli" || cliArguments.first == "cli" {
    let exitCode = AgentCLI.run(arguments: Array(cliArguments.dropFirst()))
    exit(exitCode)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let delegate = AppDelegate()
app.delegate = delegate
app.run()
