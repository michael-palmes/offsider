import Foundation

/// One element `describe-ui --find` matched, already masked as `describe-ui` shows it.
public struct FoundElement: Equatable, Sendable {
    public let node: UINode
    public let onScreen: Bool
    /// What stops a tap reaching it, such as `covered by "Banner"`; nil when nothing does.
    public let coveredBy: String?

    public init(node: UINode, onScreen: Bool, coveredBy: String?) {
        var node = node
        node.children = []
        self.node = node
        self.onScreen = onScreen
        self.coveredBy = coveredBy
    }
}

/// What `describe-ui --find` prints: the matching elements alone, one short line each, or one compact JSON object.
public struct FindReport: Equatable, Sendable {
    public static let maxElements = 20

    public let selector: String
    public let elements: [FoundElement]

    public init(selector: String, elements: [FoundElement]) {
        self.selector = selector
        self.elements = elements
    }

    private var shown: ArraySlice<FoundElement> { elements.prefix(Self.maxElements) }
    private var more: Int { max(elements.count - Self.maxElements, 0) }

    /// `button "Save" id=save (16,700 343x44)`, then `off screen` or `covered by …` when a tap would not reach it.
    public func text() -> String {
        var lines = shown.map { found -> String in
            var line = UITreeRenderer.line(found.node, [.id, .label, .value, .frame, .enabled, .state])
            if !found.onScreen { line += " off screen" }
            if let cover = found.coveredBy { line += " " + TerminalText.line(cover, keepsTab: false) }
            return line
        }
        if more > 0 { lines.append("# and \(more) more; narrow with --element-type or --id") }
        return lines.joined(separator: "\n") + "\n"
    }

    /// `{"selector":"id=save","count":1,"elements":[{"role":"button","id":"save","label":"Save","value":null,"enabled":true,"onScreen":true,"coveredBy":null,"frame":{...}}]}`.
    public func jsonLine() -> String {
        let members: [(String, OrderedJSON)] = [
            ("ok", .bool(true)),
            ("selector", .string(selector)),
            ("count", .integer(elements.count)),
            ("elements", .array(shown.map(Self.json))),
        ]
        return UntrustedPaths.marked(.object(members), Self.untrustedPaths).rendered(compact: true)
    }

    static let untrustedPaths = UntrustedPaths.under("elements[]", ["id", "label", "value", "coveredBy"])

    private static func json(_ found: FoundElement) -> OrderedJSON {
        let node = found.node
        return .object([
            ("role", .string(node.role.rawValue)),
            ("id", .optional(node.id, OrderedJSON.string)),
            ("label", .optional(node.label, OrderedJSON.string)),
            ("value", .optional(node.value, OrderedJSON.string)),
            ("enabled", .optional(node.enabled, OrderedJSON.bool)),
            ("onScreen", .bool(found.onScreen)),
            ("coveredBy", .optional(found.coveredBy, OrderedJSON.string)),
            ("frame", node.frame.map(\.jsonValue) ?? .null),
        ])
    }
}
