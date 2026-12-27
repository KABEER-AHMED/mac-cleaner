import Foundation

public struct ToolResult: Sendable { public let status: Int32, output: String }

public protocol ToolRunning: Sendable { func run(_ command: ToolCommand) async -> ToolResult }

public extension ToolCommand {
    /// Exact program and arguments, no shell. nil if the tool is missing or an argument looks wrong.
    func resolved() -> (program: String, arguments: [String])? {
        func first(_ c: [String]) -> String? { c.first { FileManager.default.isExecutableFile(atPath: $0) } }
        let docker = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker"]
        switch self {
        case .deleteSimulatorRuntime(let uuid):
            guard UUID(uuidString: uuid) != nil else { return nil }
            return ("/usr/bin/xcrun", ["simctl", "runtime", "delete", uuid])
        case .deleteUnavailableSimulators: return ("/usr/bin/xcrun", ["simctl", "delete", "unavailable"])
        case .dockerPruneBuildCache: return first(docker).map { ($0, ["builder", "prune", "--force"]) }
        case .dockerPruneUnusedImages: return first(docker).map { ($0, ["image", "prune", "--all", "--force"]) }
        case .ollamaRemove(let m):
            guard m.range(of: #"^[A-Za-z0-9][A-Za-z0-9._/:-]{0,200}$"#, options: .regularExpression) != nil, !m.contains("..") else { return nil }
            return first(["/usr/local/bin/ollama", "/opt/homebrew/bin/ollama", "/Applications/Ollama.app/Contents/Resources/ollama"]).map { ($0, ["rm", m]) }
        case .condaClean: return first(["/opt/anaconda3/bin/conda"]).map { ($0, ["clean", "--all", "--yes"]) }
        case .brewCleanup: return first(["/opt/homebrew/bin/brew"]).map { ($0, ["cleanup", "--prune=all"]) }
        }
    }
    /// What the user sees before agreeing.
    var displayText: String { resolved().map { ([($0.program as NSString).lastPathComponent] + $0.arguments).joined(separator: " ") } ?? "Tool not available" }
}

/// Runs a program with a timeout, never through a shell. Used for the tools above and for read-only queries.
public enum ProcessRunner {
    public static func run(_ program: String, _ arguments: [String], timeout: TimeInterval = 30) async -> ToolResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process(), pipe = Pipe()
                p.executableURL = URL(fileURLWithPath: program)
                p.arguments = arguments
                p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin", "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8", "HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_AUTOREMOVE": "1",
                                 // Homebrew reports every command to its analytics server otherwise.
                                 "HOMEBREW_NO_ANALYTICS": "1"]
                p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { return cont.resume(returning: ToolResult(status: -1, output: error.localizedDescription)) }
                let killer = DispatchWorkItem { p.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit(); killer.cancel()
                cont.resume(returning: ToolResult(status: p.terminationReason == .uncaughtSignal ? -2 : p.terminationStatus, output: String(decoding: data, as: UTF8.self)))
            }
        }
    }
}

public struct LiveToolRunner: ToolRunning {
    public init() {}
    public func run(_ command: ToolCommand) async -> ToolResult {
        guard let r = command.resolved() else { return ToolResult(status: -1, output: "Tool not available") }
        return await ProcessRunner.run(r.program, r.arguments, timeout: 900)
    }
}
