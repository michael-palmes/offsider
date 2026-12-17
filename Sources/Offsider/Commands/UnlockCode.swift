import ArgumentParser
import Foundation
import OffsiderAndroid
import OffsiderCore

struct UnlockCodeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "unlock-code",
        abstract: "Save, check or remove the lock screen PIN or password `wake --unlock` types on an Android device.",
        discussion: """
        The code is kept in your login Keychain under the phone's serial or the AVD's name, never in a file, an \
        argument or Offsider's output. `set` asks for it twice, showing a dot for each character, or reads one line with --stdin: \
        4 to 64 printable ASCII characters (a PIN is 4 to 16 digits). Save codes only for test devices: anything \
        that can run commands as you can then unlock them. A connected phone is named by its maker and model, read \
        with one `getprop`; nothing else is sent to the device.

        Examples:
          offsider unlock-code set --device PHONE_SERIAL
          op read op://Devices/phone/code | offsider unlock-code set --stdin --device PHONE_SERIAL
          offsider unlock-code status --device PHONE_SERIAL
          offsider unlock-code remove --device PHONE_SERIAL
        """
    )

    enum Action: String, CaseIterable {
        case set
        case status
        case remove
    }

    @Argument(help: ArgumentHelp("set, status or remove.", valueName: "action"))
    var action: String

    @Flag(name: .customLong("stdin"), help: "With set: read the code from the first line of standard input instead of asking.")
    var stdin = false

    @Flag(name: .customLong("json"), help: "Print one JSON object to stdout.")
    var json = false

    @OptionGroup
    var deviceOption: ReadDeviceOption

    func validate() throws {
        let parsed = try parsedAction()
        if stdin, parsed != .set { throw ValidationError("--stdin goes with set, not \(parsed.rawValue).") }
    }

    func parsedAction() throws -> Action {
        guard let parsed = Action(rawValue: action.trimmingCharacters(in: .whitespaces).lowercased()) else {
            throw ValidationError("Unknown action '\(action)'. Use set, status or remove.")
        }
        return parsed
    }

    func run() async throws {
        let parsed = try parsedAction()
        if parsed == .set { try CLIError.requireManaged(.allowUnlockCodes, outcome: "Nothing was saved.") }
        let device = try Self.deviceKey(deviceOption.id)
        let console = Console.current
        let name = try await console.progress("Looking for the device") {
            let readsLabel = try await Self.gatePhone(device, rawID: deviceOption.id, action: parsed)
            return readsLabel ? DeviceName.display(device, label: await AndroidPhoneLabel.label(serial: device, host: .cli())) : device
        }
        let store = KeychainUnlockCodeStore()
        let report: Report
        if parsed == .set, stdin {
            let code = try await Self.confirmedStandardInput(name: name, device: device)
            report = try Self.result(.set, device: device, name: name, json: json, store: store, ledger: UnlockAttemptLedger()) { code }
        } else if parsed == .set {
            try PersonPresence.requireTerminal(instead: "Ask the user to run `\(Self.setCommand(device))` in their own terminal.", ask: PersonAsk.runInTerminal(Self.setCommand(device)))
            report = try TerminalPrompt.run(cancelled: PromptScreen.cancelledNothingSaved) { prompt in
                try Self.result(.set, device: device, name: name, json: json, store: store, ledger: UnlockAttemptLedger()) {
                    try Self.ask(prompt, name: name)
                }
            }
        } else {
            report = try Self.result(parsed, device: device, name: name, json: json, store: store, ledger: UnlockAttemptLedger()) {
                throw CLIError(errorDescription: "Only set reads a code.", reason: .usage)
            }
        }
        if parsed == .set { CommandScope.current.audit.mark(.unlockCodeSaved, platform: .android, key: device) }
        let notices = report.person.notices.map(\.forPersonOnly)
        DevicePersonView.emit(report.text, json: json, person: report.person.blocks, notices: notices, console: console)
    }

    static func setCommand(_ device: String) -> String {
        "offsider unlock-code set --device \(VerifyOutput.shellWord(device))"
    }

    /// `op read ... | unlock-code set --stdin`: the code comes from the pipe, and a person confirms on `/dev/tty` and with Touch ID or the password.
    static func confirmedStandardInput(name: String, device: String) async throws -> UnlockCode {
        try PersonPresence.requireControllingTerminal(instead: "Ask the user to run `\(setCommand(device))` in their own terminal.", ask: PersonAsk.runInTerminal(setCommand(device)))
        let code = try readFromStandardInput()
        try TerminalPrompt.run(cancelled: PromptScreen.cancelledNothingSaved, instead: "Run unlock-code set in your own terminal.") { prompt in
            guard try prompt.choose(Self.pipedTitle(name: name), options: Self.pipedOptions) == 0 else { throw PromptCancelled() }
        }
        try await PersonPresence.confirm(reason: "save the unlock code for \(name)")
        return code
    }

    static func pipedTitle(name: String) -> String {
        "Save the code for \(name)?"
    }

    static let pipedOptions = ["🔐  Save it", "❌  Cancel"]

    /// `set` on a listed phone needs the allow-list's consent before its label is read; `status` and `remove` stay open and skip the label (false) unless the phone is allowed.
    @MainActor
    static func gatePhone(
        _ device: String, rawID: String, action: Action, gate: DevicePolicyGate = .current, scope: CommandScope = .current,
        isListedPhone: (String) async -> Bool = { await AndroidPhoneListing.isListedPhone(serial: $0, host: .cli()) }
    ) async throws -> Bool {
        guard await isListedPhone(device) else { return true }
        if action == .set {
            _ = try DeviceRouter.requireAllowed(platform: .android, key: device, rawID: rawID, gate: gate, scope: scope)
            return true
        }
        guard case .allowed(let allowance) = gate.decision(platform: .android, key: device) else { return false }
        scope.noteAllowed(allowance, policy: gate.policy())
        return true
    }

    /// A phone serial or an AVD name; emulator serials change between launches, so they are refused.
    static func deviceKey(_ raw: String) throws -> String {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch DeviceIDClassifier.classify(id) {
        case .androidName(let name):
            return name
        case .androidSerial:
            throw CLIError(errorDescription: "Save an emulator's code under its AVD name from `offsider devices`: \(id) changes from launch to launch.", reason: .usage, hint: "offsider devices")
        case .androidNetworkSerial(let serial):
            throw AndroidError.networkDevice(serial)
        case .iosSimulator:
            throw CLIError(errorDescription: "unlock-code is Android only: iOS simulators have no lock screen code.", reason: .notSupported)
        case .iosDevice:
            throw CLIError(errorDescription: "unlock-code is Android only: Offsider never stores or types an iPhone or iPad passcode. Unlock it by hand.", reason: .notSupported)
        case .empty, .unrecognised:
            throw CLIError(errorDescription: "\(id.isEmpty ? "Device ID cannot be empty" : "\(id) is not a phone serial or AVD name"). Run `offsider devices` to find device IDs.", reason: .invalidDeviceID, hint: "offsider devices")
        }
    }

    /// The agent's text or JSON, and a person's page.
    struct Report {
        let text: String
        let person: Page
    }

    /// `device` is the Keychain key and goes in JSON; `name` is for people.
    static func perform(_ action: Action, device: String, name: String? = nil, json: Bool, store: any UnlockCodeStoring, ledger: UnlockAttemptLedger, readCode: () throws -> UnlockCode) throws -> String {
        try result(action, device: device, name: name, json: json, store: store, ledger: ledger, readCode: readCode).text
    }

    static func result(_ action: Action, device: String, name: String? = nil, json: Bool, store: any UnlockCodeStoring, ledger: UnlockAttemptLedger, readCode: () throws -> UnlockCode) throws -> Report {
        let name = name ?? device
        switch action {
        case .set:
            try store.save(try readCode(), for: device)
            ledger.clear(device)
            let text = json
                ? report("set", device: device, saved: true, lastAttempt: nil)
                : "Saved the unlock code for \(name) in the login Keychain. `offsider wake --unlock --device \(device)` types it when the lock screen asks."
            return Report(text: text, person: UnlockCodeScreen.saved(name: name, device: device))
        case .status:
            let saved = try store.hasCode(for: device)
            let last = ledger.lastAttempt(device)
            let person = UnlockCodeScreen.status(name: name, device: device, saved: saved, lastAttempt: last)
            if json { return Report(text: report("status", device: device, saved: saved, lastAttempt: last), person: person) }
            guard saved else { return Report(text: "\(name): no unlock code saved", person: person) }
            return Report(text: last?.message(name: name, device: device) ?? "\(name): unlock code saved", person: person)
        case .remove:
            let removed = try store.remove(for: device)
            ledger.clear(device)
            let text = json
                ? report("remove", device: device, saved: false, lastAttempt: nil)
                : removed ? "Removed the unlock code for \(name)" : "No unlock code was saved for \(name)"
            return Report(text: text, person: UnlockCodeScreen.removed(name: name, removed: removed))
        }
    }

    static func report(_ action: String, device: String, saved: Bool, lastAttempt: UnlockAttemptRecord?) -> String {
        DeviceStateReport.unlockCode(action, device: device, saved: saved, lastAttempt: lastAttempt)
    }

    static let formatMessage = "A code is 4 to 64 printable ASCII characters (a PIN is 4 to 16 digits)."

    static func readFromStandardInput() throws -> UnlockCode {
        guard let line = readLine(strippingNewline: true), let code = UnlockCode(line) else {
            throw CLIError(errorDescription: "The first line of standard input must be the code. \(formatMessage)", reason: .usage)
        }
        return code
    }

    /// Asks twice on the terminal, showing a dot for each character.
    static func ask(_ prompt: TerminalPrompt, name: String) throws -> UnlockCode {
        prompt.lines(UnlockCodeScreen.header(name: name, width: prompt.width, style: prompt.style))
        let labels = PromptScreen.labels([UnlockCodeScreen.codeLabel, UnlockCodeScreen.againLabel])
        let text = try prompt.askSecret(labels[0], again: labels[1], check: UnlockCodeScreen.codeProblem)
        guard let code = UnlockCode(text) else { throw CLIError(errorDescription: "\(formatMessage) Nothing was saved.", reason: .usage) }
        return code
    }
}
