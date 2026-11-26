import Foundation

/// Reads Claude Code settings for `doctor --unattended`: `permissions.denyInsteadOfPrompting`, `permissions.ask` and `autoMode.environment`, and nothing else,
/// so an `env` block's tokens are never read into a report.
public enum UnattendedHarness {
    /// `files` are the user's settings first, then managed settings, each as shown and its bytes; a later file's `denyInsteadOfPrompting` wins.
    public static func read(_ files: [(shown: String, data: Data)], commands: [String] = UnattendedRules.runCommands) -> UnattendedFacts.Harness {
        var deny: Bool?
        var asks: [PlanBlockingRules.Finding] = []
        var raw: [PlanBlockingRules.Finding] = []
        var autoMode: Bool?
        var read = 0
        for file in files {
            guard let parsed = try? OrderedJSON.parse(file.data), case .object(let root) = parsed else { continue }
            read += 1
            if case .object(let permissions)? = value("permissions", in: root) {
                if case .bool(let on)? = value("denyInsteadOfPrompting", in: permissions) { deny = on }
                if case .array(let rules)? = value("ask", in: permissions) {
                    for case .string(let rule) in rules {
                        if commands.contains(where: { PlanBlockingRules.claudeMatches(rule, command: $0) }) {
                            asks.append(PlanBlockingRules.Finding(file: file.shown, rule: rule))
                        } else if UnattendedRules.rawCommands.contains(where: { PlanBlockingRules.claudeMatches(rule, command: $0) }) {
                            raw.append(PlanBlockingRules.Finding(file: file.shown, rule: rule))
                        }
                    }
                }
            }
            if case .object(let mode)? = value("autoMode", in: root), case .array(let lines)? = value("environment", in: mode) {
                let names = lines.contains { if case .string(let line) = $0 { return line.lowercased().contains("offsider") } else { return false } }
                autoMode = (autoMode ?? false) || names
            }
        }
        return UnattendedFacts.Harness(denyInsteadOfPrompting: read == 0 ? nil : (deny ?? false), asks: asks, rawAsks: raw, autoModeNamesOffsider: read == 0 ? nil : (autoMode ?? false), filesRead: read)
    }

    private static func value(_ key: String, in object: [(String, OrderedJSON)]) -> OrderedJSON? {
        object.first { $0.0 == key }?.1
    }
}
