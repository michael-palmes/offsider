import Foundation

/// Reads only `permissions.denyInsteadOfPrompting`, `ask` and `allow` and `autoMode.environment` from Claude Code settings, so an `env` block's tokens never reach a report.
public enum UnattendedHarness {
    /// Where a settings file sits; Claude Code honours `denyInsteadOfPrompting` from user and managed settings only.
    public enum Scope: Equatable, Sendable {
        case user
        case project
        case managed
    }

    public struct File: Sendable {
        public var shown: String
        public var data: Data
        public var scope: Scope

        public init(shown: String, data: Data, scope: Scope) {
            self.shown = shown
            self.data = data
            self.scope = scope
        }
    }

    /// A `true` from user or managed settings turns it on; Claude Code ignores a project file's copy, which is listed in `denyIgnoredIn`.
    public static func read(_ files: [File], commands: [String] = UnattendedRules.runCommands) -> UnattendedFacts.Harness {
        var deny = false
        var ignored: [String] = []
        var asks: [PlanBlockingRules.Finding] = []
        var raw: [PlanBlockingRules.Finding] = []
        var allAsks: [PlanBlockingRules.Finding] = []
        var allows: [PlanBlockingRules.Finding] = []
        var autoMode = false
        var read = 0
        for file in files {
            guard let parsed = try? OrderedJSON.parse(file.data), case .object(let root) = parsed else { continue }
            read += 1
            if case .object(let permissions)? = value("permissions", in: root) {
                if case .bool(true)? = value("denyInsteadOfPrompting", in: permissions) {
                    if file.scope == .project { ignored.append(file.shown) } else { deny = true }
                }
                for rule in strings("ask", in: permissions) {
                    let finding = PlanBlockingRules.Finding(file: file.shown, rule: rule)
                    allAsks.append(finding)
                    if commands.contains(where: { PlanBlockingRules.claudeMatches(rule, command: $0) }) {
                        asks.append(finding)
                    } else if UnattendedRules.rawCommands.contains(where: { PlanBlockingRules.claudeMatches(rule, command: $0) }) {
                        raw.append(finding)
                    }
                }
                allows += strings("allow", in: permissions).map { PlanBlockingRules.Finding(file: file.shown, rule: $0) }
            }
            if case .object(let mode)? = value("autoMode", in: root), case .array(let lines)? = value("environment", in: mode) {
                autoMode = autoMode || lines.contains { if case .string(let line) = $0 { return line.lowercased().contains("offsider") } else { return false } }
            }
        }
        return UnattendedFacts.Harness(
            denyInsteadOfPrompting: read == 0 ? nil : deny, denyIgnoredIn: deny ? [] : ignored, asks: asks, rawAsks: raw, shadowed: shadows(allows: allows, asks: allAsks),
            autoModeNamesOffsider: read == 0 ? nil : autoMode, filesRead: read
        )
    }

    /// Each ask rule that matches commands an allow rule names, unless it only carves a narrower ask out of a broader allow: Claude Code checks ask before allow.
    static func shadows(allows: [PlanBlockingRules.Finding], asks: [PlanBlockingRules.Finding]) -> [UnattendedFacts.Shadow] {
        var found: [UnattendedFacts.Shadow] = []
        for ask in asks {
            guard let askForms = forms(of: ask.rule) else { continue }
            let hidden = allows.filter { allow in
                guard let allowForms = forms(of: allow.rule) else { return false }
                if let sample = sample(of: allow.rule), PlanBlockingRules.claudeMatches(ask.rule, command: sample) { return true }
                if let sample = sample(of: ask.rule), PlanBlockingRules.claudeMatches(allow.rule, command: sample) { return false }
                let named = (askForms + allowForms).allSatisfy { !$0.hasPrefix("*") }
                return named && askForms.contains { a in allowForms.contains { overlap(Array(a.unicodeScalars), Array($0.unicodeScalars)) } }
            }
            if !hidden.isEmpty, !found.contains(where: { $0.ask == ask }) { found.append(UnattendedFacts.Shadow(ask: ask, allows: hidden)) }
        }
        return found
    }

    /// A command the `Bash(...)` rule matches, each wildcard filled with one word; nil for a rule that matches nothing or everything.
    static func sample(of rule: String) -> String? {
        guard let pattern = forms(of: rule)?.first else { return nil }
        let command = pattern.replacingOccurrences(of: "*", with: "x")
        return PlanBlockingRules.claudeMatches(rule, command: command) ? command : nil
    }

    /// The rule's wildcard pattern, plus the bare command a lone trailing ` *` also matches; nil when it is not a `Bash(...)` rule about some command.
    static func forms(of rule: String) -> [String]? {
        guard rule.hasPrefix("Bash("), rule.hasSuffix(")") else { return nil }
        var pattern = String(rule.dropFirst(5).dropLast())
        if pattern.hasSuffix(":*") { pattern = String(pattern.dropLast(2)) + " *" }
        guard pattern.contains(where: { $0 != "*" && $0 != " " }) else { return nil }
        let bare = pattern.hasSuffix(" *") && pattern.filter { $0 == "*" }.count == 1
        return bare ? [pattern, String(pattern.dropLast(2))] : [pattern]
    }

    /// Whether some command matches both wildcard patterns, where `*` stands for any text.
    static func overlap(_ p: [Unicode.Scalar], _ q: [Unicode.Scalar]) -> Bool {
        var memo: [Int: Bool] = [:]
        func meets(_ i: Int, _ j: Int) -> Bool {
            let key = i * (q.count + 1) + j
            if let known = memo[key] { return known }
            let result: Bool
            if i == p.count, j == q.count {
                result = true
            } else if i < p.count, p[i] == "*" {
                result = meets(i + 1, j) || (j < q.count && meets(i, j + 1))
            } else if j < q.count, q[j] == "*" {
                result = meets(i, j + 1) || (i < p.count && meets(i + 1, j))
            } else {
                result = i < p.count && j < q.count && p[i] == q[j] && meets(i + 1, j + 1)
            }
            memo[key] = result
            return result
        }
        return meets(0, 0)
    }

    private static func value(_ key: String, in object: [(String, OrderedJSON)]) -> OrderedJSON? {
        object.first { $0.0 == key }?.1
    }

    private static func strings(_ key: String, in object: [(String, OrderedJSON)]) -> [String] {
        guard case .array(let entries)? = value(key, in: object) else { return [] }
        return entries.compactMap { if case .string(let rule) = $0 { return rule } else { return nil } }
    }
}
