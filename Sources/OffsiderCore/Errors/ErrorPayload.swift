import Foundation

/// The JSON `error` object: `reason`, `message`, `hint`, `dispatched`, `candidates`, then `deviceCode`, `ask`, `coveredBy` and `users` when present.
public struct ErrorPayload: Equatable, Sendable {
    public static let maxCandidates = 5
    public static let maxUsers = 20

    public let reason: FailureReason
    public let message: String
    public let hint: String?
    /// The request to pass on when only the user's hands can clear this failure.
    public let ask: String?
    /// Nil for commands that send no input.
    public let dispatched: DispatchState?
    public let candidates: [FailureCandidate]
    /// What a refused tap would have landed on; only `target_covered` carries it.
    public let coveredBy: CoverReport?
    /// Saved logins a `--where` could have meant; only `user_not_found` and `user_ambiguous` carry them.
    public let users: [FailureUser]
    /// The device's own code, such as Android's `INSTALL_FAILED_VERSION_DOWNGRADE`.
    public let deviceCode: String?
    /// The masked capture `--screenshot-on-fail` saved when the command failed.
    public var screenshot: String?

    public init(
        reason: FailureReason,
        message: String,
        hint: String? = nil,
        dispatched: DispatchState? = nil,
        candidates: [FailureCandidate] = [],
        coveredBy: CoverReport? = nil,
        users: [FailureUser] = [],
        ask: String? = nil,
        deviceCode: String? = nil
    ) {
        self.reason = reason
        self.message = message
        self.hint = hint
        self.ask = ask
        self.dispatched = dispatched
        self.candidates = Array(candidates.prefix(Self.maxCandidates))
        self.coveredBy = coveredBy
        self.users = Array(users.prefix(Self.maxUsers))
        self.deviceCode = deviceCode
    }

    public init(_ failure: any OffsiderFailure, dispatched: DispatchState? = nil) {
        self.init(
            reason: failure.reason, message: failure.failureMessage, hint: failure.hint, dispatched: dispatched,
            candidates: failure.candidates, coveredBy: failure.coveredBy, users: failure.users, ask: failure.ask, deviceCode: failure.deviceCode
        )
    }

    public var exitCode: OffsiderExitCode { reason.exitCode }

    /// The same payload with `scrub` applied to the message, hint and ask.
    public func scrubbed(_ scrub: (String) -> String) -> ErrorPayload {
        var payload = ErrorPayload(reason: reason, message: scrub(message), hint: hint.map(scrub), dispatched: dispatched, candidates: candidates, coveredBy: coveredBy, users: users, ask: ask.map(scrub), deviceCode: deviceCode)
        payload.screenshot = screenshot
        return payload
    }

    /// The same payload with another hint and nothing else changed.
    public func replacingHint(_ hint: String?) -> ErrorPayload {
        var payload = ErrorPayload(reason: reason, message: message, hint: hint, dispatched: dispatched, candidates: candidates, coveredBy: coveredBy, users: users, ask: ask, deviceCode: deviceCode)
        payload.screenshot = screenshot
        return payload
    }

    /// The same payload with another ask and nothing else changed.
    public func replacingAsk(_ ask: String?) -> ErrorPayload {
        var payload = ErrorPayload(reason: reason, message: message, hint: hint, dispatched: dispatched, candidates: candidates, coveredBy: coveredBy, users: users, ask: ask, deviceCode: deviceCode)
        payload.screenshot = screenshot
        return payload
    }

    var jsonValue: OrderedJSON {
        var members: [(String, OrderedJSON)] = [
            ("reason", .string(reason.rawValue)),
            ("message", .string(message)),
            ("hint", .optional(hint, OrderedJSON.string)),
            ("dispatched", .optional(dispatched?.rawValue, OrderedJSON.string)),
            ("candidates", .array(candidates.map(\.jsonValue))),
        ]
        if let deviceCode {
            members.append(("deviceCode", .string(deviceCode)))
        }
        if let ask {
            members.append(("ask", .string(ask)))
        }
        if let coveredBy {
            members.append(("coveredBy", coveredBy.jsonValue))
        }
        if !users.isEmpty {
            members.append(("users", .array(users.map(\.jsonValue))))
        }
        if let screenshot {
            members.append(("screenshot", .string(screenshot)))
        }
        return .object(members)
    }

    public func jsonLine() -> String {
        jsonValue.rendered(compact: true)
    }

    /// The paths, under `prefix`, whose text came from a device, an app or a saved note.
    public func untrustedPaths(under prefix: String = "error") -> [String] {
        UntrustedPaths.present(UntrustedPaths.under(prefix, UntrustedPaths.errorFields), in: .object([(prefix, jsonValue)]))
    }
}

/// What a `--json` command prints on stdout when it fails without a report of its own.
public struct ErrorEnvelope: Equatable, Sendable {
    public static let schemaVersion = 1

    public let command: String?
    public let error: ErrorPayload

    public init(command: String?, error: ErrorPayload) {
        self.command = command
        self.error = error
    }

    public var exitCode: OffsiderExitCode { error.exitCode }

    public func jsonLine() -> String {
        OrderedJSON.object([
            ("version", .integer(Self.schemaVersion)),
            ("ok", .bool(false)),
            ("command", .optional(command, OrderedJSON.string)),
            ("exitCode", .integer(Int(exitCode.rawValue))),
            ("error", error.jsonValue),
        ]).rendered(compact: true)
    }
}
