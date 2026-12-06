import Foundation
import Testing
@testable import Offsider
@testable import OffsiderCore

/// Claude Code's side, as its docs describe it: ask rules and the hook's `if` filters match each subcommand, past leading assignments and the wrappers it strips.
enum ClaudeCodeModel {
    static let strippedWrappers: Set<String> = ["timeout", "time", "nice", "nohup", "stdbuf", "command", "builtin", "noglob"]

    /// Each subcommand as written and with the stripped wrappers taken off; nil when the splitter cannot read the line.
    static func subcommands(_ line: String) -> [[String]]? {
        let text = line.hasPrefix("time ") ? String(line.dropFirst(5)) : line
        guard let parsed = ShellCommandLine.parse(text) else { return nil }
        return parsed.commands.map { command in
            var words = command.words.map(\.text)[...]
            let written = words.joined(separator: " ")
            while let first = words.first, strippedWrappers.contains(first) {
                words = words.dropFirst()
                if first == "timeout" { words = words.dropFirst() }
                if first == "nice", words.first == "-n" { words = words.dropFirst(2) }
            }
            return [written, words.joined(separator: " ")]
        }
    }

    /// The parts a loop or subshell holds, for a line the splitter refuses: split at `;` and `&&`, with a leading keyword dropped.
    static func roughParts(_ line: String) -> [String] {
        line.replacingOccurrences(of: "&&", with: ";").split(separator: ";").map { part in
            var text = part.trimmingCharacters(in: .whitespaces)
            for keyword in ["do ", "then "] where text.hasPrefix(keyword) { text = String(text.dropFirst(keyword.count)) }
            return text
        }
    }

    static func matches(_ rules: [String], _ line: String) -> Bool {
        let parts = subcommands(line)?.flatMap { $0 } ?? roughParts(line)
        return parts.contains { part in rules.contains { PlanBlockingRules.claudeMatches($0, command: part) } }
    }

    static func staticAsk(_ line: String, rules: [String] = AgentPermissionRules.patterns(.ask)) -> Bool {
        matches(rules, line)
    }

    /// The hook runs when a filter matches a subcommand, and always for a line Claude Code cannot split.
    static func hookRuns(_ line: String, filters: [String] = ClaudeHookSettings.filters) -> Bool {
        subcommands(line) == nil || matches(filters, line)
    }

    static func hookAnswer(_ line: String, unattended: Bool = false) -> AgentHookPolicy.Decision? {
        let object: [String: Any] = ["tool_name": "Bash", "tool_input": ["command": line], "permission_mode": unattended ? "dontAsk" : "auto"]
        let input = try! JSONSerialization.data(withJSONObject: object)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("offsider-raw-\(UUID().uuidString)").path
        return AgentHookClaude.answer(input, home: home, managed: home) { _ in .virtual }?.verdict.decision
    }

    /// Whether Claude Code shows a prompt for the line with init's current rules and hook.
    static func prompts(_ line: String) -> Bool {
        staticAsk(line) || hookRuns(line) && hookAnswer(line) == .ask
    }

    /// With the hook missing, failing or timing out: an ask rule still prompts, and an `onFailure: block` filter that matches refuses the call.
    static func heldWithBrokenHook(_ line: String) -> Bool {
        staticAsk(line) || matches(Array(ClaudeHookSettings.blockingFilters), line)
    }
}

@Suite("Raw tool asks")
struct RawToolAskTests {
    static let sdkAdb = "/opt/android-sdk/platform-tools/adb"
    static let xcodeDevicectl = "/Applications/Xcode.app/Contents/Developer/usr/bin/devicectl"

