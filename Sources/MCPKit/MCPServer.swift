import Foundation

/// A Model Context Protocol server over standard input and output (JSON-RPC 2.0, one message per line).
public final class MCPServer: Sendable {
    public static let version = "1.0.0"
    /// Newest first. A client asking for something else is offered the newest. (2025-03-26 would need batches, so it is left out.)
    static let protocols = ["2025-11-25", "2025-06-18", "2024-11-05"]

    private let tools: ToolBox
    private let running = Running()
    public init(tools: ToolBox = ToolBox()) { self.tools = tools }

    private actor Running {
        var tasks: [JSONKey: Task<Void, Never>] = [:]
        func add(_ k: JSONKey, _ t: Task<Void, Never>) { tasks[k] = t }
        func remove(_ k: JSONKey) { tasks[k] = nil }
        func cancel(_ k: JSONKey) { tasks[k]?.cancel(); tasks[k] = nil }
        func cancelAll() { for t in tasks.values { t.cancel() }; tasks = [:] }
    }
    private struct JSONKey: Hashable, Sendable { let text: String; init(_ j: JSON) { text = "\(j)" } }

    /// Writes whole lines, one at a time. Nothing else in the process may write to standard output.
    private actor Out {
        func send(_ j: JSON) {
            let enc = JSONEncoder(); enc.outputFormatting = [.withoutEscapingSlashes]
            guard var d = try? enc.encode(j) else { return }
            d.append(0x0A)
            try? FileHandle.standardOutput.write(contentsOf: d)
        }
    }

    public func runOnStandardIO() async {
        signal(SIGPIPE, SIG_IGN)
        let out = Out()
        // readLine blocks, so it gets a thread of its own. It splits on newlines only, as the protocol requires.
        let lines = AsyncStream<String> { c in
            Thread.detachNewThread { while let l = readLine(strippingNewline: true) { c.yield(l) }; c.finish() }
        }
        for await line in lines where !line.isEmpty {
            if JSON.isTooDeep(line) { await out.send(Self.error(.null, -32600, "That message is nested too deeply.")); continue }
            guard let m = try? JSONDecoder().decode(JSON.self, from: Data(line.utf8)) else {
                await out.send(Self.error(.null, -32700, "That wasn't valid JSON.")); continue
            }
            if m["method"]?.string == "notifications/cancelled", m["id"] == nil { guard let id = m["params"]?["requestId"], id.isID else { continue }; await running.cancel(JSONKey(id)); continue }
            guard let id = m["id"], id.isID, m["method"]?.string == "tools/call" else {
                if let reply = await handle(m, notify: { _ in }) { await out.send(reply) }
                continue
            }
            // Tool calls can take a while; the loop stays free for pings and cancellations.
            let key = JSONKey(id), gate = AsyncStream<Void>.makeStream()
            let t = Task {
                for await _ in gate.stream { break }
                let done = Flag()
                let reply = await withTaskCancellationHandler { await handle(m) { n in Task { if !done.isSet { await out.send(n) } } } } onCancel: { done.set() }
                // Progress must not arrive after the answer.
                done.set()
                // A cancelled request gets no answer.
                if !Task.isCancelled, let reply { await out.send(reply) }
                await running.remove(key)
            }
            await running.add(key, t); gate.continuation.yield()
        }
        await running.cancelAll()
    }

    /// Answers one message. nil for notifications, which get no answer.
    public func handle(_ m: JSON, notify: @escaping @Sendable (JSON) -> Void) async -> JSON? {
        guard case .object = m else { return Self.error(.null, -32600, "Expected one JSON-RPC message.") }
        guard let id = m["id"] else { return m["method"]?.string == nil ? Self.error(.null, -32600, "The method is missing.") : nil }
        guard id.isID else { return Self.error(.null, -32600, "The id must be a string or a whole number.") }
        guard let method = m["method"]?.string else { return m["result"] != nil || m["error"] != nil ? nil : Self.error(id, -32600, "The method is missing.") }
        let params = m["params"] ?? .object([:])
        switch method {
        case "initialize":
            let asked = params["protocolVersion"]?.string ?? ""
            return Self.result(id, [
                "protocolVersion": .string(Self.protocols.contains(asked) ? asked : Self.protocols[0]),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "mac-cleaner", "title": "Mac Cleaner", "version": .string(Self.version)],
                "instructions": .string(ToolBox.instructions),
            ])
        case "ping": return Self.result(id, [:])
        case "tools/list": return Self.result(id, ["tools": .array(ToolBox.definitions)])
        case "tools/call":
            guard let name = params["name"]?.string else { return Self.error(id, -32602, "The tool name is missing.") }
            guard ToolBox.names.contains(name) else { return Self.error(id, -32602, "There is no tool called \(name).") }
            let token = params["_meta"]?["progressToken"].flatMap { $0.isID ? $0 : nil }, step = Counter()
            let progress: @Sendable (String) -> Void = { text in
                guard let token else { return }
                notify(["jsonrpc": "2.0", "method": "notifications/progress", "params": ["progressToken": token, "progress": .int(step.next()), "message": .string(text)]])
            }
            do {
                let text = try await tools.call(name, params["arguments"] ?? .object([:]), progress: progress)
                return Self.result(id, ["content": [["type": "text", "text": .string(text)]], "isError": false])
            } catch {
                return Self.result(id, ["content": [["type": "text", "text": .string(error.localizedDescription)]], "isError": true])
            }
        default: return Self.error(id, -32601, "Unknown method: \(method)")
        }
    }

    private final class Flag: @unchecked Sendable { private let l = NSLock(); private var on = false; var isSet: Bool { l.withLock { on } }; func set() { l.withLock { on = true } } }
    private final class Counter: @unchecked Sendable { private let l = NSLock(); private var n: Int64 = 0; func next() -> Int64 { l.withLock { n += 1; return n } } }
    static func result(_ id: JSON, _ r: JSON) -> JSON { ["jsonrpc": "2.0", "id": id, "result": r] }
    static func error(_ id: JSON, _ code: Int64, _ text: String) -> JSON { ["jsonrpc": "2.0", "id": id, "error": ["code": .int(code), "message": .string(text)]] }
}
