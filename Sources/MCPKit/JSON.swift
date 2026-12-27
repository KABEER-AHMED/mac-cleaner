import Foundation

/// Just enough JSON for JSON-RPC.
public enum JSON: Codable, Sendable, Equatable {
    case null, bool(Bool), int(Int64), number(Double), string(String), array([JSON]), object([String: JSON])

    /// Decoding goes one call deeper per level, so deeply nested input is turned away before it can exhaust the stack.
    static func isTooDeep(_ line: String, limit: Int = 32) -> Bool {
        var depth = 0, inString = false, escaped = false
        for b in line.utf8 {
            if inString { if escaped { escaped = false } else if b == 0x5C { escaped = true } else if b == 0x22 { inString = false }; continue }
            switch b { case 0x22: inString = true; case 0x5B, 0x7B: depth += 1; if depth > limit { return true }; case 0x5D, 0x7D: depth -= 1; default: break }
        }
        return false
    }
    /// JSON-RPC ids and progress tokens are strings or whole numbers.
    var isID: Bool { switch self { case .string, .int: true; default: false } }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int64.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
    public subscript(key: String) -> JSON? { if case .object(let o) = self { o[key] } else { nil } }
    public var string: String? { if case .string(let s) = self { s } else { nil } }
    public var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
    public var double: Double? { switch self { case .int(let i): Double(i); case .number(let d): d; default: nil } }
    public var list: [JSON]? { if case .array(let a) = self { a } else { nil } }
}
extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral v: String) { self = .string(v) }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
    public init(integerLiteral v: Int64) { self = .int(v) }
    public init(arrayLiteral v: JSON...) { self = .array(v) }
    public init(dictionaryLiteral v: (String, JSON)...) { self = .object(Dictionary(v) { $1 }) }
}
