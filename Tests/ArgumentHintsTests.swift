import ArgumentParser
import Foundation
import OffsiderCore
import Testing
@testable import Offsider

@Suite("Argument hints")
@MainActor
struct ArgumentHintsTests {
    private let udidHint = "--udid was renamed to --device in 0.3.0. Run offsider devices to find device IDs."
    private let listHint = "list-simulators was renamed to list-devices in 0.3.0."

    @Test("type --file must come straight after the command, so the permission rules see it", arguments: [
        (["type", "--device", "emulator-5554", "--file", "notes.txt"], "--file"),
        (["type", "--allow-path", "--file=notes.txt"], "--file"),
    ])
    func reorderedFlagRefused(arguments: [String], flag: String) throws {
        let hint = try #require(ArgumentHints.hint(for: arguments))
        #expect(!hint.isLegacy)
        #expect(hint.message == ArgumentHints.flagFirst(command: arguments[0], flag: flag))
    }

    @Test("the same flags first, or as text after --, pass through", arguments: [
        ["wake", "--unlock", "--device", "emulator-5554"],
        ["wake", "--device", "emulator-5554", "--unlock"],
        ["type", "--file", "notes.txt", "--device", "emulator-5554"],
        ["type", "--device", "emulator-5554", "--", "--file"],
        ["wake", "--device", "emulator-5554"],
    ])
    func flagFirstPasses(arguments: [String]) {
        #expect(ArgumentHints.hint(for: arguments) == nil)
    }

    @Test("--udid in either form gets the rename hint", arguments: [
        ["tap", "-x", "1", "-y", "1", "--udid", "X"], ["describe-ui", "--udid=X"], ["--udid", "X", "tap"], ["doctor", "--udid"],
    ])
    func udidIsRenamed(arguments: [String]) {
        #expect(ArgumentHints.hint(for: arguments) == ArgumentHints.Hint(message: udidHint, isLegacy: true))
    }

    @Test("the list-simulators subcommand gets the rename hint")
    func listSimulatorsIsRenamed() {
        #expect(ArgumentHints.hint(for: ["list-simulators"])?.message == listHint)
        #expect(ArgumentHints.hint(for: ["list-simulators", "--udid", "X"])?.message == listHint)
    }

    @Test("current names, look-alikes, other commands' options and plain text are left to the parser", arguments: [
        [], ["list-devices"], ["tap", "--device", "X"], ["type", "list-simulators", "--device", "X"],
        ["batch", "--device", "X", "--step", "tap --udid Y"], ["tap", "--udids", "X"], ["type", "--device", "X", "--", "--udid"],
        ["wait", "--id", "a", "--timeout", "5"], ["tap", "--id", "a", "--wait-timeout", "5"], ["swipe", "--timeout"],
        ["type", "--device", "X", "--", "--timeout"], ["wait", "--id", "a", "--wait-timeout", "5"],
    ])
    func othersAreUntouched(arguments: [String]) {
        #expect(ArgumentHints.hint(for: arguments) == nil)
    }

    @Test("credential takes its action first, so a rule on offsider credential <action> sees it; help and a first action pass", arguments: [
        (["credential", "--app", "com.example.app", "remove", "qa"], true),
        (["credential", "--stdin", "add"], true),
        (["credential", "--", "add"], true),
        (["credential", "status", "--app", "com.example.app"], false),
        (["credential", "--help"], false),
        (["credential"], false),
    ])
    func credentialActionFirst(arguments: [String], hinted: Bool) {
        #expect(ArgumentHints.hint(for: arguments) == (hinted ? ArgumentHints.Hint(message: ArgumentHints.credentialActionFirst, isLegacy: false) : nil))
    }

    @Test("a credential action runs only as written, never in another case or padded", arguments: ["REMOVE", "Add", " status", "remove "])
    func credentialActionExact(action: String) {
        let error = #expect(throws: (any Error).self) { try CredentialCommand.parse([action, "--app", "com.example.app"]) }
        #expect(error.map { CredentialCommand.message(for: $0).contains("Unknown action '\(action)'") } == true)
    }

    @Test("describe-ui --find --json reaches the parser, so the short JSON report is printed rather than a usage error")
    func describeUIFindTakesJSON() throws {
        let arguments = ["describe-ui", "--find", "--id", "a", "--json"]
        #expect(ArgumentHints.hint(for: arguments) == nil)
        _ = try OffsiderCommand.parseAsRoot(arguments + ["--device", "X"])
    }

    @Test("the internal hid-broker keeps its --udid")
    func brokerKeepsUDID() {
        #expect(ArgumentHints.hint(for: ["hid-broker", "--udid", "X"]) == nil)
    }

