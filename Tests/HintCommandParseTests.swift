import ArgumentParser
import Foundation
import Testing
@testable import Offsider
@testable import OffsiderCore

/// A command a hint names must run: an agent pastes it as it is, and one that exits 64 is a dead end.
@Suite("Suggested commands parse")
struct HintCommandParseTests {
    static let placeholders = [
        "<serial>": "emulator-5554", "<app id>": "com.example.app", "<apk>": "app.apk", "<file.png>": "shot.png",
        "<x>": "10", "<y>": "20", "<text>": "hello", "<udid>": AgentHookPolicyTests.testPhone, "<bundle id>": "com.example.app",
        "<App.app>": "App.app", "<DEVICE_ID>": "emulator-5554",
    ]

    /// The `offsider …` command in backticks in `text`, placeholders filled, as arguments after `offsider`.
    static func suggested(in text: String) throws -> [String] {
        let span = try #require(text.range(of: #"`offsider [^`]+`"#, options: .regularExpression), "no command in: \(text)")
        var command = String(text[span].dropFirst().dropLast())
        for (placeholder, ends) in ["<x>": ["10", "30"], "<y>": ["20", "40"]] {
            for value in ends { if let range = command.range(of: placeholder) { command.replaceSubrange(range, with: value) } }
        }
        for (placeholder, value) in placeholders { command = command.replacingOccurrences(of: placeholder, with: value) }
        #expect(!command.contains("<"), "unfilled placeholder in \(command)")
        return Array(try ShellTokenizer.tokenize(command).dropFirst())
    }

    /// Fails when the arguments would exit 64, as a usage error or one of the hints for an old or misspelt flag.
    static func expectParses(_ arguments: [String], from source: String) {
        #expect(CommandHints.hint(for: arguments) == nil, "\(source): \(arguments.joined(separator: " "))")
        do {
            _ = try OffsiderCommand.parseAsRoot(arguments)
        } catch {
            Issue.record("\(source): `offsider \(arguments.joined(separator: " "))` exits \(OffsiderCommand.exitCode(for: error).rawValue): \(OffsiderCommand.message(for: error))")
        }
    }

    /// One raw call for each command the hook suggests in place of adb or devicectl.
    static let rawCalls = [
        "adb devices -l",
        "adb -s emulator-5554 install -r build/app-release.apk",
        "adb -s emulator-5554 install-multiple base.apk split.apk",
        "adb -s emulator-5554 uninstall com.example.app",
        "adb -s emulator-5554 logcat",
        "adb -s emulator-5554 shell getprop ro.product.model",
        "adb -s emulator-5554 shell dumpsys package com.example.app",
        "adb -s emulator-5554 shell dumpsys meminfo com.example.app",
        "adb -s emulator-5554 exec-out screencap -p",
        "adb -s emulator-5554 shell pm clear com.example.app",
        "adb -s emulator-5554 shell settings get system accelerometer_rotation",
        "adb -s emulator-5554 shell am force-stop com.example.app",
        "adb -s emulator-5554 shell am start -n com.example.app/.Main",
        "adb -s emulator-5554 shell monkey -p com.example.app 1",
        "adb -s emulator-5554 shell input tap 10 20",
        "adb -s emulator-5554 shell input text hello",
        "adb -s emulator-5554 shell input swipe 1 2 3 4",
        "adb -s emulator-5554 shell input keyevent 4",
        "adb -s emulator-5554 shell uiautomator dump",
        "xcrun devicectl list devices",
        "xcrun devicectl device install app --device \(AgentHookPolicyTests.testPhone) App.app",
        "xcrun devicectl device uninstall app --device \(AgentHookPolicyTests.testPhone) com.example.app",
        "xcrun devicectl device process launch --device \(AgentHookPolicyTests.testPhone) com.example.app",
        "xcrun devicectl device process terminate --device \(AgentHookPolicyTests.testPhone) --pid 1",
        "xcrun devicectl device process signal --device \(AgentHookPolicyTests.testPhone) --pid 1",
        "xcrun devicectl device info apps --device \(AgentHookPolicyTests.testPhone)",
    ]

    @Test("every command the hook suggests in place of a raw adb or devicectl call parses", arguments: rawCalls)
    func hookSuggestionsParse(line: String) throws {
        let refusal = AgentHookPolicy.evaluate(line, context: AgentHookPolicyTests.context(unattended: true))
        #expect(refusal.decision == .deny)
        let reason = try #require(refusal.reason)
        #expect(!reason.contains("offsider guide"), "no shape matched \(line)")
        Self.expectParses(try Self.suggested(in: reason), from: line)
    }

    @Test("the raw calls above cover every command the hook can suggest")
    func everySuggestionIsCovered() throws {
        let source = try String(contentsOf: SourceLines.root.appendingPathComponent("OffsiderCore/Agents/AgentHookPolicy.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "static func adbEquivalent"))
        let end = try #require(source.range(of: "static func unreadable"))
        let suggestions = source[start.upperBound..<end.lowerBound].components(separatedBy: "\"offsider ").count - 1
        #expect(suggestions == Self.rawCalls.count, "add a raw call to rawCalls for each new suggestion")
    }

    @Test("the raw tree's refusals name a command that parses, with the device filled in")
    func rawSourceRefusalsParse() throws {
        let refusal = DescribeUI.rawSourceRefusal(device: "emulator-5554")
        #expect(try Self.suggested(in: refusal) == ["describe-ui", "--device", "emulator-5554"])
        Self.expectParses(try Self.suggested(in: refusal), from: "describe-ui --raw-source refusal")

        let deep = Data((String(repeating: "[", count: JSONShape.maxDepth + 1) + String(repeating: "]", count: JSONShape.maxDepth + 1)).utf8)
        let error = #expect(throws: CLIError.self) { try DescribeUI.rawSourceText(deep, device: "emulator-5554") }
        Self.expectParses(try Self.suggested(in: try #require(error).userFacingDescription), from: "describe-ui --raw-source cap")
    }

    @Test("no message in the source suggests describe-ui --json, which exits 64 without --find")
    func noDescribeJSONHint() throws {
        var found: [String] = []
        for folder in ["Sources/Offsider", "Sources/OffsiderCore", "Sources/OffsiderAndroid", "Sources/OffsiderIOSDevice"] {
            for file in PlainCallHintTests.files(under: folder, suffix: ".swift") {
                for literal in PlainCallHintTests.stringLiterals(try String(contentsOf: file, encoding: .utf8))
                where literal.text.range(of: #"describe-ui(?: --[a-z-]+(?: [^\s`"-][^\s`"]*)?)* --json\b"#, options: .regularExpression) != nil
                    && !literal.text.contains("--find") {
                    found.append("\(file.lastPathComponent):\(literal.line)")
                }
            }
        }
        #expect(found.isEmpty, "\(found)")
        Self.expectParses(["describe-ui", "--compact", "--device", "emulator-5554"], from: "the plain JSON read")
        let refused = #expect(throws: (any Error).self) { try OffsiderCommand.parseAsRoot(["describe-ui", "--json", "--device", "emulator-5554"]) }
        #expect(OffsiderCommand.exitCode(for: try #require(refused)) == .validationFailure)
    }
}