    /// Lines that only name a raw tool's path, or a folder called adb, and never run it.
    static let mustNotAsk = [
        "ls \(sdkAdb) /tmp/build-output",
        "grep -rn -F \"*/adb *\" Sources Tests",
        "file \(sdkAdb) ",
        "test -x \(sdkAdb) && echo found",
        "rg -n '/devicectl ' docs",
        "echo \"run \(sdkAdb) devices to list them\"",
        "du -sh /tmp/adb /tmp/other",
        "ls -l \(xcodeDevicectl) /tmp",
        "ls /usr/bin/xcrun devicectl-notes.txt",
        "xcrun --find devicectl",
        "command -v adb",
        "git commit -m \"fix adb parsing\"",
        "cat notes/adb devices.md",
    ]

    /// Lines that run adb or devicectl, by name, by path, in a list or a pipe, or behind a prefix.
    static let mustAsk: [(line: String, pathForm: Bool)] = [
        ("adb devices", false),
        ("\(sdkAdb) -s emulator-5554 shell getprop ro.product.model", true),
        ("~/Library/Android/sdk/platform-tools/adb devices", true),
        ("\"$ANDROID_HOME\"/platform-tools/adb devices", true),
        ("SDK=/opt/android-sdk; $SDK/platform-tools/adb devices", true),
        ("xcrun devicectl list devices", false),
        ("/usr/bin/xcrun devicectl list devices", true),
        ("\(xcodeDevicectl) list devices", true),
        ("cd /tmp && \(sdkAdb) devices", true),
        ("ls; \(sdkAdb) devices", true),
        ("echo hi | \(sdkAdb) shell", true),
        ("git status && adb devices", false),
        ("ANDROID_SERIAL=emulator-5554 \(sdkAdb) shell input tap 1 1", true),
        ("ANDROID_SERIAL=emulator-5554 adb shell input tap 1 1", false),
        ("env ANDROID_SERIAL=emulator-5554 \(sdkAdb) shell", true),
        ("env adb devices", false),
        ("env -u ANDROID_SERIAL adb devices", false),
        ("command \(sdkAdb) devices", true),
        ("command adb devices", false),
        ("sudo \(sdkAdb) kill-server", true),
        ("sudo -u me adb devices", false),
        ("time \(sdkAdb) devices", true),
        ("time adb devices", false),
        ("timeout 5 \(sdkAdb) wait-for-device", true),
        ("nohup /usr/bin/xcrun devicectl list devices", true),
        ("xcrun --sdk iphoneos devicectl list devices", false),
        ("xcrun -sdk iphoneos devicectl list devices", false),
        ("bash -c '\(sdkAdb) devices'", true),
        ("for s in a b; do \(sdkAdb) -s $s shell; done", true),
    ]

    @Test("a line that names a raw tool's path but never runs it raises no ask, now or with nobody to answer", arguments: mustNotAsk)
    func pathMentionsDoNotAsk(line: String) {
        #expect(!ClaudeCodeModel.prompts(line), "prompts: \(line)")
        #expect(ClaudeCodeModel.hookAnswer(line, unattended: true) != .deny, "refused unattended: \(line)")
    }

    @Test("the 6 Dec lines prompted under the older rules and no longer do")
    func sixDecemberLines() {
        let older = AgentPermissionRules.patterns(.ask) + AgentPermissionRules.retiredAsks.map(\.claudePattern)
        for line in ["ls \(Self.sdkAdb) /tmp/build-output", "grep -rn -F \"*/adb *\" Sources Tests"] {
            #expect(ClaudeCodeModel.staticAsk(line, rules: older), "the older rules matched: \(line)")
            #expect(!ClaudeCodeModel.prompts(line), "prompts: \(line)")
        }
    }

    @Test("a line that runs adb or devicectl still asks, and is refused naming Offsider when nobody can answer", arguments: mustAsk.map(\.line))
    func realRunsAsk(line: String) {
        #expect(ClaudeCodeModel.prompts(line), "no prompt: \(line)")
        #expect(ClaudeCodeModel.hookRuns(line) || ClaudeCodeModel.staticAsk(line))
        let refusal = AgentHookPolicy.evaluate(line, context: AgentHookPolicyTests.context(unattended: true))
        #expect(refusal.decision == .deny, "not refused unattended: \(line)")
        #expect(refusal.reason?.contains("`offsider") == true)
    }

