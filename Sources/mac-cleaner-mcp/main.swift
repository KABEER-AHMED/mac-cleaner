import Darwin
import MCPKit

if CommandLine.arguments.contains("--version") { print("mac-cleaner-mcp \(MCPServer.version)"); exit(0) }
await MCPServer().runOnStandardIO()
