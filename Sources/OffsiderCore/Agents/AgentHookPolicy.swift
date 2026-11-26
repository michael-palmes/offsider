import Foundation

/// What `offsider agent-hook claude` answers for one Bash call: Offsider commands run without a prompt on simulators, emulators and test devices,
/// person-only shapes are refused with the command a person runs, and a prompt is left only for raw adb or devicectl and for the few
/// state changes aimed at a phone that is not a test device. Offsider's own gates still decide inside every command; the hook never loosens one.
public enum AgentHookPolicy {
    public enum Decision: String, Equatable, Sendable {
        case allow
        case ask
        case deny
        /// No answer: Claude Code's rules and mode decide, as if there were no hook.
        case none
    }

    /// Where a command's `--device` points, as the CLI resolves it from the allow-list and the AVD folder.
    public enum Target: Equatable, Sendable {
        case noDevice
        /// A simulator or an emulator.
        case virtual
        /// A phone a person added as a test device, which managed policy leaves so.
        case testDevice(platform: DevicePlatform, key: String)
        /// A phone a person allowed that is not a test device.
        case phone(platform: DevicePlatform, key: String)
        /// A phone Offsider will refuse, or an id the hook cannot place; never allowed by the hook.
        case unplaced
    }

    /// What the hook decided for one Offsider command in the line, for the audit trail and an evidence run.
    public struct Judged: Equatable, Sendable {
        public let path: String
        public let target: Target
        public let decision: Decision
        /// A stable code: `person_only`, `personal_phone`, `raw_tool`, `unreadable`.
        public let code: String?
    }

    public struct Verdict: Equatable, Sendable {
        public let decision: Decision
        public let reason: String?
        public let judged: [Judged]

        public init(_ decision: Decision, reason: String? = nil, judged: [Judged] = []) {
            self.decision = decision
            self.reason = reason
            self.judged = judged
        }
    }

    /// What the call can see beyond the command line.
    public struct Context: Sendable {
        /// Claude Code will not prompt (`permissions.denyInsteadOfPrompting`, or `dontAsk` mode), so an ask becomes a deny with its reason.
        public var unattended: Bool
        /// Command paths Offsider has, such as `tap` or `app install`, for naming nested commands.
        public var knownPaths: Set<String>
        public var resolve: @Sendable (String) -> Target

        public init(unattended: Bool, knownPaths: Set<String>, resolve: @escaping @Sendable (String) -> Target) {
            self.unattended = unattended
            self.knownPaths = knownPaths
            self.resolve = resolve
        }
    }

    /// The tools the hook is registered for, as Claude Code's `if` filters name them.
    public static let watchedTools = ["offsider", "adb", "devicectl"]

    /// Commands that never change anything and may share a line with Offsider in a pipe or a list.
    static let benign: Set<String> = ["cd", "sleep", "true", ":", "jq", "head", "tail", "grep", "wc", "cut", "tr"]

    /// Prefixes a command may carry without losing the hook's allow; anything else leaves the call to Claude Code.
    static let safeAssignments: Set<String> = ["OFFSIDER_WAIT_LOCK", "OFFSIDER_TIMINGS", "OFFSIDER_LEASE", "OFFSIDER_DEVICE", "OFFSIDER_MASK_SECURE", "OFFSIDER_OUTPUT"]

    static let maskOff: Set<String> = ["0", "false", "no", "off"]

