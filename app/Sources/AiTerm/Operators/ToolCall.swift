import Foundation
import AiTermCore

enum ToolAnswer: Equatable, Sendable {
    case result(JSONValue), error(String)
    var value: JSONValue? { if case .result(let value) = self { value } else { nil } }
    var message: String? { if case .error(let message) = self { message } else { nil } }
}

struct ToolRefusal: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

struct ToolCall {
    let tool: String, arguments: JSONValue

    init(tool: String, arguments: JSONValue) {
        self.tool = tool; self.arguments = arguments
    }

    func string(_ key: String) throws(ToolRefusal) -> String {
        guard let value = optionalString(key) else { throw ToolRefusal("\(tool) needs `\(key)`.") }
        return value
    }

    func optionalString(_ key: String) -> String? {
        (arguments[key]?.stringValue).said
    }

    func optionalBool(_ key: String) -> Bool? { arguments[key]?.boolValue }
}
