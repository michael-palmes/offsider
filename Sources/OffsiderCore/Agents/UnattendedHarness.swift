import Foundation

/// Reads Claude Code settings for `doctor --unattended`: `permissions.denyInsteadOfPrompting`, `permissions.ask`, `permissions.allow` and `autoMode.environment`, and nothing else,
/// so an `env` block's tokens are never read into a report.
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

    /// Each ask rule that matches a command an allow rule names: Claude Code checks ask before allow, so that allow never fires.
    static func shadows(allows: [PlanBlockingRules.Finding], asks: [PlanBlockingRules.Finding]) -> [UnattendedFacts.Shadow] {
        var found: [UnattendedFacts.Shadow] = []
        for ask in asks {
            let hidden = allows.filter { allow in
                guard let sample = sample(of: allow.rule) else { return false }
                return PlanBlockingRules.claudeMatches(ask.rule, command: sample)
            }
            if !hidden.isEmpty, !found.contains(where: { $0.ask == ask }) { found.append(UnattendedFacts.Shadow(ask: ask, allows: hidden)) }
        }
        return found
    }

    /// A command the `Bash(...)` allow rule matches, each wildcard filled with one word; nil for a rule that matches nothing or everything.
    static func sample(of rule: String) -> String? {
        guard rule.hasPrefix("Bash("), rule.hasSuffix(")") else { return nil }
        var pattern = String(rule.dropFirst(5).dropLast())
        if pattern.hasSuffix(":*") { pattern = String(pattern.dropLast(2)) + " *" }
        let command = pattern.replacingOccurrences(of: "*", with: "x")
        return PlanBlockingRules.claudeMatches(rule, command: command) ? command : nil
    }

    private static func value(_ key: String, in object: [(String, OrderedJSON)]) -> OrderedJSON? {
        object.first { $0.0 == key }?.1
    }

    private static func strings(_ key: String, in object: [(String, OrderedJSON)]) -> [String] {
        guard case .array(let entries)? = value(key, in: object) else { return [] }
        return entries.compactMap { if case .string(let rule) = $0 { return rule } else { return nil } }
    }
}
