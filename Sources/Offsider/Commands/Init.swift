import ArgumentParser
import Darwin
import Foundation
import OffsiderCore

struct Init: AsyncParsableCommand {
    private static let skillFolderName = "offsider"

    static let configuration = CommandConfiguration(
        commandName: "init",
        abstract: "Install Offsider's skill and permission rules for the AI agents on this Mac."
    )

    enum Client: String, ExpressibleByArgument, CaseIterable {
        case auto
        case claude
        case agents
    }

    @Option(help: "Target client: auto, claude, or agents. Defaults to auto-detect.")
    var client: Client = .auto

    @Option(help: "Custom destination skills directory (overrides --client).")
    var dest: String?

    @Flag(help: "Replace a skill named offsider that is not Offsider's; Offsider's own is updated without it.")
    var force: Bool = false

    @Flag(help: "Remove installed Offsider skill from target directories.")
    var uninstall: Bool = false

    @Flag(name: .customLong("print"), help: "Print bundled skill content to stdout.")
    var printSkill: Bool = false

    @Flag(name: .customLong("no-rules"), help: "Skip the permission rules for Claude Code and Codex.")
    var noRules: Bool = false

    @Flag(name: .customLong("rules-only"), help: "Add the permission rules without installing the skill.")
    var rulesOnly: Bool = false

    @Flag(name: .customLong("print-rules"), help: "Print the permission rules as JSON, to apply by hand.")
    var printRules: Bool = false

    @Flag(name: .customLong("print-managed"), help: "Print the same rules as a Claude Code managed-settings fragment and a Codex requirements.toml snippet, for an administrator to deploy. Writes nothing.")
    var printManaged: Bool = false

    @Flag(name: .customLong("retire-old-asks"), help: "Remove Offsider's older Claude Code ask rules that prompt on any line naming an adb or devicectl path; the agent hook asks for a real run instead. A person runs it.")
    var retireOldAsks: Bool = false

    func validate() throws {
        if printSkill, uninstall {
            throw ValidationError("--print cannot be used with --uninstall")
        }

        if printSkill, force {
            throw ValidationError("--print cannot be used with --force")
        }

        if printSkill, dest != nil {
            throw ValidationError("--print cannot be used with --dest")
        }

        if printSkill, client != .auto {
            throw ValidationError("--print cannot be used with --client")
        }

        if printRules, printSkill || uninstall || force || dest != nil || client != .auto || noRules || rulesOnly {
            throw ValidationError("--print-rules cannot be used with other options")
        }

        if printManaged, printRules || printSkill || uninstall || force || dest != nil || client != .auto || noRules || rulesOnly {
            throw ValidationError("--print-managed cannot be used with other options")
        }

        if rulesOnly, noRules || uninstall || force || dest != nil || printSkill {
            throw ValidationError("--rules-only cannot be used with --no-rules, --uninstall, --force, --dest or --print")
        }

        if retireOldAsks, client == .agents {
            throw ValidationError("--retire-old-asks is for Claude Code: run \(AgentPermissionRules.retireCommand)")
        }

        if retireOldAsks, !rulesOnly {
            throw ValidationError("--retire-old-asks needs --rules-only: run \(AgentPermissionRules.retireCommand)")
        }
    }

