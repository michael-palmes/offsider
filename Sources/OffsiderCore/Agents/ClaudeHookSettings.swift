import Foundation

/// The `Bash` PreToolUse group `offsider init` keeps in Claude Code's settings, one `if` filter per entry so other commands start no process.
public enum ClaudeHookSettings {
    public static let subcommand = "agent-hook claude"
    /// Seconds; past it Claude Code goes on as if there were no hook, or refuses the call behind a `blockingFilters` entry.
    public static let timeout = 10

    /// One per entry: Claude Code takes a single rule in each `if`. `* adb *` and `* devicectl *` reach a raw tool behind `env` or `sudo`.
    public static let filters = [
        "Bash(offsider *)", "Bash(*/offsider *)", "Bash(adb *)", "Bash(*/adb *)", "Bash(* adb *)", "Bash(devicectl *)", "Bash(*/devicectl *)", "Bash(* devicectl *)",
        "Bash(xcrun devicectl *)", "Bash(*/xcrun devicectl *)",
    ]

    /// Filters with no static ask rule behind them: there a hook that fails, times out or is missing blocks the call, so a raw tool run by path is never let through.
    public static let blockingFilters: Set<String> = ["Bash(*/adb *)", "Bash(*/devicectl *)", "Bash(*/xcrun devicectl *)"]

    /// `'/opt/homebrew/bin/offsider' agent-hook claude`, quoted only when the path needs it.
    public static func command(executable: String) -> String {
        let plain = executable.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || "/._-+@".unicodeScalars.contains($0)) }
        let shown = plain && !executable.isEmpty ? executable : "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return shown + " " + subcommand
    }

    /// True for an entry init wrote, whichever binary it names.
    static func isOffsiderEntry(_ entry: OrderedJSON) -> Bool {
        guard case .object(let members) = entry, case .string(let command)? = members.first(where: { $0.0 == "command" })?.1 else { return false }
        return command == subcommand || command.hasSuffix(" " + subcommand)
    }

    static func group(command: String) -> OrderedJSON {
        .object([
            ("matcher", .string("Bash")),
            ("hooks", .array(filters.map { filter in
                let failure: [(String, OrderedJSON)] = blockingFilters.contains(filter) ? [("onFailure", .string("block"))] : []
                return .object([("type", .string("command")), ("if", .string(filter)), ("command", .string(command)), ("timeout", .integer(timeout))] + failure)
            })),
        ])
    }

    /// The executable an installed entry runs, unquoted; nil when there is none.
    static func installedExecutable(_ root: [(String, OrderedJSON)]) -> String? {
        for group in preToolUse(root) ?? [] {
            guard case .object(let members) = group, case .array(let hooks)? = members.first(where: { $0.0 == "hooks" })?.1 else { continue }
            for hook in hooks where isOffsiderEntry(hook) {
                guard case .object(let fields) = hook, case .string(let command)? = fields.first(where: { $0.0 == "command" })?.1 else { continue }
                var path = String(command.dropLast(subcommand.count)).trimmingCharacters(in: .whitespaces)
                if path.hasPrefix("'"), path.hasSuffix("'"), path.count >= 2 { path = String(path.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'") }
                return path.isEmpty ? "offsider" : path
            }
        }
        return nil
    }

    static func preToolUse(_ root: [(String, OrderedJSON)]) -> [OrderedJSON]? {
        guard case .object(let hooks)? = root.first(where: { $0.0 == "hooks" })?.1, case .array(let groups)? = hooks.first(where: { $0.0 == "PreToolUse" })?.1 else { return nil }
        return groups
    }

    /// Swaps init's entries for one current group where the first was (none without `command`); nil when nothing changes, and other hooks stay.
    static func apply(_ root: [(String, OrderedJSON)], command: String?) throws -> [(String, OrderedJSON)]? {
        var root = root
        var hooks: [(String, OrderedJSON)] = []
        let hooksIndex = root.firstIndex { $0.0 == "hooks" }
        if let hooksIndex {
            guard case .object(let members) = root[hooksIndex].1 else { throw AgentPermissionRules.MergeError.malformed("has a hooks value that is not an object") }
            hooks = members
        }
        var groups: [OrderedJSON] = []
        let listIndex = hooks.firstIndex { $0.0 == "PreToolUse" }
        if let listIndex {
            guard case .array(let entries) = hooks[listIndex].1 else { throw AgentPermissionRules.MergeError.malformed("has a hooks.PreToolUse value that is not a list") }
            groups = entries
        }
        var kept: [OrderedJSON] = []
        var position: Int?
        for group in groups {
            guard case .object(var members) = group, let index = members.firstIndex(where: { $0.0 == "hooks" }), case .array(let entries) = members[index].1 else {
                kept.append(group)
                continue
            }
            let others = entries.filter { !isOffsiderEntry($0) }
            guard others.count < entries.count else {
                kept.append(group)
                continue
            }
            if position == nil { position = kept.count }
            if !others.isEmpty {
                members[index].1 = .array(others)
                kept.append(.object(members))
            }
        }
        if let command { kept.insert(group(command: command), at: position ?? kept.count) }
        guard kept.map({ $0.rendered(compact: true) }) != groups.map({ $0.rendered(compact: true) }) else { return nil }
        if kept.isEmpty {
            if let listIndex { hooks.remove(at: listIndex) }
        } else if let listIndex {
            hooks[listIndex].1 = .array(kept)
        } else {
            hooks.append(("PreToolUse", .array(kept)))
        }
        if hooks.isEmpty {
            if let hooksIndex { root.remove(at: hooksIndex) }
        } else if let hooksIndex {
            root[hooksIndex].1 = .object(hooks)
        } else {
            root.append(("hooks", .object(hooks)))
        }
        return root
    }

    public enum State: Equatable, Sendable {
        case missing
        /// Installed with other filters, timeout or shape than this build writes.
        case outdated
        case current(executable: String)
    }

    /// What `doctor`'s `install.hook` reads in a settings document.
    public static func state(_ data: Data?) -> State {
        guard let data, let parsed = try? OrderedJSON.parse(data), case .object(let root) = parsed, let executable = installedExecutable(root) else { return .missing }
        let current = (try? apply(root, command: command(executable: executable))) ?? nil
        return current == nil ? .current(executable: executable) : .outdated
    }

    /// `install.hook`.
    public static func doctorVerdict(detected: Bool, state: State, runs: Bool) -> DoctorRules.Verdict {
        guard detected else { return (.skip, "No Claude Code folder found", nil) }
        let fix = "Run offsider init --rules-only."
        switch state {
        case .missing: return (.warn, "Claude Code lacks Offsider's agent hook, so Offsider commands can prompt", fix)
        case .outdated: return (.warn, "Claude Code has an older Offsider agent hook", fix)
        case .current(let executable) where !runs:
            return (.warn, "Claude Code's Offsider hook runs \(TerminalText.quoted(executable, cap: 200)), which is not there, so Claude Code refuses lines naming adb or devicectl by path and lines it cannot split", fix)
        case .current:
            break
        }
        return (.pass, "Claude Code runs Offsider's agent hook", nil)
    }
}
