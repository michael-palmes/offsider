import Foundation

/// What `offsider agent-hook claude` answers for one Bash call; Offsider's own gates still decide inside every command it lets through.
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
        /// Variables the shell inherits, so a plain `NAME=value` in the line would change what a child sees.
        public var exported: Set<String>
        public var resolve: @Sendable (String) -> Target

        public init(unattended: Bool, knownPaths: Set<String>, exported: Set<String> = Set(ProcessInfo.processInfo.environment.keys), resolve: @escaping @Sendable (String) -> Target) {
            self.unattended = unattended
            self.knownPaths = knownPaths
            self.exported = exported
            self.resolve = resolve
        }
    }

    /// The tools the hook is registered for, as Claude Code's `if` filters name them.
    public static let watchedTools = ["offsider", "adb", "devicectl"]

    /// Commands that never change anything and may share a line with Offsider in a pipe or a list.
    static let benign: Set<String> = ["cd", "sleep", "true", ":"]

    /// Filters that keep the allow only as a pipe stage reading an Offsider command's output, with no file to read.
    static let pipeFilters: Set<String> = ["jq", "head", "tail", "grep", "wc", "cut", "tr"]

    /// Prefixes a command may carry without losing the hook's allow; anything else leaves the call to Claude Code.
    static let safeAssignments: Set<String> = ["OFFSIDER_WAIT_LOCK", "OFFSIDER_TIMINGS", "OFFSIDER_LEASE", "OFFSIDER_DEVICE", "OFFSIDER_MASK_SECURE", "OFFSIDER_OUTPUT"]

    static let maskOff: Set<String> = ["0", "false", "no", "off"]

    /// Names the shell sets, reads or exports itself, so a same-line value for one is never taken at its word.
    static let shellNames: Set<String> = [
        "ARGC", "BASHOPTS", "CDPATH", "COLUMNS", "CPUTYPE", "DEVELOPER_DIR", "DIRSTACK", "EGID", "ENV", "EPOCHREALTIME", "EPOCHSECONDS", "ERRNO", "EUID", "FIGNORE",
        "FPATH", "FUNCNAME", "FUNCNEST", "GID", "GLOBIGNORE", "GROUPS", "HOME", "HOST", "HOSTNAME", "HOSTTYPE", "IFS", "JAVA_HOME", "KEYTIMEOUT", "LANG", "LANGUAGE",
        "LINENO", "LINES", "LISTMAX", "LOGNAME", "MACHTYPE", "MAIL", "MAILCHECK", "MAILPATH", "MANPATH", "MODULE_PATH", "NULLCMD", "OLDPWD", "OPTARG", "OPTERR", "OPTIND",
        "OSTYPE", "PATH", "PERIOD", "PIPESTATUS", "POSIXLY_CORRECT", "PPID", "PROMPT", "PROMPT2", "PROMPT3", "PROMPT4", "PROMPT_COMMAND", "PS1", "PS2", "PS3", "PS4",
        "PSVAR", "PWD", "RANDOM", "READNULLCMD", "REPLY", "REPORTTIME", "RPROMPT", "RPS1", "RPS2", "SAVEHIST", "SECONDS", "SHELL", "SHELLOPTS", "SHLVL", "SPROMPT",
        "SRANDOM", "TERM", "TIMEFORMAT", "TMOUT", "TMPDIR", "TMPPREFIX", "TTY", "TTYIDLE", "UID", "USER", "USERNAME", "VENDOR", "WORDCHARS", "ZDOTDIR",
    ]

    static let shellPrefixes = ["OFFSIDER_", "BASH", "ZSH", "HIST", "LC_", "COMP_", "READLINE_", "DYLD_", "LD_", "MALLOC", "ANDROID_", "ADB_", "CLAUDE", "AI_", "UI_"]

    /// An upper-case name the line alone decides: lower-case names include zsh's special arrays, and an inherited one reaches every child.
    static func lineLocal(_ name: String, context: Context) -> Bool {
        guard let first = name.unicodeScalars.first, ("A"..."Z").contains(first),
              name.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }) else { return false }
        return !shellNames.contains(name) && !shellPrefixes.contains(where: name.hasPrefix) && !context.exported.contains(name)
    }

    static func resolving(_ context: Context) -> ShellCommandLine.Resolving {
        ShellCommandLine.Resolving(resolvable: { lineLocal($0, context: context) }, keepsVariables: { command in
            guard let name = command.words.first, !name.expands else { return false }
            let tool = (name.text as NSString).lastPathComponent
            return tool == "offsider" || tool == "adb" || tool == "devicectl" || tool == "xcrun" || benign.contains(tool) && tool != "cd" || pipeFilters.contains(tool)
        })
    }

    /// A command that only sets line-local names to literal values, which no child sees.
    static func setsOnlyLocals(_ command: ShellCommandLine.Command, context: Context) -> Bool {
        command.words.isEmpty && command.redirections.isEmpty && !command.assignments.isEmpty
            && command.assignments.allSatisfy { lineLocal($0.name, context: context) && ShellCommandLine.isLiteralValue($0.value) }
    }

    public static func evaluate(_ line: String, context: Context) -> Verdict {
        guard let parsed = ShellCommandLine.parse(line, resolving: resolving(context)) else {
            guard mentionsWatchedTool(line) else { return Verdict(.none) }
            if !context.unattended, let tool = rawToolPath(in: line) { return Verdict(.ask, reason: rawToolAsk(tool)) }
            return unreadable(context: context)
        }
        var judged: [Judged] = []
        var denial: String?
        var asking: String?
        var allows = true
        for (index, command) in parsed.commands.enumerated() {
            guard let name = command.words.first else {
                if !setsOnlyLocals(command, context: context) { allows = false }
                continue
            }
            if let raw = rawTool(command.words) {
                allows = false
                if context.unattended {
                    denial = denial ?? rawToolReason(raw.tool, raw.args)
                } else {
                    asking = asking ?? rawToolAsk(raw.tool)
                }
                continue
            }
            let tool = name.expands ? nil : (name.text as NSString).lastPathComponent
            if !name.expands, unwrapped(command.words) == nil, tool == "command" {
                allows = false
                continue
            }
            if name.expands || isWrapper(command) {
                let text = command.words.map(\.text).joined(separator: " ")
                if !context.unattended, let tool = rawToolPath(in: text) {
                    asking = asking ?? rawToolAsk(tool)
                } else if mentionsWatchedTool(text) || name.expands && mentionsWatchedTool(line) {
                    let verdict = unreadable(context: context)
                    if verdict.decision == .deny { denial = denial ?? verdict.reason }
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
            default:
                let harmless = !name.text.contains("/") && (tool.map { benign.contains($0) || pipeFilter($0, command, readsOffsider: readsOffsiderOutput(index, parsed.commands)) } ?? false)
                if !harmless || !command.assignments.isEmpty || !safeRedirections(command) { allows = false }
            }
        }
        if let denial { return Verdict(.deny, reason: denial, judged: judged) }
        if let asking {
            return context.unattended ? Verdict(.deny, reason: asking + " " + unattendedNote, judged: judged) : Verdict(.ask, reason: asking, judged: judged)
        }
        guard allows, !judged.isEmpty else { return Verdict(.none, judged: judged) }
        return Verdict(.allow, reason: "Offsider's own checks cover this command.", judged: judged)
    }

    // MARK: Pipe filters

    static func readsOffsiderOutput(_ index: Int, _ commands: [ShellCommandLine.Command]) -> Bool {
        var stage = index
        while stage > 0, ["|", "|&"].contains(commands[stage].joinedBy) {
            stage -= 1
            if let name = commands[stage].words.first, !name.expands, (name.text as NSString).lastPathComponent == "offsider" { return true }
        }
        return false
    }

    static func pipeFilter(_ tool: String, _ command: ShellCommandLine.Command, readsOffsider: Bool) -> Bool {
        guard readsOffsider, pipeFilters.contains(tool), !command.words.contains(where: \.expands) else { return false }
        let args = command.words.dropFirst().map(\.text)
        switch tool {
        case "head": return countFilter(args, signed: false)
        case "tail": return countFilter(args, signed: true)
        case "grep": return grepFilter(args)
        case "jq": return jqFilter(args)
        case "wc": return args.allSatisfy { $0.count > 1 && $0.hasPrefix("-") && $0.dropFirst().allSatisfy { "lwcm".contains($0) } }
        case "cut": return cutFilter(args)
        case "tr": return true
        default: return false
        }
    }

    static func isDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }

    static func isCount(_ text: Substring, signed: Bool) -> Bool {
        let digits = signed && (text.hasPrefix("+") || text.hasPrefix("-")) ? text.dropFirst() : text
        return !digits.isEmpty && digits.allSatisfy(isDigit)
    }

    static func countFilter(_ args: [String], signed: Bool) -> Bool {
        var index = 0
        while index < args.count {
            let word = args[index]
            if word == "-n" || word == "-c" {
                guard index + 1 < args.count, isCount(Substring(args[index + 1]), signed: signed) else { return false }
                index += 2
                continue
            }
            let attached = (word.hasPrefix("-n") || word.hasPrefix("-c")) && isCount(word.dropFirst(2), signed: signed)
            guard attached || word.hasPrefix("-") && isCount(word.dropFirst(), signed: false) else { return false }
            index += 1
        }
        return true
    }

    static let grepSwitches: Set<Character> = ["c", "E", "F", "h", "H", "i", "l", "L", "n", "o", "q", "s", "v", "w", "x"]
    static let grepLongSwitches: Set<String> = [
        "--count", "--extended-regexp", "--fixed-strings", "--no-filename", "--with-filename", "--ignore-case", "--files-with-matches", "--files-without-match",
        "--line-number", "--only-matching", "--quiet", "--silent", "--no-messages", "--invert-match", "--word-regexp", "--line-regexp",
    ]
    static let grepLongCounts: Set<String> = ["--max-count", "--after-context", "--before-context", "--context"]

    static func grepFilter(_ args: [String]) -> Bool {
        var patterns = 0
        var operands = 0
        var index = 0
        while index < args.count {
            let word = args[index]
            index += 1
            if operands > 0 || word == "-" || !word.hasPrefix("-") {
                operands += 1
                continue
            }
            if word == "--" {
                operands += args.count - index
                break
            }
            if word.hasPrefix("--") {
                let parts = word.split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 1, grepLongSwitches.contains(word) { continue }
                if parts.count == 2, parts[0] == "--regexp" { patterns += 1; continue }
                if parts.count == 2, grepLongCounts.contains(parts[0]), isCount(Substring(parts[1]), signed: false) { continue }
                return false
            }
            let letters = Array(word.dropFirst())
            for (offset, letter) in letters.enumerated() {
                if grepSwitches.contains(letter) { continue }
                guard "emABC".contains(letter) else { return false }
                let rest = String(letters[(offset + 1)...])
                let value: String
                if rest.isEmpty {
                    guard index < args.count else { return false }
                    value = args[index]
                    index += 1
                } else {
                    value = rest
                }
                if letter == "e" { patterns += 1 } else if !isCount(Substring(value), signed: false) { return false }
                break
            }
        }
        return patterns > 0 ? operands == 0 : operands == 1
    }

    static let jqLetters: Set<Character> = ["r", "j", "c", "e", "s", "n", "a", "S", "M", "C", "R"]
    static let jqSwitches: Set<String> = [
        "--raw-output", "--raw-output0", "--join-output", "--compact-output", "--exit-status", "--slurp", "--null-input", "--ascii-output", "--sort-keys",
        "--monochrome-output", "--color-output", "--tab", "--raw-input", "--seq", "--stream", "--unbuffered",
    ]
    /// Builtins and keywords that read the environment or load modules from disk.
    static let jqReaders: Set<String> = ["env", "$ENV", "import", "include", "modulemeta", "get_search_list"]

    static func jqFilter(_ args: [String]) -> Bool {
        var filters: [String] = []
        var index = 0
        var endOfOptions = false
        while index < args.count {
            let word = args[index]
            index += 1
            if endOfOptions || word == "-" || !word.hasPrefix("-") {
                filters.append(word)
                continue
            }
            if word == "--" {
                endOfOptions = true
            } else if word == "--arg" || word == "--argjson" {
                guard index + 1 < args.count else { return false }
                index += 2
            } else if word == "--indent" {
                guard index < args.count, isCount(Substring(args[index]), signed: false) else { return false }
                index += 1
            } else if word.hasPrefix("--") {
                guard jqSwitches.contains(word) else { return false }
            } else {
                guard word.dropFirst().allSatisfy(jqLetters.contains) else { return false }
            }
        }
        guard filters.count <= 1 else { return false }
        return filters.first.map { !jqReadsOutside($0) } ?? true
    }

    static func jqReadsOutside(_ filter: String) -> Bool {
        let scalars = Array(filter.unicodeScalars)
        let isStart = { (scalar: Unicode.Scalar) in scalar == "_" || scalar.isASCII && scalar.properties.isAlphabetic }
        var index = 0
        while index < scalars.count {
            guard isStart(scalars[index]) else {
                index += 1
                continue
            }
            let start = index
            while index < scalars.count, isStart(scalars[index]) || ("0"..."9").contains(scalars[index]) { index += 1 }
            let name = String(String.UnicodeScalarView(scalars[start..<index]))
            let before = start > 0 ? scalars[start - 1] : " "
            if before == "." { continue }
            if jqReaders.contains(before == "$" ? "$" + name : name) { return true }
        }
        return false
    }

    static func cutFilter(_ args: [String]) -> Bool {
        var index = 0
        while index < args.count {
            let word = args[index]
            index += 1
            guard word.count > 1, word.hasPrefix("-"), word != "--" else { return false }
            let letters = Array(word.dropFirst())
            for (offset, letter) in letters.enumerated() {
                if letter == "s" || letter == "n" { continue }
                guard "dfcb".contains(letter) else { return false }
                let rest = String(letters[(offset + 1)...])
                let value: String
                if rest.isEmpty {
                    guard index < args.count else { return false }
                    value = args[index]
                    index += 1
                } else {
                    value = rest
                }
                if letter != "d", value.isEmpty || !value.allSatisfy({ isDigit($0) || $0 == "," || $0 == "-" }) { return false }
                break
            }
        }
        return true
    }

    // MARK: Offsider commands

    static func offsider(_ command: ShellCommandLine.Command, pathForm: Bool, context: Context) -> (judged: Judged, reason: String?) {
        let args = Array(command.words.dropFirst())
        let words = args.map(\.text)
        let path = commandPath(words, known: context.knownPaths)
        let options = words.prefix { $0 != "--" }
        let flags = Set(options.filter { $0.hasPrefix("-") }.map { $0.split(separator: "=", maxSplits: 1).first.map(String.init) ?? $0 })
        let device = deviceValue(Array(args.prefix { $0.text != "--" }), assignments: command.assignments)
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

    /// A word the shell changes beyond a leading `~` (a variable, a glob or a brace), so the hook cannot know what Offsider will see.
    static func isVariable(_ word: ShellCommandLine.Word) -> Bool {
        word.expands && word.text.unicodeScalars.contains { "$*?[{}".unicodeScalars.contains($0) }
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
        if first == "init", flags.contains("--retire-old-asks") { return person("Removing Offsider's older ask rules", AgentPermissionRules.retireCommand) }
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

    /// The ask a person sees for a raw call, the reason `offsider init`'s ask rules give.
    static func rawToolAsk(_ tool: String) -> String {
        tool == "devicectl"
            ? "Raw devicectl reaches any attached iPhone without Offsider's checks."
            : "Raw adb reaches any attached phone without Offsider's checks."
    }

    /// `adb` or `devicectl` with its arguments when that is the program a command runs, by name, by path or through a wrapper; nil for anything else, such as `ls <sdk>/adb`.
    static func rawTool(_ words: [ShellCommandLine.Word]) -> (tool: String, args: [ShellCommandLine.Word])? {
        guard let words = unwrapped(words), let name = words.first else { return nil }
        let base = (name.text as NSString).lastPathComponent
        guard !base.unicodeScalars.contains(where: { "$*?[{}".unicodeScalars.contains($0) }) else { return nil }
        if base == "adb" || base == "devicectl" { return (base, Array(words.dropFirst())) }
        guard base == "xcrun" else { return nil }
        let options = words.dropFirst().prefix { $0.text != "devicectl" }.map(\.text)
        if options.contains(where: { ["-f", "--find", "-find"].contains($0) || $0.hasPrefix("--show") || $0.hasPrefix("-show") }) { return nil }
        guard let index = words.dropFirst().firstIndex(where: { $0.text == "devicectl" && !$0.expands }) else { return nil }
        return ("devicectl", Array(words[(index + 1)...]))
    }

    /// Wrappers that run the command after their own options, with the options that take a value.
    static let commandWrappers: [String: Set<String>] = [
        "builtin": [], "caffeinate": ["-t", "-w"], "command": [], "env": ["-C", "-P", "-u"], "exec": ["-a"], "gtimeout": ["-k", "-s"],
        "nice": ["-n"], "noglob": [], "nohup": [], "stdbuf": ["-e", "-i", "-o"], "time": [], "timeout": ["-k", "-s"],
        "sudo": ["-C", "-D", "-R", "-T", "-U", "-g", "-h", "-p", "-r", "-t", "-u"], "xargs": ["-E", "-I", "-J", "-L", "-P", "-R", "-S", "-a", "-d", "-n", "-s"],
    ]

    /// The words of the command a chain of wrappers runs; nil when a wrapper only looks a name up (`command -v`) or runs a string (`env -S`).
    static func unwrapped(_ words: [ShellCommandLine.Word]) -> [ShellCommandLine.Word]? {
        var rest = words[...]
        while let first = rest.first, !first.expands, let values = commandWrappers[(first.text as NSString).lastPathComponent] {
            let wrapper = (first.text as NSString).lastPathComponent
            rest = rest.dropFirst()
            while let word = rest.first, word.text.count > 1, word.text.hasPrefix("-") {
                rest = rest.dropFirst()
                if word.text == "--" { break }
                if wrapper == "command", word.text.dropFirst().contains(where: { $0 == "v" || $0 == "V" }) { return nil }
                if wrapper == "env", word.text.hasPrefix("-S") || word.text.hasPrefix("--split-string") { return nil }
                if values.contains(word.text) { rest = rest.dropFirst() }
            }
            if wrapper == "env", rest.first?.text == "-" { rest = rest.dropFirst() }
            if wrapper == "env" || wrapper == "sudo" {
                rest = rest.drop { word in word.text.firstIndex(of: "=").map { $0 != word.text.startIndex } ?? false }
            }
            if wrapper == "timeout" || wrapper == "gtimeout" { rest = rest.dropFirst() }
        }
        return Array(rest)
    }

    /// The raw tool a line or a wrapped script names by path, as `offsider init`'s older `*/adb *` rules matched it; the hook asks on these only when it cannot read the line.
    static func rawToolPath(in text: String) -> String? {
        if text.contains("/adb ") { return "adb" }
        if text.contains("/devicectl ") || text.contains("/xcrun devicectl ") { return "devicectl" }
        return nil
    }

    /// The refusal for a raw adb or devicectl call when nobody can answer, naming the Offsider command for its shape.
    static func rawToolReason(_ tool: String, _ args: [ShellCommandLine.Word] = []) -> String {
        if tool == "devicectl" {
            let lead = "Raw devicectl reaches any attached iPhone without Offsider's checks, and Claude Code is set not to prompt here."
            guard let command = devicectlEquivalent(args) else {
                return "\(lead) Use Offsider: `offsider devices --json` lists iPhones and iPads, and `offsider guide ios-device` covers the rest."
            }
            return "\(lead) Use `\(command)` instead."
        }
        let lead = "Raw adb reaches any attached phone without Offsider's checks, and Claude Code is set not to prompt here."
        guard let command = adbEquivalent(args) else {
            return "\(lead) Use Offsider: `offsider devices --json` lists devices, and `offsider guide android` covers the rest."
        }
        return "\(lead) Use `\(command)` instead."
    }

    /// A word fit to put back in a suggested command, else the placeholder.
    static func literal(_ word: String?, or placeholder: String) -> String {
        guard let word, !word.isEmpty, !word.hasPrefix("-"),
              word.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || "._-:/@".unicodeScalars.contains($0)) }) else { return placeholder }
        return word
    }

    /// The Offsider command for an adb call's shape, with its serial and app id filled in when the call names them plainly.
    static func adbEquivalent(_ args: [ShellCommandLine.Word]) -> String? {
        var serial: String?
        var rest = args[...]
        while let word = rest.first, word.text.hasPrefix("-") {
            rest = rest.dropFirst()
            if ["-s", "-t", "-H", "-P", "-L"].contains(word.text), let value = rest.first {
                if word.text == "-s", !value.expands { serial = value.text }
                rest = rest.dropFirst()
            }
        }
        guard let verb = rest.first?.text else { return nil }
        let device = "--device \(literal(serial, or: "<serial>"))"
        let tail = rest.dropFirst().flatMap { $0.text.split(whereSeparator: \.isWhitespace).map(String.init) }
        let shell = verb == "shell" || verb == "exec-out" ? tail : []
        let program = shell.first ?? ""
        let words = Array(shell.dropFirst())
        let app = { (value: String?) in "--app \(literal(value, or: "<app id>"))" }
        let package = { (words: [String]) in words.dropFirst().last { !$0.hasPrefix("-") }.flatMap { try? ExpoDevClient.validate(appID: $0) } }
        switch verb {
        case "devices": return "offsider devices --json"
        case "install": return "offsider app install \(literal(tail.last { $0.hasSuffix(".apk") }, or: "<apk>")) \(device)"
        case "install-multiple": return "offsider app install <apk> \(device)"
        case "uninstall": return "offsider app uninstall \(app(tail.last)) \(device)"
        case "logcat": return "offsider logs \(device)"
        default: break
        }
        switch program {
        case "getprop" where words.first == "ro.product.model": return "offsider devices --json"
        case "dumpsys" where words.first == "package" && words.count > 1: return "offsider app info \(app(words[1])) \(device) --json"
        case "dumpsys" where words.first == "meminfo": return "offsider app info --memory \(app(package(words))) \(device) --json"
        case "screencap": return "offsider screenshot --output <file.png> \(device)"
        case "pm" where words.first == "clear": return "offsider app clear \(app(package(words))) \(device)"
        case "settings" where words.first == "get": return "offsider device-settings \(device) --json"
        case "am" where words.first == "force-stop": return "offsider app stop \(app(words.dropFirst().first)) \(device)"
        case "am" where words.first == "start": return "offsider app launch --app <app id> \(device)"
        case "monkey": return "offsider app launch \(app(words.firstIndex(of: "-p").flatMap { words.indices.contains($0 + 1) ? words[$0 + 1] : nil })) --restart \(device)"
        case "input" where words.first == "tap": return "offsider tap -x <x> -y <y> \(device)"
        case "input" where words.first == "text": return "offsider type <text> \(device)"
        case "input" where words.first == "swipe": return "offsider swipe --start-x <x> --start-y <y> --end-x <x> --end-y <y> \(device)"
        case "input" where words.first == "keyevent": return "offsider button back \(device)"
        case "uiautomator" where words.first == "dump": return "offsider describe-ui --compact \(device)"
        default: return nil
        }
    }

    /// The Offsider command for a devicectl call's shape.
    static func devicectlEquivalent(_ args: [ShellCommandLine.Word]) -> String? {
        let words = args.map(\.text).filter { !$0.hasPrefix("-") }
        let device = zip(args, args.dropFirst()).first { ["--device", "-d"].contains($0.0.text) && !$0.1.expands }?.1.text
        let target = "--device \(literal(device, or: "<udid>"))"
        let shapes: [([String], String)] = [
            (["list", "devices"], "offsider devices --json"),
            (["device", "install", "app"], "offsider app install <App.app> \(target)"),
            (["device", "uninstall", "app"], "offsider app uninstall --app <bundle id> \(target)"),
            (["device", "process", "launch"], "offsider app launch --app <bundle id> \(target)"),
            (["device", "process", "terminate"], "offsider app stop --app <bundle id> \(target)"),
            (["device", "process", "signal"], "offsider app stop --app <bundle id> \(target)"),
            (["device", "info", "apps"], "offsider app info --app <bundle id> \(target) --json"),
        ]
        return shapes.first { shape in
            words.indices.contains { start in words[start...].starts(with: shape.0) }
        }?.1
    }

    /// Attended, no answer: Claude Code decides as if there were no hook. Unattended, refused with the plain call to make instead.
    static func unreadable(context: Context) -> Verdict {
        guard context.unattended else { return Verdict(.none) }
        let why = "The hook cannot read this command line with confidence (a variable it cannot fill in, a substitution, a loop or a wrapper around Offsider, adb or devicectl)."
        let instead = "Run each Offsider step as its own plain `offsider` call."
        return Verdict(.deny, reason: "\(why) \(instead) \(unattendedNote)", judged: [Judged(path: "", target: .unplaced, decision: .deny, code: "unreadable")])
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
