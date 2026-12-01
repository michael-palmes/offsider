import Foundation
import Testing
@testable import Offsider
@testable import OffsiderCore

@Suite("Agent permission rules")
struct AgentPermissionRulesTests {
    private func settings(_ data: Data?) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: try #require(data))
        return try #require(object as? [String: Any])
    }

    private func permissions(_ data: Data?) throws -> [String: [String]] {
        let root = try settings(data)
        let block = try #require(root["permissions"] as? [String: Any])
        return block.compactMapValues { $0 as? [String] }
    }

    @Test("only raw adb and devicectl ask; the person-only flags deny; no Offsider command asks, as the agent hook decides those")
    func ruleSets() {
        let ask = AgentPermissionRules.patterns(.ask)
        let deny = AgentPermissionRules.patterns(.deny)
        #expect(Set(ask) == ["Bash(adb *)", "Bash(*/adb *)", "Bash(devicectl *)", "Bash(*/devicectl *)", "Bash(xcrun devicectl *)", "Bash(*/xcrun devicectl *)"])
        #expect(deny.allSatisfy { $0.hasPrefix("Bash(offsider ") })
        for pattern in ["Bash(offsider screenshot --no-mask-secure*)", "Bash(offsider batch --no-mask-secure*)", "Bash(offsider logs --no-redact*)", "Bash(offsider describe-ui --raw-source*)"] {
            #expect(deny.contains(pattern))
        }
        #expect(ask == ask.sorted() && deny == deny.sorted())
        #expect(AgentPermissionRules.rules.allSatisfy { !$0.reason.isEmpty && !$0.reason.contains("\"") && !$0.reason.contains("\u{2014}") })
    }

    @Test("no rule matches the person-only commands the hook passes for help or a plan, a login, or the commands that used to ask", arguments: [
        "offsider devices add --help", "offsider devices add --plan --json", "offsider credential join --help", "offsider unlock-code --help", "offsider unlock-code set --help",
        "offsider runner build --register-device --help", "offsider wake --unlock --help", "offsider login dev --device 00000000-0000-0000-0000-000000000001",
        "offsider credential signed-out --app com.example.app", "offsider permission grant camera --app com.example.app", "offsider type --file note.txt",
    ])
    func helpStaysReadable(command: String) {
        #expect(!matches(command, AgentPermissionRules.rules.map(\.claudePattern)))
        #expect(!AgentPermissionRules.codexRules.contains { command.split(separator: " ").map(String.init).starts(with: $0.codex) })
    }

    @Test("init takes out every rule it used to deny, and the old login ask, once; a person's own lists keep theirs")
    func olderRulesComeOut() throws {
        let denied = AgentPermissionRules.replacedRules.filter { $0.decision == .deny }.map(\.claudePattern)
        #expect(denied.count == 5)
        let older = Data(#"{"permissions": {"deny": \#(json(denied + ["Bash(rm -rf*)"])), "ask": ["Bash(offsider login*)"]}}"#.utf8)
        let merge = try AgentPermissionRules.merge(.claudeCode, existing: older)
        let rules = try permissions(merge.content)
        #expect(rules["deny"] == ["Bash(rm -rf*)"] + AgentPermissionRules.patterns(.deny))
        #expect(rules["ask"]?.contains("Bash(offsider login*)") == false)
        #expect(merge.replaced == 6)
        #expect(try AgentPermissionRules.merge(.claudeCode, existing: merge.content) == AgentPermissionRules.Merge(content: nil, added: 0))

        let allowed = try AgentPermissionRules.merge(.claudeCode, existing: Data(#"{"permissions": {"allow": ["Bash(offsider login*)"]}}"#.utf8))
        #expect(try permissions(allowed.content)["allow"] == ["Bash(offsider login*)"])

        let earlier = AgentPermissionRules.replacedRules.dropFirst().filter { !$0.codex.isEmpty }
        let codex = AgentPermissionRules.codexHeader + earlier.map { $0.codexRule + "\n" }.joined()
        let cleaned = try AgentPermissionRules.merge(.codex, existing: Data(codex.utf8))
        let text = String(decoding: try #require(cleaned.content), as: UTF8.self)
        #expect(cleaned.replaced == earlier.count)
        #expect(!text.contains(#""offsider", "login""#) && !text.contains(#""offsider", "permission""#) && !text.contains(#""devices", "add""#))
        #expect(!text.contains(#"decision="prompt", justification="Captures"#))
    }

    /// The `Bash(...)` patterns in `lists` that match `command` as Claude Code's prefix rules do.
    private func matches(_ command: String, _ patterns: [String]) -> Bool {
        patterns.contains { pattern in AgentPermissionRules.commandPrefix(pattern).map { command.hasPrefix($0) } ?? false }
    }

    @Test("no credential action meets a rule for either agent; the hook decides them by the device")
    func credentialActionsLeftToTheHook() {
        let actions = ["add"] + CredentialCommand.Action.allCases.map(\.rawValue)
        for action in actions {
            let command = "offsider credential \(action) --app com.example.app"
            #expect(!matches(command, AgentPermissionRules.rules.map(\.claudePattern)), "\(command)")
            #expect(!AgentPermissionRules.codexRules.contains { ["offsider", "credential", action, "--app"].starts(with: $0.codex) }, "Codex: \(command)")
        }
    }

    @Test("Offsider's earlier credential asks come out, once, and a rule the person moved stays theirs")
    func credentialAsksReplaced() throws {
        let earlier = ["Bash(offsider credential*)", "Bash(offsider credential add*)", "Bash(offsider credential signed-out*)", "Bash(offsider permission*)"]
        let older = Data(#"{"permissions": {"ask": \#(json(["Bash(git push*)"] + earlier))}}"#.utf8)
        let merge = try AgentPermissionRules.merge(.claudeCode, existing: older)
        let ask = try #require(try permissions(merge.content)["ask"])
        #expect(earlier.allSatisfy { !ask.contains($0) })
        #expect(ask.first == "Bash(git push*)")
        #expect(merge.replaced == earlier.count)
        #expect(merge.added == AgentPermissionRules.rules.count)
        #expect(AgentPermissionRules.resultLine(path: "~/.claude/settings.json", added: merge.added, replaced: merge.replaced) == "Rules added to ~/.claude/settings.json (\(merge.added) new, \(earlier.count) older replaced)")
        #expect(try AgentPermissionRules.merge(.claudeCode, existing: merge.content) == AgentPermissionRules.Merge(content: nil, added: 0))

        for list in ["allow", "deny"] {
            let moved = try AgentPermissionRules.merge(.claudeCode, existing: Data(#"{"permissions": {"\#(list)": ["Bash(offsider permission*)"]}}"#.utf8))
            #expect(try permissions(moved.content)[list]?.first == "Bash(offsider permission*)", "the person's own \(list) keeps it")
        }
    }

    @Test("a person's rules that ask or deny at least as much count as present, in any spelling; a weaker or broad allow does not")
    func coveringRulesCount() throws {
        let respelt = { (rule: AgentPermissionRules.Rule) in rule.claude.hasPrefix("offsider ") && rule.claude.hasSuffix("*") ? "Bash(\(rule.claude.dropLast()):*)" : rule.claudePattern }
        let all = AgentPermissionRules.rules.map(\.claudePattern)
        let deny = AgentPermissionRules.rules.filter { $0.decision == .deny }.map(respelt)
        let narrowed = Data(#"{"permissions": {"deny": \#(json(deny)), "ask": \#(json(AgentPermissionRules.patterns(.ask)))}}"#.utf8)
        #expect(deny != AgentPermissionRules.patterns(.deny), "the deny rules are spelt the person's way")
        #expect(try AgentPermissionRules.merge(.claudeCode, existing: narrowed) == AgentPermissionRules.Merge(content: nil, added: 0))

        let broadAllow = try AgentPermissionRules.merge(.claudeCode, existing: Data(#"{"permissions": {"allow": ["Bash(offsider*)"]}}"#.utf8))
        #expect(broadAllow.added == all.count, "an allow never stands in for a rule")
        let deniedAll = Data(#"{"permissions": {"deny": ["Bash(offsider *)"]}}"#.utf8)
        #expect(try AgentPermissionRules.merge(.claudeCode, existing: deniedAll).added == all.filter { !$0.hasPrefix("Bash(offsider ") }.count)
        let askedAll = Data(#"{"permissions": {"ask": ["Bash(offsider *)"]}}"#.utf8)
        #expect(try AgentPermissionRules.merge(.claudeCode, existing: askedAll).added == all.count, "an ask never stands in for a deny")
    }

    @Test("a person's exact Codex line decides its rule, whichever way they changed it, and init adds no prompt over it", arguments: [
        (#"pattern=["offsider", "logs", "--no-redact"], decision="allow""#, #"pattern=["offsider", "logs", "--no-redact"], decision="forbidden""#),
        (#"pattern=["adb"], decision="forbidden""#, #"pattern=["adb"], decision="prompt""#),
    ])
    func codexExactEditDecides(line: String, added: String) throws {
        let edited = AgentPermissionRules.codexHeader + "prefix_rule(\(line), justification=\"mine\")\n"
        let merge = try AgentPermissionRules.merge(.codex, existing: Data(edited.utf8))
        let text = String(decoding: try #require(merge.content), as: UTF8.self)
        #expect(!text.contains(added))
        #expect(merge.added == AgentPermissionRules.codexRules.count - 1)
    }

    @Test("a broader allow in Codex still gets the rule added")
    func codexBroadAllowStillAdds() throws {
        let edited = AgentPermissionRules.codexHeader + #"prefix_rule(pattern=["offsider"], decision="allow", justification="mine")"# + "\n"
        #expect(try AgentPermissionRules.merge(.codex, existing: Data(edited.utf8)).added == AgentPermissionRules.codexRules.count)
    }

    @Test("Claude Code asks before raw adb and devicectl by full path; Codex, which matches words from the start, gets no such line")
    func fullPathRules() throws {
        let ask = AgentPermissionRules.patterns(.ask)
        for pattern in ["Bash(*/adb *)", "Bash(*/devicectl *)", "Bash(*/xcrun devicectl *)"] {
            #expect(ask.contains(pattern))
        }
        let merge = try AgentPermissionRules.merge(.codex, existing: nil)
        let text = String(decoding: try #require(merge.content), as: UTF8.self)
        #expect(text.contains(#"pattern=["adb"]"#))
        #expect(!text.contains("pattern=[]") && !text.contains("*/"))
        #expect(!AgentPermissionRules.printedJSON().contains("pattern=[]"))
    }

    @Test("the flags only a person may pass are denied for Claude Code and forbidden for Codex where it can match them")
    func personOnlyFlagsDeny() {
        let deny = AgentPermissionRules.patterns(.deny)
        for pattern in ["Bash(offsider record-video --unmasked*)", "Bash(offsider stream-video --unmasked*)", "Bash(offsider logs --no-redact*)", "Bash(offsider rn logbox * --no-redact*)"] {
            #expect(deny.contains(pattern))
        }
        #expect(AgentPermissionRules.codexRules.filter { $0.decision == .deny }.allSatisfy { $0.codexRule.contains(#"decision="forbidden""#) })
        #expect(AgentPermissionRules.codexRules.filter { $0.decision == .ask }.allSatisfy { ["adb", "devicectl", "xcrun"].contains($0.codex[0]) })
    }

    private func json(_ patterns: [String]) -> String {
        "[" + patterns.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
    }

    @Test("Codex's earlier credential and permission prompts come out, a comment decides nothing, and a moved line stays")
    func codexCredentialRules() throws {
        let older = AgentPermissionRules.codexHeader + #"prefix_rule(pattern=["offsider", "credential"], decision="prompt", justification="Saves, shares or removes test passwords.")"# + "\n"
            + #"prefix_rule(pattern=["offsider", "permission"], decision="prompt", justification="Grants or revokes app permissions that outlive the command.")"# + "\n"
        let merge = try AgentPermissionRules.merge(.codex, existing: Data(older.utf8))
        let text = String(decoding: try #require(merge.content), as: UTF8.self)
        #expect(!text.contains(#""offsider", "credential""#) && !text.contains(#""offsider", "permission""#))
        #expect(merge.added == AgentPermissionRules.codexRules.count)
        #expect(merge.replaced == 2)
        #expect(try AgentPermissionRules.merge(.codex, existing: merge.content).added == 0)

        let commented = AgentPermissionRules.codexHeader + #"# prefix_rule(pattern=["offsider"], decision="forbidden")"# + "\n"
        #expect(try AgentPermissionRules.merge(.codex, existing: Data(commented.utf8)).added == AgentPermissionRules.codexRules.count, "a comment decides nothing")

        let moved = older.replacingOccurrences(of: #"decision="prompt""#, with: #"decision="allow""#)
        let kept = String(decoding: try #require(try AgentPermissionRules.merge(.codex, existing: Data(moved.utf8)).content), as: UTF8.self)
        #expect(kept.hasPrefix(moved))
    }

    @Test("an agent counts as installed only when its own folder exists")
    func detection() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        #expect(AgentPermissionRules.detect(home: home.path).isEmpty)

        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        #expect(AgentPermissionRules.detect(home: home.path) == [.codex])

        try Data().write(to: home.appendingPathComponent(".claude"))
        #expect(AgentPermissionRules.detect(home: home.path) == [.codex], "a plain file named .claude is not Claude Code")

        try FileManager.default.removeItem(at: home.appendingPathComponent(".claude"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        #expect(AgentPermissionRules.detect(home: home.path) == [.claudeCode, .codex])
    }

    @Test("merging keeps the person's settings and rules, adds only what is missing and leaves their own choices")
    func mergeKeepsExisting() throws {
        let existing = Data("""
        {"model": "opus", "permissions": {"allow": ["Bash(git status)", "Bash(adb *)"], "deny": ["Bash(rm -rf*)"]}, "env": {"A": "1", "N": 2.5}}
        """.utf8)
        let merge = try AgentPermissionRules.merge(.claudeCode, existing: existing)
        let total = AgentPermissionRules.rules.count
        #expect(merge.added == total - 1, "adb was already allowed by the person")

        let rules = try permissions(merge.content)
        #expect(rules["allow"] == ["Bash(git status)", "Bash(adb *)"])
        #expect(rules["deny"] == ["Bash(rm -rf*)"] + AgentPermissionRules.patterns(.deny))
        #expect(rules["ask"]?.contains("Bash(adb *)") == false)

        let text = String(decoding: try #require(merge.content), as: UTF8.self)
        let model = try #require(text.range(of: "\"model\""))
        let permissionsKey = try #require(text.range(of: "\"permissions\""))
        let env = try #require(text.range(of: "\"env\""))
        #expect(model.lowerBound < permissionsKey.lowerBound && permissionsKey.lowerBound < env.lowerBound, "key order is kept")
        let root = try settings(merge.content)
        #expect((root["env"] as? [String: Any])?["N"] as? Double == 2.5)

        let again = try AgentPermissionRules.merge(.claudeCode, existing: merge.content)
        #expect(again == AgentPermissionRules.Merge(content: nil, added: 0))
    }

    @Test("a missing or blank settings file gets a permissions block with every rule")
    func mergeFromNothing() throws {
        for existing in [nil, Data("\n".utf8)] {
            let merge = try AgentPermissionRules.merge(.claudeCode, existing: existing)
            #expect(merge.added == AgentPermissionRules.rules.count)
            let rules = try permissions(merge.content)
            #expect(rules["deny"] == AgentPermissionRules.patterns(.deny))
            #expect(rules["ask"] == AgentPermissionRules.patterns(.ask))
        }
    }

    @Test("a file that is not strict JSON, or holds the wrong shapes, is refused rather than rewritten")
    func malformedRefused() {
        let cases = ["{\"a\": 1,}", "// note\n{}", "[]", "{\"permissions\": []}", "{\"permissions\": {\"deny\": \"x\"}}", "{\"a\": 1, \"a\": 2}", "{\"a\": 01}"]
        for text in cases {
            #expect(throws: AgentPermissionRules.MergeError.self, Comment(rawValue: text)) {
                try AgentPermissionRules.merge(.claudeCode, existing: Data(text.utf8))
            }
        }
        #expect(throws: AgentPermissionRules.MergeError.tooLarge) {
            try AgentPermissionRules.merge(.claudeCode, existing: Data(count: AgentPermissionRules.maxFileBytes + 1))
        }
    }

    @Test("strings with escapes and non-ASCII text survive the round trip")
    func escapesRoundTrip() throws {
        let existing = Data(#"{"note": "line\none \"quoted\" é 😀 tab\t", "big": 12345678901234}"#.utf8)
        let merge = try AgentPermissionRules.merge(.claudeCode, existing: existing)
        let root = try settings(merge.content)
        #expect(root["note"] as? String == "line\none \"quoted\" é 😀 tab\t")
        #expect((root["big"] as? NSNumber)?.int64Value == 12_345_678_901_234)
    }

    @Test("Codex gets prefix rules that prompt before raw tools and forbid person-only flags, appended once")
    func codexRules() throws {
        let merge = try AgentPermissionRules.merge(.codex, existing: nil)
        let text = String(decoding: try #require(merge.content), as: UTF8.self)
        #expect(merge.added == AgentPermissionRules.codexRules.count)
        #expect(text.contains(#"prefix_rule(pattern=["xcrun", "devicectl"], decision="prompt", justification="#))
        #expect(text.contains(#"prefix_rule(pattern=["offsider", "screenshot", "--no-mask-secure"], decision="forbidden", justification="#))
        #expect(!text.contains("untrusted"))
        #expect(try AgentPermissionRules.merge(.codex, existing: merge.content).added == 0)

        let edited = text.replacingOccurrences(of: "Captures password fields unmasked; a person runs it.", with: "My own words.")
            .replacingOccurrences(of: #"prefix_rule(pattern=["adb"], decision="prompt""#, with: "# removed")
        let topUp = try AgentPermissionRules.merge(.codex, existing: Data(edited.utf8))
        #expect(topUp.added == 1, "a reworded justification still counts; the removed adb rule comes back")
        #expect(String(decoding: try #require(topUp.content), as: UTF8.self).hasPrefix(edited))
    }

    @Test("doctor names the installed agents that lack the rules and the one command that adds them")
    func doctorVerdict() {
        #expect(AgentPermissionRules.doctorVerdict(detected: [], lacking: []).status == .skip)
        let lacking = AgentPermissionRules.doctorVerdict(detected: [.claudeCode, .codex], lacking: [.codex])
        #expect(lacking.status == .warn)
        #expect(lacking.detail.contains("Codex"))
        #expect(lacking.hint == "Run offsider init --rules-only.")
        #expect(AgentPermissionRules.doctorVerdict(detected: [.claudeCode], lacking: []).status == .pass)
        let outdated = AgentPermissionRules.doctorVerdict(detected: [.claudeCode], lacking: [], outdated: [.claudeCode])
        #expect(outdated.status == .warn)
        #expect(outdated.detail == "Claude Code has an older Offsider rule to replace")
        #expect(outdated.hint == "Run offsider init --rules-only.")
    }

    @Test("doctor warns about an older rule until init replaces it, and says lacks only when a rule is missing")
    func doctorAfterReplacement() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let current = try #require(try AgentPermissionRules.merge(.claudeCode, existing: nil).content)
        var root = try settings(current)
        var block = try #require(root["permissions"] as? [String: [String]])
        block["ask"]?.append("Bash(offsider credential*)")
        root["permissions"] = block
        try JSONSerialization.data(withJSONObject: root).write(to: claude.appendingPathComponent("settings.json"))

        #expect(Init.rulesDoctorVerdict(home: home.path).detail == "Claude Code has an older Offsider rule to replace")
        #expect(Init.installRules([.claudeCode], home: home.path, hookExecutable: "/opt/homebrew/bin/offsider").lines == ["Rules updated in ~/.claude/settings.json (1 older replaced, agent hook set)"])
        #expect(Init.rulesDoctorVerdict(home: home.path).status == .pass)
    }

    @Test("installing writes 0600 through a symlink, says how many were added, then says they are present")
    func installWritesAndIsIdempotent() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = home.appendingPathComponent(".claude")
        let dotfiles = home.appendingPathComponent("dotfiles")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        let real = dotfiles.appendingPathComponent("settings.json")
        try Data(#"{"theme": "dark"}"#.utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: claude.appendingPathComponent("settings.json"), withDestinationURL: real)

        let first = Init.installRules([.claudeCode, .codex], home: home.path, hookExecutable: "/opt/homebrew/bin/offsider")
        #expect(first.failures.isEmpty)
        #expect(first.lines == ["Rules added to ~/.claude/settings.json (\(AgentPermissionRules.rules.count) new, agent hook set)", "Rules added to ~/.codex/rules/offsider.rules (\(AgentPermissionRules.codexRules.count) new)"])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: claude.appendingPathComponent("settings.json").path) == real.path)
        #expect(try settings(Data(contentsOf: real))["theme"] as? String == "dark")
        let mode = try FileManager.default.attributesOfItem(atPath: real.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(Init.rulesDoctorVerdict(home: home.path).status == .pass)

        let second = Init.installRules([.claudeCode, .codex], home: home.path, hookExecutable: "/opt/homebrew/bin/offsider")
        #expect(second.lines == ["Rules already present in ~/.claude/settings.json", "Rules already present in ~/.codex/rules/offsider.rules"])
    }

    @Test("a malformed settings file is left byte for byte and named in one line")
    func malformedLeftUntouched() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let original = Data("{\"permissions\": {\"deny\": [}\n".utf8)
        try original.write(to: claude.appendingPathComponent("settings.json"))

        let result = Init.installRules([.claudeCode], home: home.path, hookExecutable: "/opt/homebrew/bin/offsider")
        #expect(result.lines.isEmpty)
        #expect(result.failures == ["~/.claude/settings.json is not valid JSON, so it was left as is. Fix it, then run offsider init --rules-only."])
        #expect(try Data(contentsOf: claude.appendingPathComponent("settings.json")) == original)
        #expect(Init.rulesDoctorVerdict(home: home.path).status == .warn)
    }

    @Test("removing takes out exactly what merging added, an older rule too, and leaves a rule the person moved")
    func removeUndoesMerge() throws {
        let person = Data(#"{"permissions":{"allow":["Bash(offsider login*)","Bash(git status)"],"ask":["Bash(offsider credential*)"]},"theme":"dark"}"#.utf8)
        let merged = try #require(try AgentPermissionRules.merge(.claudeCode, existing: person, hookCommand: ClaudeHookSettings.command(executable: "/opt/homebrew/bin/offsider")).content)
        #expect(String(decoding: merged, as: UTF8.self).contains(ClaudeHookSettings.subcommand))
        let removal = try AgentPermissionRules.remove(.claudeCode, existing: merged)
        let left = String(decoding: try #require(removal.content), as: UTF8.self)
        #expect(!left.contains(ClaudeHookSettings.subcommand) && !left.contains("\"hooks\""))
        #expect(left.contains("Bash(offsider login*)") && left.contains("Bash(git status)") && left.contains("\"theme\""))
        #expect(!left.contains("Bash(offsider credential*)"))
        #expect(!AgentPermissionRules.rules.contains { left.contains($0.claudePattern) })
        #expect(try AgentPermissionRules.remove(.claudeCode, existing: Data(left.utf8)).removed == 0)
    }

    @Test("a Codex rules file holding only Offsider's rules goes; one with the person's own lines keeps them")
    func removeCodexRules() throws {
        let ours = try #require(try AgentPermissionRules.merge(.codex, existing: nil).content)
        let removal = try AgentPermissionRules.remove(.codex, existing: ours)
        #expect(removal.deletesFile && removal.removed == AgentPermissionRules.codexRules.count)

        let mine = #"prefix_rule(pattern=["adb", "shell"], decision="prompt", justification="mine")"#
        let shared = Data((String(decoding: ours, as: UTF8.self) + mine + "\n").utf8)
        let kept = try AgentPermissionRules.remove(.codex, existing: shared)
        #expect(!kept.deletesFile)
        #expect(String(decoding: try #require(kept.content), as: UTF8.self).contains(mine))
        #expect(try AgentPermissionRules.remove(.codex, existing: nil).removed == 0)
    }
}
