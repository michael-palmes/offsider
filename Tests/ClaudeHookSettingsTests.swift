import Foundation
import Testing
@testable import Offsider
@testable import OffsiderCore

@Suite("Claude Code agent hook settings")
struct ClaudeHookSettingsTests {
    static let command = ClaudeHookSettings.command(executable: "/opt/homebrew/bin/offsider")

    func merged(_ text: String?, command: String? = command) throws -> AgentPermissionRules.Merge {
        try AgentPermissionRules.merge(.claudeCode, existing: text.map { Data($0.utf8) }, hookCommand: command)
    }

    func preToolUse(_ data: Data?) throws -> [[String: Any]] {
        let bytes = try #require(data)
        let root = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let hooks = try #require(root["hooks"] as? [String: Any])
        return try #require(hooks["PreToolUse"] as? [[String: Any]])
    }

    @Test("init adds one Bash group whose entries each run the hook behind one if filter, with a short timeout")
    func installsGroup() throws {
        let merge = try merged(nil)
        #expect(merge.hook)
        let groups = try preToolUse(merge.content)
        #expect(groups.count == 1)
        #expect(groups[0]["matcher"] as? String == "Bash")
        let entries = try #require(groups[0]["hooks"] as? [[String: Any]])
        #expect(entries.compactMap { $0["if"] as? String } == ClaudeHookSettings.filters)
        #expect(entries.allSatisfy { $0["command"] as? String == "/opt/homebrew/bin/offsider agent-hook claude" && $0["type"] as? String == "command" && $0["timeout"] as? Int == 10 })
        #expect(try merged(String(decoding: try #require(merge.content), as: UTF8.self)) == AgentPermissionRules.Merge(content: nil, added: 0))
    }

    @Test("every tool the hook watches has a filter, by name and by path")
    func filtersCoverWatchedTools() {
        for tool in AgentHookPolicy.watchedTools {
            #expect(ClaudeHookSettings.filters.contains("Bash(\(tool) *)") || ClaudeHookSettings.filters.contains("Bash(xcrun \(tool) *)"))
            #expect(ClaudeHookSettings.filters.contains("Bash(*/\(tool) *)"))
        }
    }