    func run() async throws {
        if printRules {
            Swift.print(AgentPermissionRules.printedJSON(), terminator: "")
            return
        }
        if printManaged {
            Swift.print(ManagedHarness.printed(), terminator: "")
            return
        }

        let interactive = isInteractiveTTY()
        if !printSkill, !rulesOnly, !interactive, dest == nil, client == .auto {
            throw CLIError(
                errorDescription: "Non-interactive mode requires --client or --dest for init. Use --print to output the skill content.",
                reason: .usage
            )
        }

        if printSkill {
            Swift.print(try Self.loadSkillMarkdown(), terminator: "")
            return
        }

        let home = Self.homeDirectoryPath()
        // Detected before the skill install, which may create ~/.claude/skills.
        var agents = noRules || uninstall || dest != nil ? [] : Self.rulesAgents(for: client, home: home)

        if rulesOnly {
            guard !agents.isEmpty else {
                throw CLIError(errorDescription: "No Claude Code or Codex folder found, so there is nowhere to add rules.", reason: .usage)
            }
            if retireOldAsks {
                try await Self.requirePersonToRetire()
                agents = agents.filter { $0 == .claudeCode }
            } else if client == .auto, interactive {
                agents = try Self.chooseInstall([(String, String)](), rules: agents, name: \.0, folder: \.1).rules
            }
            let (steps, failures, note) = Self.applyRules(agents, home: home, retire: retireOldAsks)
            Console.current.show(InitScreen.page(steps))
            Self.noteRetirable(note)
            Self.noteManagedHarness(rules: agents, skill: false)
            try Self.throwFirst(failures)
            return
        }

        var targets = try resolveTargets(for: uninstall ? .uninstall : .install)
        if !uninstall, dest == nil, client == .auto, interactive {
            (targets, agents) = try Self.chooseInstall(targets, rules: agents, name: \.name) { $0.skillsDirectory.resolvingSymlinksInPath().standardizedFileURL.path }
        }

        if uninstall {
            try uninstallSkill(from: targets, rules: noRules || dest != nil ? [] : Self.rulesAgents(for: client, home: home), home: home)
            return
        }

        if targets.isEmpty, agents.isEmpty {
            throw CLIError(errorDescription: "No install targets resolved.", reason: .initFailed)
        }
        var steps = targets.isEmpty ? [] : try installSkill(to: targets)
        let (ruleSteps, failures, note) = Self.applyRules(agents, home: home)
        steps += ruleSteps
        Console.current.show(InitScreen.page(steps, next: "offsider doctor"))
        Self.noteRetirable(note)
        Self.noteManagedHarness(rules: agents, skill: targets.contains { $0.id == .claude })
        try Self.throwFirst(failures)
    }

    /// One line for each thing this run installed that an administrator's lock on Claude Code or Codex ignores.
    static func noteManagedHarness(rules: [AgentPermissionRules.Agent], skill: Bool, harness: ManagedHarness.Probe = .live(home: homeDirectoryPath())) {
        guard !rules.isEmpty || skill else { return }
        for ask in ManagedHarness.read(harness).asks(rules: rules, skill: skill) { Console.current.line(ask, person: .warning(ask)) }
    }

    /// With more than one skills folder detected, a person ticks which to install into; every one starts ticked.
    static func chooseAgents<Target>(_ targets: [Target], descriptor: Int32? = nil, name: (Target) -> String, folder: (Target) -> String) throws -> [Target] {
        try chooseInstall(targets, rules: [], descriptor: descriptor, name: name, folder: folder).skills
    }

    /// One row per distinct skills folder and one per agent that can take permission rules, all ticked; no picker for a single row.
    static func chooseInstall<Target>(
        _ targets: [Target],
        rules: [AgentPermissionRules.Agent],
        descriptor: Int32? = nil,
        name: (Target) -> String,
        folder: (Target) -> String
    ) throws -> (skills: [Target], rules: [AgentPermissionRules.Agent]) {
        let folders = SkillInstall.distinct(targets, resolvedPath: folder)
        guard folders.count + rules.count > 1 else { return (targets, rules) }
        let rows = folders.map { first in
            MenuRow([targets.filter { folder($0) == folder(first) }.map(name).joined(separator: " and "), TerminalText.homePath(folder(first), home: homeDirectoryPath())])
        } + rules.map { MenuRow($0.pickerRow) }
        let chosen = try TerminalPrompt.run(cancelled: InitScreen.cancelled, descriptor: descriptor) { prompt in
            try prompt.chooseMany(InitScreen.agentsQuestion, rows: rows, ticked: Set(rows.indices))
        }
        let kept = Set(chosen.filter { $0 < folders.count }.map { folder(folders[$0]) })
        let keptRules = chosen.filter { $0 >= folders.count }.map { rules[$0 - folders.count] }
        return (targets.filter { kept.contains(folder($0)) }, keptRules)
    }

    /// The agents to add rules for: every one installed under `home` for auto, else the one `--client` names when installed.
    static func rulesAgents(for client: Client, home: String) -> [AgentPermissionRules.Agent] {
        let detected = AgentPermissionRules.detect(home: home)
        switch client {
        case .auto: return detected
        case .claude: return detected.filter { $0 == .claudeCode }
        case .agents: return detected.filter { $0 == .codex }
        }
    }

    /// Merges the rules into each agent's file; a file that cannot be read safely is left untouched and reported.
    static func installRules(
        _ agents: [AgentPermissionRules.Agent], home: String, hookExecutable: String = Init.hookExecutable(), retire: Bool = false
    ) -> (lines: [String], failures: [String], note: String?) {
        let (steps, failures, note) = applyRules(agents, home: home, hookExecutable: hookExecutable, retire: retire)
        return (steps.map(\.line), failures, note)
    }

