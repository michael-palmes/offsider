import Foundation

/// JSON with object keys kept in insertion order, which `JSONEncoder` does not guarantee.
enum OrderedJSON {
    case object([(String, OrderedJSON)])
    case array([OrderedJSON])
    case string(String)
    case number(Double)
    case integer(Int)
    case bool(Bool)
    case null

    static func optional<T>(_ value: T?, _ wrap: (T) -> OrderedJSON) -> OrderedJSON {
        value.map(wrap) ?? .null
    }

    /// Every string value passed through `change`; keys stay as they are.
    func mappingStrings(_ change: (String) -> String) -> OrderedJSON {
        switch self {
        case .object(let members): return .object(members.map { ($0.0, $0.1.mappingStrings(change)) })
        case .array(let elements): return .array(elements.map { $0.mappingStrings(change) })
        case .string(let value): return .string(change(value))
        case .number, .integer, .bool, .null: return self
        }
    }

    /// Pretty-printed with two-space indents, or on one line with no spaces when `compact`.
    func rendered(compact: Bool = false) -> String {
        var output = ""
        if compact {
            writeCompact(to: &output)
        } else {
            write(to: &output, indent: 0)
        }
        return output
    }

    private func writeCompact(to output: inout String) {
        switch self {
        case .object(let members):
            output += "{"
            for (index, member) in members.enumerated() {
                if index > 0 { output += "," }
                Self.writeString(member.0, to: &output)
                output += ":"
                member.1.writeCompact(to: &output)
            }
            output += "}"
        case .array(let elements):
            output += "["
            for (index, element) in elements.enumerated() {
                if index > 0 { output += "," }
                element.writeCompact(to: &output)
            }
            output += "]"
        default:
            write(to: &output, indent: 0)
        }
    }

    private func write(to output: inout String, indent: Int) {
        switch self {
        case .object(let members):
            guard !members.isEmpty else {
                output += "{}"
                return
            }
            let inner = String(repeating: " ", count: indent + 2)
            output += "{\n"
            for (index, member) in members.enumerated() {
                output += inner
                Self.writeString(member.0, to: &output)
                output += ": "
                member.1.write(to: &output, indent: indent + 2)
                output += index == members.count - 1 ? "\n" : ",\n"
            }
            output += String(repeating: " ", count: indent) + "}"
        case .array(let elements):
            guard !elements.isEmpty else {
                output += "[]"
                return
            }
            let inner = String(repeating: " ", count: indent + 2)
            output += "[\n"
            for (index, element) in elements.enumerated() {
                output += inner
                element.write(to: &output, indent: indent + 2)
                output += index == elements.count - 1 ? "\n" : ",\n"
            }
            output += String(repeating: " ", count: indent) + "]"
        case .string(let value):
            Self.writeString(value, to: &output)
        case .number(let value):
            output += Self.formatNumber(value)
        case .integer(let value):
            output += String(value)
        case .bool(let value):
            output += value ? "true" : "false"
        case .null:
            output += "null"
        }
    }

    static func formatNumber(_ value: Double) -> String {
        guard value.isFinite else { return "null" }
        if value == value.rounded(), abs(value) < 1e15 {
            return String(Int64(value))
        }
        return String(value)
    }

    /// Quotes and escapes `value`; terminal hazards (escape, bidi, invisible and tag characters) become `\uXXXX`.
    static func writeString(_ value: String, to output: inout String) {
        output += "\""
        if TerminalText.isJSONClean(value) {
            output += value
        } else {
            var previous: Unicode.Scalar?
            for scalar in value.unicodeScalars {
                defer { previous = scalar }
                switch scalar {
                case "\"": output += "\\\""
                case "\\": output += "\\\\"
                case _ where TerminalText.isHazard(scalar, after: previous):
                    TerminalText.appendEscape(scalar, to: &output)
                default:
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        output += "\""
    }
}

/// The nesting depth and object count of raw JSON, read in one pass over the bytes without building it.
public enum JSONShape {
    /// Container levels a raw tree may nest: each tree level takes about two (the node and its children), plus the envelope.
    public static let maxDepth = UITreeLimits.maxDepth * 2 + 8
    /// Objects a raw tree may hold: a node with its frame and a few attribute objects.
    public static let maxObjects = UITreeLimits.maxNodes * 4

    /// Why `data` is too deep or too large, or nil when it fits.
    public static func refusal(_ data: Data, maxDepth: Int = maxDepth, maxObjects: Int = maxObjects) -> String? {
        var depth = 0
        var objects = 0
        var inString = false
        var escaped = false
        for byte in data {
            if inString {
                if escaped { escaped = false } else if byte == 0x5C { escaped = true } else if byte == 0x22 { inString = false }
                continue
            }
            switch byte {
            case 0x22: inString = true
            case 0x7B, 0x5B:
                depth += 1
                if byte == 0x7B { objects += 1 }
                if depth > maxDepth { return "it nests deeper than \(maxDepth) levels" }
                if objects > maxObjects { return "it holds more than \(maxObjects.formatted()) objects" }
            case 0x7D, 0x5D: depth -= 1
            default: break
            }
        }
        return nil
    }
}