    /// Each wrong option, the hint it gets, and the suggested command, which must parse.
    static let misnamed: [(wrong: [String], hint: String, suggestion: [String])] = [
        (["wait", "--id", "a", "--verify-timeout=5"], "wait takes --timeout <seconds>, not --verify-timeout.", ["wait", "--id", "a", "--timeout", "5"]),
        (["assert", "--id", "a", "--timeout", "5"], "assert checks once and has no --timeout. To wait for the condition, run offsider wait with the same selector and --timeout <seconds>.", ["wait", "--id", "a", "--timeout", "5"]),
        (["tap", "--id", "a", "--timeout", "5"], "tap has no --timeout: --wait-timeout <seconds> waits for the element to appear, and --verify-timeout <seconds> (with --verify) waits for the tap's effect.", ["tap", "--id", "a", "--wait-timeout", "5"]),
        (["tap", "--id", "a", "--timeout", "5"], "tap has no --timeout: --wait-timeout <seconds> waits for the element to appear, and --verify-timeout <seconds> (with --verify) waits for the tap's effect.", ["tap", "--id", "a", "--verify", "--verify-timeout", "5"]),
        (["tap", "--label-prefix", "Select"], "tap takes --label-contains <text> for part of a label, in the same case.", ["tap", "--label-contains", "Select"]),
        (["wait", "--label-includes", "Select"], "wait takes --label-contains <text> for part of a label, in the same case.", ["wait", "--label-contains", "Select"]),
        (["assert", "--label-prefix=Select"], "assert takes --label-contains <text> for part of a label, in the same case.", ["assert", "--label-contains", "Select"]),
        (["slider", "--label-includes", "Volume", "--value", "5"], "slider takes --label-contains <text> for part of a label, in the same case.", ["slider", "--label-contains", "Volume", "--value", "5"]),
        (["describe-ui", "--json"], "describe-ui prints JSON by default and takes --json only with --find; --format chooses json, ndjson or text.", ["describe-ui", "--format", "json"]),
        (["orientation", "--json", "--app", "com.example.app"], ArgumentHints.takesNoApp("orientation"), ["orientation", "--json"]),
        (["appearance", "--app=com.example.app"], ArgumentHints.takesNoApp("appearance"), ["appearance"]),
        (["content-size", "--app", "com.example.app"], ArgumentHints.takesNoApp("content-size"), ["content-size"]),
        (["posture", "--app", "com.example.app"], ArgumentHints.takesNoApp("posture"), ["posture"]),
        (["stay-awake", "--app", "com.example.app"], ArgumentHints.takesNoApp("stay-awake"), ["stay-awake"]),
    ]

    @Test("each misnamed option gets its hint as a usage error, never a rename", arguments: misnamed.indices)
    func misnamedOptionHints(index: Int) {
        let (wrong, hint, _) = Self.misnamed[index]
        #expect(ArgumentHints.hint(for: wrong) == ArgumentHints.Hint(message: hint, isLegacy: false))
    }

    @Test("each misnamed option really fails to parse, and each suggestion parses", arguments: misnamed.indices)
    func hintsMatchTheParser(index: Int) throws {
        let (wrong, _, suggestion) = Self.misnamed[index]
        #expect(throws: (any Error).self) { _ = try OffsiderCommand.parseAsRoot(wrong + ["--device", "X"]) }
        _ = try OffsiderCommand.parseAsRoot(suggestion + ["--device", "X"])
    }

