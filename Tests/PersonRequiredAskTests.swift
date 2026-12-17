import Foundation
import LocalAuthentication
import OffsiderCore
@testable import OffsiderIOSDevice
import Testing
@testable import Offsider

private struct BareRefusal: OffsiderFailure {
    var reason: FailureReason { .personRequired }
    var failureMessage: String { "only a person can do this" }
}

@Suite("Every person_required carries an ask", .serialized)
@MainActor
struct PersonRequiredAskTests {
    static let arguments = ["unlock-code", "set", "--device", "emulator-5554"]

    static func unattended<T>(_ body: () throws -> T) rethrows -> T {
        try Unattended.$isOn.withValue(true) {
            try Unattended.$arguments.withValue({ arguments }) { try body() }
        }
    }

    @Test("a terminal-only step refused unattended asks for the command in the person's own terminal")
    func terminalSteps() throws {
        let error = Self.unattended { #expect(throws: CLIError.self) { try PersonPresence.requireTerminal(instead: "Ask the user.") } }
        #expect(error?.reason == .personRequired)
        #expect(error?.ask == "Can you run `offsider unlock-code set --device emulator-5554` in your own terminal?")
        let piped = Self.unattended { #expect(throws: CLIError.self) { try PersonPresence.requireControllingTerminal(instead: "Ask the user.") } }
        #expect(piped?.ask == error?.ask)
    }

    @Test("with no terminal and nobody unattended, the step still carries its ask")
    func noTerminal() {
        let error = Unattended.$isOn.withValue(false) {
            Unattended.$arguments.withValue({ ["guard", "approve"] }) {
                PersonPresence.$terminal.withValue({ false }) {
                    #expect(throws: CLIError.self) { try PersonPresence.requireTerminal(instead: "Ask the user.") }
                }
            }
        }
        #expect(error?.ask == "Can you run `offsider guard approve` in your own terminal?")
    }

    @Test("unlock-code set from a pipe names its own command, device included")
    func unlockCode() async {
        let error = await Unattended.$isOn.withValue(true) {
            await #expect(throws: CLIError.self) { _ = try await UnlockCodeCommand.confirmedStandardInput(name: "Test Pixel", device: "ZZ0000000001") }
        }
        #expect(error?.ask == "Can you run `offsider unlock-code set --device ZZ0000000001` in your own terminal?")
    }

    @Test("an agent's capture with the password mask off asks for the capture in the person's terminal")
    func unmaskedCapture() {
        UnmaskedConsent.confirmed = false
        let error = Unattended.$arguments.withValue({ ["screenshot", "--no-mask-secure", "--device", "emulator-5554"] }) {
            #expect(throws: CLIError.self) { try UnmaskedConsent.require(profile: .agent) }
        }
        #expect(error?.reason == .personRequired)
        #expect(error?.ask == "Can you run `offsider screenshot --no-mask-secure --device emulator-5554` in your own terminal?")
    }

    @Test("an ask never spells out a selector: the step is named in plain words instead")
    func selectorStaysOut() {
        let ask = Unattended.$arguments.withValue({ ["credential", "add", "--app", "com.example.app", "--mask-text", "hunter2"] }) { PersonPresence.terminalAsk() }
        #expect(ask == "Can you run this Offsider step again in your own terminal?")
        #expect(!ask.contains("hunter2"))
    }

    @Test("text typed into the device never reaches an ask, from the terminal step or a refused Touch ID")
    func typedTextStaysOut() {
        let typed = ["type", "plain words", "--device", "emulator-5554"]
        let ask = Unattended.$arguments.withValue({ typed }) { PersonPresence.terminalAsk() }
        #expect(ask == "Can you run this Offsider step again in your own terminal?")
        let error = Unattended.$arguments.withValue({ typed }) { PersonPresence.error(for: .userCancel) }
        #expect(error.ask?.contains("plain words") == false)
        let step = Unattended.$arguments.withValue({ ["batch", "--step", "type plain words", "--device", "emulator-5554"] }) { PersonPresence.terminalAsk() }
        #expect(!step.contains("plain words"))
    }

    @Test("a cancelled or failed Touch ID asks for the rerun at the Mac", arguments: [LAError.Code.userCancel, .notInteractive, .authenticationFailed, nil] as [LAError.Code?])
    func touchID(code: LAError.Code?) {
        let error = Unattended.$arguments.withValue({ Self.arguments }) { PersonPresence.error(for: code) }
        #expect(error.reason == .personRequired)
        #expect(error.ask == "Can you run `offsider unlock-code set --device emulator-5554` at the Mac and confirm with Touch ID?")
    }

    @Test("a new runner prefix asks for runner build in the person's terminal")
    func runnerPrefix() {
        let payload = ErrorReporter.payload(for: RunnerPrefixNeedsPerson(prefix: "com.example", udid: "00000000-0000000000000001"), deviceName: nil)
        #expect(payload.ask == "Can you run `offsider runner build --device 00000000-0000000000000001` in your own terminal?")
    }

    @Test("a person_required that names no ask is reported with this command's", arguments: [true, false])
    func reporterFills(viaCLIError: Bool) {
        let payload = Unattended.$arguments.withValue({ Self.arguments }) {
            let error: any Error = viaCLIError ? CLIError(errorDescription: "only a person can do this", reason: .personRequired) : BareRefusal()
            return ErrorReporter.payload(for: error, deviceName: nil)
        }
        #expect(payload.ask == "Can you run `offsider unlock-code set --device emulator-5554` in your own terminal?")
    }

    @Test("a queued step from type keeps the typed text out of its manifest line")
    func typedTextNotQueued() throws {
        let fixture = try RunFixture()
        _ = try fixture.start()
        let typed = ["plain words", "--device", "emulator-5554"]
        PersonStepQueue(environment: fixture.environment(), command: "type", arguments: typed).record(ask: "Can you approve it?", exit: 1, reason: "person_required", device: nil)
        PersonStepQueue(environment: fixture.environment(), command: "tap", arguments: ["--id", "ok"]).record(ask: "Can you approve it?", exit: 1, reason: "person_required", device: nil)
        let lines = fixture.manifest()
        #expect(lines.map(\.command) == ["type", "tap"])
        #expect(lines[0].args == nil && !lines[0].jsonLine().contains("plain words"))
        #expect(lines[1].args == ["--id", "ok"])
    }

    @Test("unattended, a terminal-only refusal lands in the run's manifest and counts as a step for a person")
    func queuedInRun() async throws {
        UnmaskedConsent.confirmed = false
        let fixture = try RunFixture()
        _ = try fixture.start()
        let queue = PersonStepQueue(environment: fixture.environment(), command: "unlock-code set", arguments: ["--device", "emulator-5554"])
        await PersonStepQueue.$current.withValue(queue) {
            await Unattended.$isOn.withValue(true) {
                await Unattended.$arguments.withValue({ Self.arguments }) {
                    await #expect(throws: CLIError.self) {
                        try await CommandScope().run { try PersonPresence.requireControllingTerminal(instead: "Ask the user.") }
                    }
                    await #expect(throws: CLIError.self) {
                        try await CommandScope().run { try UnmaskedConsent.require(profile: .agent) }
                    }
                }
            }
        }
        let lines = fixture.manifest()
        #expect(lines.count == 2)
        #expect(lines.allSatisfy { $0.reason == "person_required" && $0.ask?.contains("`offsider unlock-code set --device emulator-5554`") == true })
        #expect(try RunRegistry.status(all: false, in: fixture.environment()).runs.first?.personSteps == 2)
    }

    @Test("every person_required in the sources names its own ask")
    func sourcesNameAnAsk() throws {
        let lines = try #require(SourceLines.all)
        var missing: [String] = []
        for (index, line) in lines.enumerated() where !line.isComment {
            let text = line.text
            if text.contains("reason: .personRequired") || text.contains("CLIError.personRequired(") || text.contains("return .personRequired(") {
                let window = lines[index..<min(index + 6, lines.count)].filter { $0.file == line.file }.map(\.text).joined(separator: "\n")
                if !window.contains("ask:") { missing.append(line.location) }
            }
            if text.contains("{ .personRequired }") {
                let body = lines.filter { $0.file == line.file && abs($0.number - line.number) <= 8 }.map(\.text).joined(separator: "\n")
                if !body.contains("var ask:") { missing.append(line.location) }
            }
        }
        #expect(missing.isEmpty, "person_required without an ask at: \(missing.joined(separator: ", "))")
    }
}