    @Test("another tool's hooks and the person's own stay where they are; a moved binary is updated in place")
    func keepsOtherHooks() throws {
        let theirs = #"{"type":"command","command":"/usr/local/bin/lint-check"}"#
        let old = #"{"type":"command","if":"Bash(offsider *)","command":"'/opt/a b/bin/offsider' agent-hook claude"}"#
        let text = #"{"hooks":{"PreToolUse":[{"matcher":"Edit","hooks":[\#(theirs)]},{"matcher":"Bash","hooks":[\#(old),\#(theirs)]}],"Stop":[{"hooks":[\#(theirs)]}]}}"#
        let merge = try merged(text)
        let groups = try preToolUse(merge.content)
        #expect(groups.count == 3)
        #expect(groups[0]["matcher"] as? String == "Edit")
        #expect((groups[1]["hooks"] as? [[String: Any]])?.first?["command"] as? String == Self.command, "the current group sits where the old entry was")
        #expect((groups[2]["hooks"] as? [[String: Any]])?.map { $0["command"] as? String } == ["/usr/local/bin/lint-check"])
        let rendered = String(decoding: try #require(merge.content), as: UTF8.self)
        #expect(rendered.contains("\"Stop\"") && !rendered.contains("a b/bin"))

        let removal = try AgentPermissionRules.remove(.claudeCode, existing: merge.content!)
        let left = String(decoding: try #require(removal.content), as: UTF8.self)
        #expect(!left.contains(ClaudeHookSettings.subcommand))
        #expect(left.contains("lint-check") && left.contains("\"Stop\""))
    }

    @Test("a hooks value of the wrong shape is refused rather than rewritten", arguments: [#"{"hooks": []}"#, #"{"hooks": {"PreToolUse": {}}}"#])
    func malformedHooks(text: String) {
        #expect(throws: AgentPermissionRules.MergeError.self) { try merged(text) }
    }

    @Test("a path with spaces or quotes is quoted for the shell and read back the same")
    func quoting() throws {
        let executable = "/opt/a b/it's/offsider"
        let command = ClaudeHookSettings.command(executable: executable)
        #expect(command == #"'/opt/a b/it'\''s/offsider' agent-hook claude"#)
        let data = try #require(try merged(nil, command: command).content)
        #expect(ClaudeHookSettings.state(data) == .current(executable: executable))
    }

    @Test("doctor passes only for the current hook with its binary in place")
    func doctor() throws {
        let current = try #require(try merged(nil).content)
        #expect(ClaudeHookSettings.state(nil) == .missing)
        #expect(ClaudeHookSettings.state(current) == .current(executable: "/opt/homebrew/bin/offsider"))
        let older = String(decoding: current, as: UTF8.self).replacingOccurrences(of: "\"timeout\": 10", with: "\"timeout\": 60")
        #expect(ClaudeHookSettings.state(Data(older.utf8)) == .outdated)

        #expect(ClaudeHookSettings.doctorVerdict(detected: false, state: .missing, runs: false).status == .skip)
        let missing = ClaudeHookSettings.doctorVerdict(detected: true, state: .missing, runs: false)
        #expect(missing.status == .warn && missing.hint == "Run offsider init --rules-only.")
        #expect(ClaudeHookSettings.doctorVerdict(detected: true, state: .outdated, runs: false).status == .warn)
        #expect(ClaudeHookSettings.doctorVerdict(detected: true, state: .current(executable: "/gone/offsider"), runs: false).detail.contains("/gone/offsider"))
        #expect(ClaudeHookSettings.doctorVerdict(detected: true, state: .current(executable: "/opt/homebrew/bin/offsider"), runs: true).status == .pass)
    }

    @Test("doctor's install.hook reads the settings file init writes")
    func doctorCheckOnDisk() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        #expect(Init.hookDoctorCheck(home: home.path).status == .warn)
        let bin = home.appendingPathComponent("offsider")
        FileManager.default.createFile(atPath: bin.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        #expect(Init.installRules([.claudeCode], home: home.path, hookExecutable: bin.path).failures.isEmpty)
        let check = Init.hookDoctorCheck(home: home.path)
        #expect(check.id == .installHook)
        #expect(check.status == .pass)
    }

    @Test("the hook runs the offsider it was installed from, never one in a build folder an agent may have edited")
    func hookExecutable() {
        let all: (String) -> Bool = { _ in true }
        #expect(Init.hookExecutable(argument: "/opt/homebrew/bin/offsider", path: "", isExecutable: all) == "/opt/homebrew/bin/offsider")
        #expect(Init.hookExecutable(argument: "offsider", path: "/usr/bin:/opt/homebrew/bin", isExecutable: { $0 == "/opt/homebrew/bin/offsider" }) == "/opt/homebrew/bin/offsider")
        #expect(Init.hookExecutable(argument: "/src/offsider/.build/debug/offsider", path: "/src/offsider/.build/debug:/opt/homebrew/bin", isExecutable: all) == "/opt/homebrew/bin/offsider")
        #expect(Init.hookExecutable(argument: ".build/debug/offsider", path: "relative/bin", isExecutable: all) == "offsider")
    }
}

@Suite("Agent hook command")
struct AgentHookCommandTests {
    static func input(_ command: String, tool: String = "Bash", mode: String = "auto") -> Data {
        let object: [String: Any] = ["tool_name": tool, "tool_input": ["command": command], "permission_mode": mode, "session_id": "s", "cwd": "/tmp"]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    static let home = FileManager.default.temporaryDirectory.appendingPathComponent("offsider-hook-\(UUID().uuidString)").path

    func answer(_ data: Data?, home: String = home) -> AgentHookPolicy.Decision? {
        AgentHookClaude.answer(data, home: home, managed: home + "/managed") { _ in .virtual }?.verdict.decision
    }

    @Test("other tools, lines without a watched tool and unreadable input get no answer, so Claude Code decides as it would")
    func silent() {
        #expect(answer(Self.input("offsider tap", tool: "Edit")) == nil)
        #expect(answer(Self.input("git status")) == nil)
        #expect(answer(Self.input("ls /opt/android-sdk/platform-tools/adb /tmp")) == nil)
        #expect(answer(Data("not json".utf8)) == nil)
        #expect(answer(nil) == nil)
    }

    @Test("input too long to read asks a person rather than letting a raw tool through unread")
    func oversized() {
        #expect(answer(Data(repeating: 0x20, count: AgentHookClaude.maximumInputBytes + 1)) == .ask)
    }

    @Test("an Offsider command on a simulator gets allow, and the JSON names Offsider")
    func allows() throws {
        let result = try #require(AgentHookClaude.answer(Self.input("offsider tap --id go --device 00000000-0000-0000-0000-000000000001"), home: Self.home, managed: Self.home) { _ in .virtual })
        #expect(result.verdict.decision == .allow)
        #expect(result.json.contains(#""permissionDecision":"allow""#))
    }

    @Test("dontAsk mode, or denyInsteadOfPrompting in the user's settings, turns a raw tool into a refusal naming Offsider")
    func unattended() throws {
        #expect(answer(Self.input("adb devices", mode: "dontAsk")) == .deny)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        #expect(answer(Self.input("xcrun devicectl list devices"), home: home.path) == .ask)
        try Data(#"{"permissions":{"denyInsteadOfPrompting":true}}"#.utf8).write(to: home.appendingPathComponent(".claude/settings.json"))
        #expect(answer(Self.input("xcrun devicectl list devices"), home: home.path) == .deny)
        let managed = home.appendingPathComponent("managed/managed-settings.d")
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: home.appendingPathComponent(".claude/settings.json"))
        try Data(#"{"permissions":{"denyInsteadOfPrompting":true}}"#.utf8).write(to: managed.appendingPathComponent("50-unattended.json"))
        #expect(answer(Self.input("adb devices"), home: home.path) == .deny, "a managed drop-in counts too")
    }

    @Test("the AVD folder follows the emulator's own variables and matches names exactly")
    func avdFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("Offsider_E2E.ini").path, contents: Data())
        #expect(AgentHookInput.isAVD("Offsider_E2E", environment: ["ANDROID_AVD_HOME": folder.path], home: "/nowhere"))
        #expect(!AgentHookInput.isAVD("offsider_e2e", environment: ["ANDROID_AVD_HOME": folder.path], home: "/nowhere"))
        #expect(!AgentHookInput.isAVD("Offsider_E2E", environment: [:], home: "/nowhere"))
    }

    @Test("a refusal's run line carries its first sentence only")
    func firstSentence() {
        #expect(AgentHookInput.firstSentence("One thing. Then more.") == "One thing.")
        #expect(AgentHookInput.firstSentence("Only one") == "Only one")
    }
}