    @Test("with the hook missing, failing or timing out, a raw tool run by path is still held: an ask rule prompts or the filter blocks", arguments: mustAsk.filter(\.pathForm).map(\.line))
    func brokenHookFailsClosed(line: String) {
        #expect(ClaudeCodeModel.heldWithBrokenHook(line), "free with a broken hook: \(line)")
    }

    @Test("the hook's path filters block on failure, and only those, so the static ask rules stay the floor for bare names")
    func blockingFiltersAreThePathOnes() throws {
        #expect(ClaudeHookSettings.blockingFilters.isSubset(of: Set(ClaudeHookSettings.filters)))
        for rule in AgentPermissionRules.retiredAsks {
            #expect(ClaudeHookSettings.blockingFilters.contains(rule.claudePattern), "\(rule.claudePattern) is held by a blocking filter")
        }
        let merge = try AgentPermissionRules.merge(.claudeCode, existing: nil, hookCommand: ClaudeHookSettings.command(executable: "/opt/homebrew/bin/offsider"))
        let content = try #require(merge.content)
        let root = try #require(try JSONSerialization.jsonObject(with: content) as? [String: Any])
        let entries = try #require(((root["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])
        for entry in entries {
            let filter = try #require(entry["if"] as? String)
            #expect((entry["onFailure"] as? String) == (ClaudeHookSettings.blockingFilters.contains(filter) ? "block" : nil), "\(filter)")
        }
    }

    @Test("no rule init adds starts with a wildcard, which would match any line that merely names the tool")
    func noLeadingWildcardRules() {
        for rule in AgentPermissionRules.rules {
            #expect(!rule.claude.hasPrefix("*"), "\(rule.claudePattern)")
        }
    }

    // MARK: Upgrade

    static let older = #"{"permissions":{"ask":["Bash(*/adb *)","Bash(*/devicectl *)","Bash(*/xcrun devicectl *)","Bash(git push *)"]}}"#
    static let hook = ClaudeHookSettings.command(executable: "/opt/homebrew/bin/offsider")

    static func askList(_ data: Data?) throws -> [String] {
        let bytes = try #require(data)
        let root = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        return try #require((root["permissions"] as? [String: Any])?["ask"] as? [String])
    }

    @Test("init keeps the older ask rules and says how a person removes them; only a person's retire takes them out, and only with the hook")
    func upgradeKeepsOlderAsks() throws {
        let kept = try AgentPermissionRules.merge(.claudeCode, existing: Data(Self.older.utf8), hookCommand: Self.hook)
        #expect(kept.retirable == 3 && kept.retired == 0)
        #expect(try Self.askList(kept.content).filter { $0.hasPrefix("Bash(*/") }.count == 3)

        let noHook = try AgentPermissionRules.merge(.claudeCode, existing: Data(Self.older.utf8), retire: true)
        #expect(noHook.retired == 0 && noHook.retirable == 3, "never without the hook that replaces them")

        let retired = try AgentPermissionRules.merge(.claudeCode, existing: Data(Self.older.utf8), hookCommand: Self.hook, retire: true)
        #expect(retired.retired == 3 && retired.retirable == 0)
        let asks = try Self.askList(retired.content)
        #expect(!asks.contains { $0.hasPrefix("Bash(*/") })
        #expect(asks.contains("Bash(git push *)") && asks.contains("Bash(adb *)"))
        #expect(AgentPermissionRules.resultLine(path: "~/.claude/settings.json", added: retired.added, hook: retired.hook, retired: retired.retired).contains("3 older asks removed"))
        #expect(try AgentPermissionRules.merge(.claudeCode, existing: retired.content, hookCommand: Self.hook) == AgentPermissionRules.Merge(content: nil, added: 0))
    }

