import Foundation

/// One item of a tool result.
enum MCPContent: Equatable {
    case text(String)
    case jpeg(Data)
}

/// A tool argument the caller got wrong. The message is shown to the assistant.
struct MCPToolError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// JSON with its keys in the order they were given, so a row reads the same way every time.
indirect enum MCPJSON: Equatable {
    case string(String)
    case int(Int64)
    case bool(Bool)
    case array([MCPJSON])
    case object([Field])

    struct Field: Equatable {
        let key: String
        let value: MCPJSON
    }

    /// An object from fields in order; nil values are left out.
    static func record(_ fields: KeyValuePairs<String, MCPJSON?>) -> MCPJSON {
        record(fields.map { ($0.key, $0.value) })
    }

    static func record(_ fields: [(String, MCPJSON?)]) -> MCPJSON {
        .object(fields.compactMap { key, value in value.map { Field(key: key, value: $0) } })
    }

    static func optional(_ string: String?) -> MCPJSON? { string.map(MCPJSON.string) }

    var text: String {
        switch self {
        case let .string(value): return Self.quoted(value)
        case let .int(value): return String(value)
        case let .bool(value): return value ? "true" : "false"
        case let .array(values): return "[" + values.map(\.text).joined(separator: ",") + "]"
        case let .object(fields):
            return "{" + fields.map { Self.quoted($0.key) + ":" + $0.value.text }.joined(separator: ",") + "}"
        }
    }

    private static func quoted(_ string: String) -> String {
        guard let data = try? JSONEncoder().encode(string), let text = String(data: data, encoding: .utf8) else { return "\"\"" }
        return text
    }
}

extension MCPBridge.Place {
    /// The address, path or window title, under the key that says which it is.
    var fields: [(String, MCPJSON?)] {
        [("url", .optional(url)), ("file", .optional(file)), ("window", .optional(window))]
    }
}
