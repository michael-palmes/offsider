import Foundation
import OffsiderCore

// MARK: - Error Types
protocol UserFacingError: Error, CustomStringConvertible {
    var userFacingDescription: String { get }
}

extension UserFacingError {
    var description: String {
        userFacingDescription
    }
}

/// A simulator's accessibility service did not answer, twice; just after a boot that clears by itself, so anything that polls counts it as not yet met.
struct AccessibilityStartupFailure: LocalizedError, UserFacingError, TransientFailure, OffsiderFailure {
    let simulatorUDID: String

    var isTransient: Bool { true }
    var reason: FailureReason { .treeReadFailed }
    var hint: String? { "offsider doctor --device \(simulatorUDID)" }
    var userFacingDescription: String { "The simulator's accessibility service did not answer, twice, so its screen could not be read. Run this again; if it keeps failing, shut the simulator down and boot it." }
    var failureMessage: String { userFacingDescription }
    var errorDescription: String? { userFacingDescription }
}

struct CLIError: LocalizedError, UserFacingError, OffsiderFailure {
    let userFacingDescription: String
    let reason: FailureReason
    let hint: String?
    let candidates: [FailureCandidate]
    let coveredBy: CoverReport?
    let users: [FailureUser]
    let ask: String?
    /// False for a refusal no person can act on yet, such as a dry run's: it keeps its `ask` but stays out of the run's person steps.
    var queuesPersonStep = true

    init(
        errorDescription: String,
        reason: FailureReason = .commandFailed,
        hint: String? = nil,
        candidates: [FailureCandidate] = [],
        coveredBy: CoverReport? = nil,
        users: [FailureUser] = [],
        ask: String? = nil,
        asksPerson: Bool = true
    ) {
        userFacingDescription = errorDescription
        self.reason = reason
        self.hint = hint
        self.candidates = candidates
        self.coveredBy = coveredBy
        self.users = users
        self.ask = asksPerson ? ask ?? reason.personAsk ?? (reason == .personRequired ? PersonPresence.terminalAsk() : nil) : nil
    }

    static func deviceNotFound(id: String) -> CLIError {
        CLIError(
            errorDescription: "No device with ID \(id) was found. Run `offsider devices` to see available devices.",
            reason: .deviceNotFound,
            hint: "offsider devices"
        )
    }

    static func deviceNotBooted(id: String, state: String) -> CLIError {
        CLIError(
            errorDescription: "Simulator \(id) is not booted (\(state)).",
            reason: .deviceNotBooted,
            hint: "offsider boot \(id)"
        )
    }

    static func xcodeMissing(_ message: String) -> CLIError {
        CLIError(errorDescription: message, reason: .xcodeMissing, hint: XcodeSuggestion.current.select)
    }

    static func xcodeUnusable(_ message: String) -> CLIError {
        CLIError(errorDescription: message, reason: .xcodeUnusable, hint: XcodeSuggestion.current.select)
    }

    static func notSupported(_ message: String) -> CLIError {
        CLIError(errorDescription: message, reason: .notSupported)
    }

    /// `command` cannot work on a physical iPhone or iPad; `alternative` says what to do instead.
    static func notOnPhone(command: String, device: String, alternative: String) -> CLIError {
        CLIError(
            errorDescription: "\(command) does not work on a physical iPhone or iPad, and \(device) is one. \(alternative)",
            reason: .notSupported
        )
    }

    /// Throws `notOnPhone` when `rawID` names a physical iPhone or iPad, before any device work.
    static func refuseOnPhone(_ rawID: String, command: String, alternative: String) throws {
        if case .iosDevice(let udid) = DeviceIDClassifier.classify(rawID) {
            throw notOnPhone(command: command, device: udid, alternative: alternative)
        }
    }

    /// A step only a person at the Mac may take: no terminal, or Touch ID or the password failed, was cancelled or is unavailable. `ask` is what the agent hands them.
    static func personRequired(_ message: String, hint: String? = nil, ask: String) -> CLIError {
        CLIError(errorDescription: message, reason: .personRequired, hint: hint, ask: ask)
    }

    /// A ceiling the organisation forced, as a `ManagedRefusalText` clause; `outcome` says what did not happen.
    static func managedPolicy(_ clause: String, outcome: String) -> CLIError {
        CLIError(errorDescription: "\(ManagedRefusalText.sentence(clause)) \(outcome) Ask the administrator of this Mac.", reason: .managedPolicy)
    }

    /// Throws `managed_policy` when the organisation forces `item` to its strict value; reads that one key.
    static func requireManaged(_ item: ManagedCeilings.Switch, outcome: String) throws {
        if let why = ManagedGate.refusal(item) { throw managedPolicy(why, outcome: outcome) }
    }

    /// A physical device the allow-list or managed policy refuses; only a person (or an administrator) can change that.
    static func deviceNotAllowed(name: String?, key: String, refusal: DeviceRefusal, audience: ErrorAudience = .current) -> CLIError {
        let device = name.map { "\($0) (\(key))" } ?? key
        // A person gets the short form and its menus; an agent hands over the whole line.
        let command = audience == .person ? "offsider devices add" : "offsider devices add --device \(key)"
        if refusal.isManaged {
            var update = "Ask"
            if case .managedUnknownKey = refusal { update = "Update Offsider (`\(NewerDeviceEntry.updateCommand)`), or ask" }
            return CLIError(
                errorDescription: "\(ManagedRefusalText.sentence(refusal.explanation)) Nothing was sent to \(device). \(update) the administrator of this Mac.",
                reason: .deviceNotAllowed
            )
        }
        if case .sealUnreadable(let detail) = refusal {
            let block = KeychainAccess.block(describedBy: detail)
            return CLIError(
                errorDescription: "\(device) is a physical device and \(refusal.explanation), so nothing was sent to it. The allowance itself need not change: run this again once the Keychain can be read.",
                reason: KeychainAccess.reason(block),
                ask: KeychainAccess.ask(block)
            )
        }
        if case .newerEntry = refusal {
            let update = NewerDeviceEntry.updateCommand
            let step = audience.personStep(update)
            return CLIError(
                errorDescription: "\(device) is a physical device and \(refusal.explanation), so nothing was sent to it. \(step.isEmpty ? "Update Offsider: \(update)." : String(step.dropFirst()))",
                reason: .deviceNotAllowed,
                hint: update
            )
        }
        let again = refusal == .notAllowed ? "" : " again"
        let step = audience.personStep(command, agentTail: "\(again); an agent cannot allow a device")
        return CLIError(
            errorDescription: "\(device) is a physical device and \(refusal.explanation), so nothing was sent to it.\(step)",
            reason: .deviceNotAllowed,
            hint: command
        )
    }

    static func internalError(_ message: String) -> CLIError {
        CLIError(errorDescription: message, reason: .internalError)
    }

    var failureMessage: String { userFacingDescription }
    var errorDescription: String? { userFacingDescription }
}

extension ProcessCaptureTimeoutError: UserFacingError {}