    public static func evaluate(_ line: String, context: Context) -> Verdict {
        guard let parsed = ShellCommandLine.parse(line) else {
            return mentionsWatchedTool(line) ? unreadable(context: context) : Verdict(.none)
        }
        var judged: [Judged] = []
        var denial: String?
        var asking: String?
        var allows = true
        for command in parsed.commands {
            guard let name = command.words.first else {
                allows = false
                continue
            }
            let tool = name.expands ? nil : (name.text as NSString).lastPathComponent
            if name.expands || isWrapper(command) {
                if mentionsWatchedTool(command.words.map(\.text).joined(separator: " ")) || name.expands && mentionsWatchedTool(line) {
                    let verdict = unreadable(context: context)
                    if verdict.decision == .deny { denial = denial ?? verdict.reason } else { asking = asking ?? verdict.reason }
                }
                allows = false
                continue
            }
            switch tool {
            case "offsider":
                let one = offsider(command, pathForm: name.text.contains("/"), context: context)
                judged.append(one.judged)
                switch one.judged.decision {
                case .deny: denial = denial ?? one.reason
                case .ask: asking = asking ?? one.reason
                case .none: allows = false
                case .allow: break
                }
            case "adb", "devicectl":
                allows = false
                if context.unattended { denial = denial ?? rawToolReason(tool ?? "adb") }
            case "xcrun" where command.words.dropFirst().contains(where: { $0.text == "devicectl" }):
                allows = false
                if context.unattended { denial = denial ?? rawToolReason("devicectl") }
            default:
                if !(tool.map(benign.contains) ?? false) || !command.assignments.isEmpty || !safeRedirections(command) { allows = false }
            }
        }
        if let denial { return Verdict(.deny, reason: denial, judged: judged) }
        if let asking {
            return context.unattended ? Verdict(.deny, reason: asking + " " + unattendedNote, judged: judged) : Verdict(.ask, reason: asking, judged: judged)
        }
        guard allows, !judged.isEmpty else { return Verdict(.none, judged: judged) }
        return Verdict(.allow, reason: "Offsider's own checks cover this command.", judged: judged)
    }

    // MARK: Offsider commands

    static func offsider(_ command: ShellCommandLine.Command, pathForm: Bool, context: Context) -> (judged: Judged, reason: String?) {
        let args = Array(command.words.dropFirst())
        let words = args.map(\.text)
        let path = commandPath(words, known: context.knownPaths)
        let flags = Set(words.filter { $0.hasPrefix("-") }.map { $0.split(separator: "=", maxSplits: 1).first.map(String.init) ?? $0 })
        let device = deviceValue(args, assignments: command.assignments)
        let target: Target = switch device {
        case .none: .noDevice
        case .some(.none): .unplaced
        case .some(.some(let id)): context.resolve(id)
        }
        func result(_ decision: Decision, _ code: String? = nil, _ reason: String? = nil) -> (Judged, String?) {
            (Judged(path: path, target: target, decision: decision, code: code), reason)
        }
        if words.first == "help" || flags.contains("--help") || flags.contains("-h") || flags.contains("--version") {
            return result(pathForm ? .none : .allow)
        }
        if let why = personOnly(words, flags: flags, assignments: command.assignments) {
            return result(.deny, "person_only", why)
        }
        if command.assignments.contains(where: { isVariable($0.value) }) || args.contains(where: isVariable) {
            let verdict = unreadable(context: context)
            return result(verdict.decision, "unreadable", verdict.reason)
        }
        if case .phone = target, let what = personalPhoneAsk(words, flags: flags) {
            return result(.ask, "personal_phone", "\(what) on a phone that is not a test device, so a person approves it. A person can add it as a test device with `offsider devices add`.")
        }
        if pathForm || target == .unplaced || !command.assignments.allSatisfy(safeAssignment) || !safeRedirections(command) {
            return result(.none)
        }
        return result(.allow)
    }

    /// A word the shell fills in from a variable, so the hook cannot know what Offsider will see.
    static func isVariable(_ word: ShellCommandLine.Word) -> Bool {
        word.expands && word.text.contains("$")
    }

    /// `tap`, `app install` or `rn logbox`: the first word, and the second when Offsider has that nested command.
    static func commandPath(_ words: [String], known: Set<String>) -> String {
        guard let first = words.first, !first.hasPrefix("-") else { return "" }
        if words.count > 1, known.contains("\(first) \(words[1])") { return "\(first) \(words[1])" }
        return first
    }

    /// The last `--device` value (nil inside: it expands, so the hook cannot place it), else `OFFSIDER_DEVICE`; nil when neither is given.
    static func deviceValue(_ args: [ShellCommandLine.Word], assignments: [(name: String, value: ShellCommandLine.Word)]) -> String?? {
        var found: String??
        var index = 0
        while index < args.count {
            let word = args[index]
            if word.text == "--device" {
                if index + 1 < args.count {
                    let value = args[index + 1]
                    found = .some(value.expands ? nil : value.text)
                    index += 2
                    continue
                }
                found = .some(nil)
            } else if word.text.hasPrefix("--device=") {
                found = .some(word.expands ? nil : String(word.text.dropFirst("--device=".count)))
            }
            index += 1
        }
        if let found { return found }
        if let assigned = assignments.last(where: { $0.name == "OFFSIDER_DEVICE" }) {
            return .some(assigned.value.expands ? nil : assigned.value.text)
        }
        return nil
    }