    static func noteRetirable(_ note: String?) {
        guard let note else { return }
        Console.current.line(note, person: .warning(note))
    }

    /// The `offsider` the hook runs: this one, unless it sits in a build folder or one Homebrew version's Cellar, then the first fit on `PATH`.
    static func hookExecutable(
        argument: String = CommandLine.arguments.first ?? "offsider", path: String = ProcessInfo.processInfo.environment["PATH"] ?? "",
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String {
        let unfit = { (candidate: String) in candidate.contains("/.build/") || candidate.hasPrefix(".build/") || candidate.contains("/Cellar/") }
        if argument.hasPrefix("/"), !unfit(argument) { return (argument as NSString).standardizingPath }
        for folder in path.split(separator: ":").map(String.init) where folder.hasPrefix("/") {
            let candidate = (folder as NSString).appendingPathComponent("offsider")
            if !unfit(candidate), isExecutable(candidate) { return candidate }
        }
        return "offsider"
    }

    /// A person's `--retire-old-asks`: a terminal on standard input, then Touch ID or the password, since it loosens a guard.
    static func requirePersonToRetire() async throws {
        let instead = "Give the user this command to run in their own terminal: `\(AgentPermissionRules.retireCommand)`."
        let ask = PersonAsk.runInTerminal(AgentPermissionRules.retireCommand)
        try PersonPresence.requireTerminal(instead: instead, ask: ask)
        try await PersonPresence.confirm(reason: "remove Offsider's older ask rules for raw adb and devicectl paths", ask: ask)
    }

    /// The note after a run that left `retiredAsks` in place.
    static func retireNote(_ merges: [AgentPermissionRules.Merge]) -> String? {
        guard merges.contains(where: { $0.retirable > 0 }) else { return nil }
        return "\(AgentPermissionRules.retireNote). \(AgentPermissionRules.retireHint)"
    }

    private static func applyRules(
        _ agents: [AgentPermissionRules.Agent], home: String, hookExecutable: String = Init.hookExecutable(), retire: Bool = false
    ) -> (steps: [InitScreen.Step], failures: [String], note: String?) {
        var steps: [InitScreen.Step] = []
        var failures: [String] = []
        var merges: [AgentPermissionRules.Merge] = []
        for agent in agents {
            let file = URL(fileURLWithPath: home).appendingPathComponent(agent.rulesFile)
            let shown = "~/" + agent.rulesFile
            do {
                let hook = agent == .claudeCode ? ClaudeHookSettings.command(executable: hookExecutable) : nil
                let merge = try AgentPermissionRules.merge(agent, existing: try readCapped(file), hookCommand: hook, retire: retire)
                if let content = merge.content {
                    try writeAtomically(content, to: file)
                }
                merges.append(merge)
                let line = AgentPermissionRules.resultLine(path: shown, added: merge.added, replaced: merge.replaced, hook: merge.hook, retired: merge.retired)
                steps.append(InitScreen.Step(merge.content == nil ? .rulesPresent : .rulesAdded(merge.added), who: agent.name, path: shown, line: line))
            } catch let error as AgentPermissionRules.MergeError {
                failures.append(AgentPermissionRules.failureLine(path: shown, error: error))
            } catch {
                failures.append("Could not add rules to \(shown): \(error.localizedDescription)")
            }
        }
        return (steps, failures, retireNote(merges))
    }

    /// The file's bytes, nil when it does not exist; reads at most one byte past the cap so a huge file is refused cheaply.
    static func readCapped(_ file: URL) throws -> Data? {
        do {
            return try UntrustedRead.data(atPath: file.resolvingSymlinksInPath().path, maxBytes: AgentPermissionRules.maxFileBytes + 1, truncate: true)
        } catch .missing {
            return nil
        } catch .notRegularFile {
            throw CLIError(errorDescription: "\(file.path) is not a regular file, so it was left as is.", reason: .initFailed)
        } catch {
            throw CLIError(errorDescription: "Could not read \(file.path) (\(error)).", reason: .initFailed)
        }
    }

    /// Writes beside the file (through a symlink to its target), 0600, then renames over it.
    static func writeAtomically(_ data: Data, to file: URL) throws {
        let target = file.resolvingSymlinksInPath()
        let directory = target.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let temporary = directory.appendingPathComponent(".\(target.lastPathComponent).offsider-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CLIError(errorDescription: "Could not write \(temporary.path).", reason: .initFailed)
        }
        if rename(temporary.path, target.path) != 0 {
            let code = errno
            try? FileManager.default.removeItem(at: temporary)
            throw CLIError(errorDescription: "Could not replace \(target.path): \(String(cString: strerror(code))).", reason: .initFailed)
        }
    }

    private static func throwFirst(_ failures: [String]) throws {
        guard let first = failures.first else { return }
        for other in failures.dropFirst() { Console.current.line(other, person: .warning(other)) }
        throw CLIError(errorDescription: first, reason: .initFailed)
    }

    private enum Operation {
        case install
        case uninstall
    }

    private struct ClientInfo {
        let id: Client
        let name: String
        let skillsDirectory: URL
    }

    private static func loadSkillMarkdown() throws -> String {
        let data = try BundleIntegrity.verifiedData("skills/\(skillFolderName)/SKILL.md")
        return String(decoding: data, as: UTF8.self)
    }

    private func installSkill(to targets: [ClientInfo]) throws -> [InitScreen.Step] {
        let bundled = Data(try Self.loadSkillMarkdown().utf8)
        var steps: [InitScreen.Step] = []

        for (target, names) in Self.distinctFolders(targets) {
            let targetDirectory = target.skillsDirectory.appendingPathComponent(Self.skillFolderName, isDirectory: true)
            let targetFile = targetDirectory.appendingPathComponent("SKILL.md", isDirectory: false)
            let action = SkillInstall.action(existing: FileManager.default.contents(atPath: targetFile.path), bundled: bundled, force: force)
            let who = names.joined(separator: " and ")
            let label = "\(who): \(targetFile.path)"
            switch action {
            case .upToDate:
                steps.append(InitScreen.Step(.upToDate, who: who, path: targetFile.path, line: "Already up to date -> \(label)"))
                continue
            case .refuse:
                throw CLIError(
                    errorDescription: "Another skill named offsider is at \(targetFile.path). Re-run with --force to replace it.",
                    reason: .initFailed
                )
            case .install, .update:
                break
            }
            do {
                try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
                try bundled.write(to: targetFile, options: .atomic)
                let line = "\(action == .install ? "Installed" : "Updated") Offsider skill -> \(label)"
                steps.append(InitScreen.Step(action == .install ? .installed : .updated, who: who, path: targetFile.path, line: line))
            } catch {
                throw CLIError(
                    errorDescription: "Failed to install Offsider skill for \(target.name): \(error.localizedDescription)",
                    reason: .initFailed
                )
            }
        }

        if steps.isEmpty {
            throw CLIError(errorDescription: "No install targets resolved.", reason: .initFailed)
        }

        return steps
    }

    /// One entry per real folder, naming every client that shares it (a symlinked `~/.claude/skills` is one folder).
    private static func distinctFolders(_ targets: [ClientInfo]) -> [(ClientInfo, [String])] {
        let resolved = { (target: ClientInfo) in target.skillsDirectory.resolvingSymlinksInPath().standardizedFileURL.path }
        return SkillInstall.distinct(targets, resolvedPath: resolved).map { first in
            (first, targets.filter { resolved($0) == resolved(first) }.map(\.name))
        }
    }

    /// `doctor`'s `install.skill` check over the clients' skill folders that hold an Offsider skill.
    static func doctorCheck() -> DoctorCheckResult {
        guard let bundled = try? Data(loadSkillMarkdown().utf8) else {
            return DoctorCheckResult(id: .installSkill, status: .skip, detail: "the bundled skill could not be read")
        }
        let clients = Client.allCases.filter { $0 != .auto }.compactMap { try? clientInfo(for: $0) }
        var installed: [String] = []
        var stale: [(file: String, client: String)] = []
        for (client, _) in distinctFolders(clients) {
            let file = client.skillsDirectory.appendingPathComponent("\(skillFolderName)/SKILL.md").path
            guard let data = FileManager.default.contents(atPath: file), SkillInstall.isOffsiderSkill(data) else { continue }
            installed.append(file)
            if data != bundled { stale.append((file, client.id.rawValue)) }
        }
        let verdict = SkillInstall.doctorVerdict(installed: installed, stale: stale, agent: Console.current.out.profile == .agent, clients: detectClients().map(\.id.rawValue))
        return DoctorCheckResult(id: .installSkill, verdict: verdict)
    }

    /// What `doctor`'s `install.rules` check reports: the installed agents missing a rule (or whose file cannot be read), or holding one since replaced.
    static func rulesDoctorVerdict(home: String = homeDirectoryPath()) -> DoctorRules.Verdict {
        let detected = AgentPermissionRules.detect(home: home)
        let merges = detected.map { agent in
            let existing = try? readCapped(URL(fileURLWithPath: home).appendingPathComponent(agent.rulesFile))
            return (agent, try? AgentPermissionRules.merge(agent, existing: existing ?? nil))
        }
        let lacking = merges.filter { ($0.1?.added ?? 1) > 0 }.map(\.0)
        let outdated = merges.filter { $0.1?.added == 0 && ($0.1?.replaced ?? 0) > 0 }.map(\.0)
        let retiring = merges.contains { ($0.1?.retirable ?? 0) > 0 }
        return AgentPermissionRules.doctorVerdict(detected: detected, lacking: lacking, outdated: outdated, retiring: retiring)
    }

    /// `doctor`'s `install.hook`: Claude Code runs the agent hook this build writes, and the binary it names is there.
    static func hookDoctorCheck(home: String = homeDirectoryPath()) -> DoctorCheckResult {
        let detected = AgentPermissionRules.detect(home: home).contains(.claudeCode)
        let data = try? readCapped(URL(fileURLWithPath: home).appendingPathComponent(AgentPermissionRules.Agent.claudeCode.rulesFile))
        let state = ClaudeHookSettings.state(data ?? nil)
        let runs: Bool
        if case .current(let executable) = state {
            runs = executable == "offsider" || FileManager.default.isExecutableFile(atPath: executable)
        } else {
            runs = false
        }
        return DoctorCheckResult(id: .installHook, verdict: ClaudeHookSettings.doctorVerdict(detected: detected, state: state, runs: runs))
    }

    /// `doctor`'s `install.deny-rules`: reads, never edits, the agent settings a session here can load; a missing, large or malformed file is passed over.
    static func denyRulesDoctorCheck(
        home: String = homeDirectoryPath(), directory: String = FileManager.default.currentDirectoryPath, audience: ErrorAudience = .current
    ) -> DoctorCheckResult {
        var seen = Set<String>()
        var files: [(source: PlanBlockingRules.Source, shown: String, data: Data)] = []
        for (source, path) in PlanBlockingRules.files(home: home, directory: directory, gitEntry: gitEntry) {
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            guard seen.insert(resolved).inserted, let data = UntrustedRead.contents(atPath: resolved, maxBytes: AgentPermissionRules.maxFileBytes) else { continue }
            files.append((source, TerminalText.homePath(path, home: home), data))
        }
        let initFile = TerminalText.homePath(home + "/" + AgentPermissionRules.Agent.claudeCode.rulesFile, home: home)
        return DoctorCheckResult(id: .installDenyRules, verdict: PlanBlockingRules.verdict(PlanBlockingRules.findings(files, initFile: initFile), filesRead: files.count, audience: audience))
    }

    /// A worktree's `.git` file is read only to find its main checkout.
    static func gitEntry(_ path: String) -> PlanBlockingRules.GitEntry? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue { return .directory }
        return UntrustedRead.contents(atPath: path, maxBytes: 4096).map { .file(String(decoding: $0, as: UTF8.self)) }
    }