    @Test("a batch step with a misnamed option fails with the same hint before anything is sent")
    func batchStepHint() async throws {
        let session = RecordingInputSession()
        let context = BatchContext(backend: StubBackend(session: session), device: session.device, axCachePolicy: .perBatch, typeSubmissionMode: .chunked, typeChunkSize: 1)
        let error = await #expect(throws: ReportedFailure.self) {
            try await Batch.runSteps(["tap --id a --timeout 5"], context: context, session: session, continueOnError: false, logger: OffsiderLogger())
        }
        #expect(error?.exitCode == .usage)
        #expect(error?.userFacingDescription.contains("tap has no --timeout") == true)
        #expect(session.calls.isEmpty)
    }

    @Test("--x for a one-dash option names the right flag, and the one-dash form parses", arguments: [
        (["tap", "--x", "100", "--y", "200"], "Use -x and -y, not --x and --y.", ["tap", "-x", "100", "-y", "200"]),
        (["tap", "-x", "100", "--y=200"], "Use -y, not --y.", ["tap", "-x", "100", "-y", "200"]),
        (["touch", "--x", "10", "-y", "20", "--down"], "Use -x, not --x.", ["touch", "-x", "10", "-y", "20", "--down"]),
    ])
    func oneDashOptionHint(wrong: [String], message: String, fixed: [String]) throws {
        #expect(CommandHints.hint(for: wrong) == ArgumentHints.Hint(message: message, isLegacy: false))
        #expect(throws: (any Error).self) { _ = try OffsiderCommand.parseAsRoot(wrong + ["--device", "X"]) }
        _ = try OffsiderCommand.parseAsRoot(fixed + ["--device", "X"])
    }

    @Test("--x is left to the parser where no option is -x, after --, or once written right", arguments: [
        ["swipe", "--x", "1"], ["type", "--device", "X", "--", "--x"], ["tap", "-x", "1", "-y", "2"], ["tap", "--xy", "1"], ["describe-ui", "--x"],
    ])
    func oneDashLeftAlone(arguments: [String]) {
        #expect(CommandHints.hint(for: arguments) == nil)
    }

    @Test("every command's one-dash options get the hint, read from the parser, so a new one needs no list")
    func everyOneDashOptionHinted() {
        var found: [String: Set<Character>] = [:]
        func walk(_ command: any ParsableCommand.Type, path: [String]) {
            let letters = CommandHints.oneDashLetters(of: command)
            if !letters.isEmpty { found[path.joined(separator: " ")] = letters }
            for letter in letters {
                #expect(CommandHints.hint(for: path + ["--\(letter)", "1"])?.message == "Use -\(letter), not --\(letter).", "\(path) -\(letter)")
            }
            for sub in command.configuration.subcommands { walk(sub, path: path + [sub._commandName]) }
        }
        walk(OffsiderCommand.self, path: [])
        #expect(found["tap"] == ["x", "y"])
        #expect(found["touch"] == ["x", "y"])
    }

    @Test("a letter another option takes with two dashes, or one with a long name too, is not one-dash only")
    func oneDashNeedsNoLongName() {
        #expect(CommandHints.oneDashLetters(of: OneDashFixture.self) == ["x"])
        #expect(CommandHints.hint(for: ["fixture", "--x", "1", "--y", "2", "--z", "3"], root: OneDashFixtureRoot.self)?.message == "Use -x, not --x.")
        #expect(CommandHints.hint(for: ["fixture", "--y", "2"], root: OneDashFixtureRoot.self) == nil)
    }

    @Test("double-dashed letters come before any --, in order and once each")
    func doubleDashedLetters() {
        #expect(ArgumentHints.doubleDashedLetters(["tap", "--y", "1", "--x=2", "--y", "3", "-x", "4", "--xy", "--1", "--", "--z"]) == ["y", "x"])
        #expect(ArgumentHints.oneDashHint(written: ["y", "z"], oneDashOnly: ["x", "y"]) == ArgumentHints.Hint(message: "Use -y, not --y.", isLegacy: false))
        #expect(ArgumentHints.oneDashHint(written: ["z"], oneDashOnly: ["x"]) == nil)
    }

    @Test("a batch step with --x fails with the one-dash hint before anything is sent")
    func batchStepOneDashHint() async throws {
        let session = RecordingInputSession()
        let context = BatchContext(backend: StubBackend(session: session), device: session.device, axCachePolicy: .perBatch, typeSubmissionMode: .chunked, typeChunkSize: 1)
        let error = await #expect(throws: ReportedFailure.self) {
            try await Batch.runSteps(["tap --x 10 --y 20"], context: context, session: session, continueOnError: false, logger: OffsiderLogger())
        }
        #expect(error?.exitCode == .usage)
        #expect(error?.userFacingDescription.contains("Use -x and -y, not --x and --y.") == true)
        #expect(session.calls.isEmpty)
    }

    @Test("--json counts only before --, where it is an option and not text")
    func asksForJSON() {
        #expect(ArgumentHints.asksForJSON(["tap", "--id", "a", "--json"]))
        #expect(!ArgumentHints.asksForJSON(["type", "--device", "X", "--", "--json"]))
        #expect(!ArgumentHints.asksForJSON(["batch", "--step", "tap --json"]))
    }

    @Test("wait takes --wait-timeout as --timeout, the name tap uses")
    func waitTakesWaitTimeout() throws {
        #expect(try Wait.parse(["--id", "a", "--wait-timeout", "5", "--device", "X"]).timeout == 5)
        #expect(try Wait.parse(["--id", "a", "--timeout", "7", "--device", "X"]).timeout == 7)
    }

    @Test("the binary prints the hint and exits with a usage error", arguments: [
        ("tap -x 1 -y 1 --udid X", "Error: --udid was renamed to --device in 0.3.0. Run offsider devices to find device IDs.\n"),
        ("list-simulators", "Error: list-simulators was renamed to list-devices in 0.3.0.\n"),
        ("credential --app com.example.app remove qa", "Error: \(ArgumentHints.credentialActionFirst)\n"),
        ("tap --x 100 --y 200", "Error: Use -x and -y, not --x and --y.\n"),
    ])
    func binaryPrintsHint(command: String, expected: String) async throws {
        let result = try await TestHelpers.runOffsiderCommandSeparated(command)

        #expect(result.exitCode == 64)
        #expect(result.stderr == expected)
        #expect(result.stdout.isEmpty)
    }
}

private struct OneDashFixtureRoot: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "fixture-root", subcommands: [OneDashFixture.self])
}

private struct OneDashFixture: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "fixture")

    @Option(name: .customShort("x")) var pointX: Int?
    @Option(name: .customShort("y")) var shortY: Int?
    @Option(name: .customLong("y")) var longY: Int?
    @Option(name: [.customShort("z"), .customLong("zed")]) var zed: Int?
}