    static func safeAssignment(_ assignment: (name: String, value: ShellCommandLine.Word)) -> Bool {
        guard safeAssignments.contains(assignment.name) else { return false }
        if assignment.name == "OFFSIDER_OUTPUT" { return assignment.value.text == "agent" }
        return true
    }

    /// Redirections that write no file: `2>&1`, `>&2` and anything sent to `/dev/null`.
    static func safeRedirections(_ command: ShellCommandLine.Command) -> Bool {
        command.redirections.allSatisfy { redirection in
            guard !redirection.target.expands else { return false }
            if redirection.target.text == "/dev/null" { return !redirection.operation.hasPrefix("<") }
            return redirection.operation.hasSuffix(">&") && ["1", "2"].contains(redirection.target.text)
        }
    }

    // MARK: Buckets

    /// A shape only a person may run, with the reason; nil for anything else. Offsider refuses each by itself too.
    public static func personOnly(_ words: [String], flags: Set<String>, assignments: [(name: String, value: ShellCommandLine.Word)] = []) -> String? {
        let first = words.first ?? ""
        let second = words.count > 1 ? words[1] : ""
        let person = { (what: String, command: String) in
            "\(what): only a person at their own terminal may run this, so Offsider will not run it for an agent. Ask the user to run `\(command)` themselves."
        }
        let plan = "Allowing a physical device needs a person at their own terminal, so Offsider will not run it for an agent. Run `offsider devices add --plan --json` and give the user the one command it prints."
        if assignments.contains(where: { $0.name == "OFFSIDER_MASK_SECURE" && maskOff.contains($0.value.text.lowercased()) }) {
            return person("Turning the password mask off", "OFFSIDER_MASK_SECURE=0 offsider \(first)")
        }
        switch (first, second) {
        case ("devices", "add") where !flags.contains("--plan"):
            return plan
        case ("credential", "join"): return person("Linking saved logins between apps", "offsider credential join")
        case ("unlock-code", "set"): return person("Saving an unlock code", "offsider unlock-code set")
        case ("guard", "approve"): return person("Approving guard rules", "offsider guard approve")
        case ("runner", "build") where flags.contains("--register-device"): return person("Registering a device with a signing team", "offsider runner build --register-device")
        default: break
        }
        if flags.contains("--allow-path") { return person("Reading a file where secrets live", "offsider \(first) --allow-path") }
        if first == "describe-ui", flags.contains("--raw-source") { return person("The unfiltered tree", "offsider describe-ui --raw-source") }
        if ["screenshot", "batch"].contains(first), flags.contains("--no-mask-secure") { return person("Capturing password fields unmasked", "offsider \(first) --no-mask-secure") }
        if ["record-video", "stream-video"].contains(first), flags.contains("--unmasked") { return person("Video with no password check", "offsider \(first) --unmasked") }
        if first == "logs" || (first == "rn" && second == "logbox"), flags.contains("--no-redact") { return person("Unredacted logs", "offsider \(first == "rn" ? "rn logbox" : "logs") --no-redact") }
        if first == "credential", ["add", "set", "describe"].contains(second) {
            let loosening = flags.contains("--no-confirm") || flags.contains("--no-confirm-always") || flags.contains("--web-login") || devicesAny(words)
            if loosening { return person("Letting a saved login ask less", "offsider credential \(second)") }
        }
        return nil
    }

    static func devicesAny(_ words: [String]) -> Bool {
        words.contains("--devices=any") || zip(words, words.dropFirst()).contains { $0 == "--devices" && $1 == "any" }
    }

    /// The state changes that ask on a phone that is not a test device, named for the prompt; nil for anything else.
    public static func personalPhoneAsk(_ words: [String], flags: Set<String>) -> String? {
        let first = words.first ?? ""
        let second = words.count > 1 ? words[1] : ""
        switch (first, second) {
        case ("credential", "add"), ("credential", "set"): return "Saving a test login"
        case ("credential", "describe"): return "Changing what a saved login is for"
        case ("credential", "remove"): return "Removing a saved login"
        case ("credential", "signed-out"): return "Clearing who is signed in"
        case ("unlock-code", "remove"): return "Removing a saved unlock code"
        default: break
        }
        if first == "permission" { return "Changing an app permission" }
        if first == "type", flags.contains("--file") { return "Typing a file's contents" }
        if first == "batch", flags.contains("--file") || flags.contains("--stdin") || batchTypesFile(words) { return "A batch that may type a file's contents" }
        return nil
    }