    private func uninstallSkill(from targets: [ClientInfo], rules agents: [AgentPermissionRules.Agent], home: String) throws {
        var removed: [InitScreen.Step] = []

        for target in targets {
            let targetDirectory = target.skillsDirectory.appendingPathComponent(Self.skillFolderName, isDirectory: true)
            guard FileManager.default.fileExists(atPath: targetDirectory.path) else {
                continue
            }

            do {
                try FileManager.default.removeItem(at: targetDirectory)
                let line = "Removed Offsider skill -> \(target.name): \(targetDirectory.path)"
                removed.append(InitScreen.Step(.removed, who: target.name, path: targetDirectory.path, line: line))
            } catch {
                throw CLIError(
                    errorDescription: "Failed to uninstall Offsider skill for \(target.name): \(error.localizedDescription)",
                    reason: .initFailed
                )
            }
        }

        let (ruleSteps, failures) = Self.removeRules(agents, home: home)
        removed += ruleSteps
        Console.current.show(removed.isEmpty ? InitScreen.nothingToRemove : InitScreen.page(removed))
        try Self.throwFirst(failures)
    }

    /// Takes init's rules out of each agent's file; a Codex rules file left with nothing but Offsider's header is deleted, unless it is a link.
    static func removeRules(_ agents: [AgentPermissionRules.Agent], home: String) -> (steps: [InitScreen.Step], failures: [String]) {
        var steps: [InitScreen.Step] = []
        var failures: [String] = []
        for agent in agents {
            let file = URL(fileURLWithPath: home).appendingPathComponent(agent.rulesFile)
            let shown = "~/" + agent.rulesFile
            do {
                let removal = try AgentPermissionRules.remove(agent, existing: try readCapped(file))
                guard removal.removed > 0 else { continue }
                let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil
                if removal.deletesFile, !isLink {
                    try FileManager.default.removeItem(at: file)
                } else {
                    try writeAtomically(removal.content ?? Data(AgentPermissionRules.codexHeader.utf8), to: file)
                }
                steps.append(InitScreen.Step(.rulesRemoved(removal.removed), who: agent.name, path: shown, line: "Removed \(removal.removed) Offsider rules\(removal.hook ? " and the agent hook" : "") from \(shown)"))
            } catch let error as AgentPermissionRules.MergeError {
                failures.append(AgentPermissionRules.failureLine(path: shown, error: error, fix: "offsider init --uninstall"))
            } catch {
                failures.append("Could not remove rules from \(shown): \(error.localizedDescription)")
            }
        }
        return (steps, failures)
    }