    @Test("an older ask rule a person moved to deny stays theirs")
    func movedRuleStays() throws {
        let text = #"{"permissions":{"deny":["Bash(*/adb *)"]}}"#
        let merge = try AgentPermissionRules.merge(.claudeCode, existing: Data(text.utf8), hookCommand: Self.hook, retire: true)
        #expect(merge.retired == 0 && merge.retirable == 0)
        #expect(String(decoding: try #require(merge.content), as: UTF8.self).contains("Bash(*/adb *)"))
    }

    @Test("doctor names the older rules and the one command a person runs")
    func doctorNamesTheFix() {
        let verdict = AgentPermissionRules.doctorVerdict(detected: [.claudeCode], lacking: [], retiring: true)
        #expect(verdict.status == .warn)
        #expect(verdict.detail.contains("prompt on any line naming an adb or devicectl path"))
        #expect(verdict.hint == "A person runs `offsider init --rules-only --retire-old-asks` in their own terminal.")
        #expect(AgentPermissionRules.doctorVerdict(detected: [.claudeCode], lacking: []).status == .pass)
    }

    @Test("init and doctor on disk: an agent's run leaves the older rules and prints the command, a person's retire removes them")
    func onDisk() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let settings = home.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(Self.older.utf8).write(to: settings)

        let agentRun = Init.installRules([.claudeCode], home: home.path, hookExecutable: "/opt/homebrew/bin/offsider")
        #expect(agentRun.failures.isEmpty)
        #expect(agentRun.note?.contains(AgentPermissionRules.retireCommand) == true)
        #expect(try Self.askList(Data(contentsOf: settings)).contains("Bash(*/adb *)"))
        let doctor = Init.rulesDoctorVerdict(home: home.path)
        #expect(doctor.status == .warn && doctor.hint?.contains(AgentPermissionRules.retireCommand) == true)

        let personRun = Init.installRules([.claudeCode], home: home.path, hookExecutable: "/opt/homebrew/bin/offsider", retire: true)
        #expect(personRun.note == nil)
        #expect(try !Self.askList(Data(contentsOf: settings)).contains("Bash(*/adb *)"))
        #expect(Init.rulesDoctorVerdict(home: home.path).status == .pass)
    }

    @Test("retiring needs a person: no terminal is refused with the command, and a terminal still needs Touch ID")
    func retireNeedsAPerson() async throws {
        let fake = FakePresence()
        let refused = await PersonPresence.$terminal.withValue({ false }) {
            await PersonPresence.$current.withValue(fake) {
                await #expect(throws: CLIError.self) { try await Init.requirePersonToRetire() }
            }
        }
        #expect(refused?.reason == .personRequired)
        #expect(refused?.userFacingDescription.contains(AgentPermissionRules.retireCommand) == true)
        #expect(fake.reasons.isEmpty, "nothing is asked without a terminal")

        try await PersonPresence.$terminal.withValue({ true }) {
            try await PersonPresence.$current.withValue(fake) {
                try await Init.requirePersonToRetire()
            }
        }
        #expect(fake.reasons.count == 1)

        let cancelled = FakePresence(failure: PersonPresence.error(for: .userCancel))
        await PersonPresence.$terminal.withValue({ true }) {
            await PersonPresence.$current.withValue(cancelled) {
                await #expect(throws: CLIError.self) { try await Init.requirePersonToRetire() }
            }
        }
    }

    @Test("the hook refuses an agent's retire at once, naming the command a person runs")
    func hookRefusesRetire() {
        let verdict = AgentHookPolicy.evaluate(AgentPermissionRules.retireCommand, context: AgentHookPolicyTests.context())
        #expect(verdict.decision == .deny)
        #expect(verdict.reason?.contains("`\(AgentPermissionRules.retireCommand)`") == true)
    }
}