    static func batchTypesFile(_ words: [String]) -> Bool {
        zip(words, words.dropFirst()).contains { flag, step in
            flag == "--step" && step.split(separator: " ").first == "type" && step.contains("--file")
        } || words.contains { $0.hasPrefix("--step=type ") && $0.contains("--file") }
    }

    // MARK: Raw tools and unreadable lines

    static let unattendedNote = "Claude Code is set not to prompt here, so it was refused."

    static func rawToolReason(_ tool: String) -> String {
        if tool == "devicectl" {
            return "Raw devicectl reaches any attached iPhone without Offsider's checks, and Claude Code is set not to prompt here. Use Offsider: `offsider devices --json` lists iPhones and iPads, and `offsider guide ios-device` covers the rest."
        }
        return "Raw adb reaches any attached phone without Offsider's checks, and Claude Code is set not to prompt here. Use Offsider: `offsider devices --booted --json` lists devices, and `offsider guide android` covers the rest."
    }

    static func unreadable(context: Context) -> Verdict {
        let why = "The hook cannot read this command line with confidence (a variable, substitution, loop or wrapper around Offsider, adb or devicectl)."
        let instead = "Run each Offsider step as its own plain `offsider` call."
        if context.unattended { return Verdict(.deny, reason: "\(why) \(instead) \(unattendedNote)", judged: [Judged(path: "", target: .unplaced, decision: .deny, code: "unreadable")]) }
        return Verdict(.ask, reason: "\(why) \(instead)")
    }

    static let wrappers: Set<String> = ["env", "command", "exec", "nohup", "sudo", "xargs", "timeout", "gtimeout", "nice", "caffeinate", "script", "eval", "sh", "bash", "zsh", "perl", "python", "python3", "ruby", "osascript"]

    static func isWrapper(_ command: ShellCommandLine.Command) -> Bool {
        guard let name = command.words.first?.text else { return false }
        return wrappers.contains((name as NSString).lastPathComponent)
    }

    /// The tool's name in a place a shell would run it: at the start, after an operator or keyword, or as a path's last part.
    public static func mentionsWatchedTool(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        let wordScalar = { (s: Unicode.Scalar) in s.isASCII && (s.properties.isAlphabetic || ("0"..."9").contains(s) || s == "_" || s == "-" || s == ".") }
        for tool in watchedTools {
            let needle = Array(tool.unicodeScalars)
            var start = 0
            while start + needle.count <= scalars.count {
                if Array(scalars[start..<(start + needle.count)]) == needle {
                    let before = start == 0 ? nil : scalars[start - 1]
                    let after = start + needle.count < scalars.count ? scalars[start + needle.count] : nil
                    let opens = before.map { !wordScalar($0) || $0 == "/" } ?? true
                    let closes = after.map { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == ";" || $0 == ")" || $0 == "|" || $0 == "&" || $0 == "\"" || $0 == "'" } ?? true
                    if opens, closes, before.map({ $0 != "-" && $0 != "." }) ?? true { return true }
                }
                start += 1
            }
        }
        return false
    }

    // MARK: Claude Code's side

    /// The `hookSpecificOutput` Claude Code reads; the reason goes to the person for an ask and to the agent for a deny.
    public static func claudeOutput(_ verdict: Verdict) -> String {
        var fields: [(String, OrderedJSON)] = [("hookEventName", .string("PreToolUse")), ("permissionDecision", .string(verdict.decision.rawValue))]
        if let reason = verdict.reason { fields.append(("permissionDecisionReason", .string("Offsider: " + reason))) }
        return OrderedJSON.object([("hookSpecificOutput", .object(fields))]).rendered(compact: true)
    }

    /// True when a settings document sets `permissions.denyInsteadOfPrompting` to true.
    public static func deniesInsteadOfPrompting(_ data: Data) -> Bool {
        guard let parsed = try? OrderedJSON.parse(data), case .object(let root) = parsed,
              case .object(let permissions)? = root.first(where: { $0.0 == "permissions" })?.1,
              case .bool(true)? = permissions.first(where: { $0.0 == "denyInsteadOfPrompting" })?.1 else { return false }
        return true
    }
}