    private func resolveTargets(for operation: Operation) throws -> [ClientInfo] {
        if let destination = dest {
            let resolvedDestination = try Self.resolveDestinationURL(from: destination)
            return [ClientInfo(id: .auto, name: "Custom", skillsDirectory: resolvedDestination)]
        }

        if client != .auto {
            return [try Self.clientInfo(for: client)]
        }

        let detected = Self.detectClients()
        if detected.isEmpty {
            if operation == .uninstall {
                return []
            }

            throw CLIError(
                errorDescription: "No supported AI clients detected. Use --client, --dest, or --print.",
                reason: .usage
            )
        }

        return detected
    }

    private static func detectClients() -> [ClientInfo] {
        Client.allCases
            .filter { $0 != .auto }
            .compactMap { try? clientInfoIfDetected(for: $0) }
    }

    private static func clientInfoIfDetected(for client: Client) throws -> ClientInfo? {
        let homeDirectory = homeDirectoryPath()
        let clientRootPath: String

        switch client {
        case .claude:
            clientRootPath = homeDirectory + "/.claude"
        case .agents:
            clientRootPath = homeDirectory + "/.agents"
        case .auto:
            return nil
        }

        guard FileManager.default.fileExists(atPath: clientRootPath) else {
            return nil
        }

        return try clientInfo(for: client)
    }

    private static func clientInfo(for client: Client) throws -> ClientInfo {
        let homeDirectory = homeDirectoryPath()

        switch client {
        case .claude:
            return ClientInfo(
                id: .claude,
                name: "Claude Code",
                skillsDirectory: URL(fileURLWithPath: homeDirectory).appendingPathComponent(".claude/skills", isDirectory: true)
            )
        case .agents:
            return ClientInfo(
                id: .agents,
                name: "Agents Skills",
                skillsDirectory: URL(fileURLWithPath: homeDirectory).appendingPathComponent(".agents/skills", isDirectory: true)
            )
        case .auto:
            throw CLIError(errorDescription: "Auto is not a concrete client target.", reason: .usage)
        }
    }

    static func homeDirectoryPath() -> String {
        ProcessInfo.processInfo.environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    private func isInteractiveTTY() -> Bool {
        isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0
    }

    private static func resolveDestinationURL(from rawValue: String) throws -> URL {
        let expandedPath = expandHomePrefix(rawValue)
        let standardizedPath = URL(fileURLWithPath: expandedPath).standardizedFileURL.path

        guard standardizedPath != "/" else {
            throw CLIError(errorDescription: "Refusing to use filesystem root as skills destination.", reason: .usage)
        }

        return URL(fileURLWithPath: standardizedPath, isDirectory: true)
    }

    private static func expandHomePrefix(_ path: String) -> String {
        if path == "~" {
            return homeDirectoryPath()
        }

        if path.hasPrefix("~/") {
            let suffix = String(path.dropFirst(2))
            return URL(fileURLWithPath: homeDirectoryPath()).appendingPathComponent(suffix).path
        }

        return path
    }
}
