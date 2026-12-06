import Foundation

public enum ChangeKind: String, Codable, Sendable {
    case accessibilityTree = "accessibility-tree"
    case screenshot
    /// `button home`: the launcher, or on a simulator SpringBoard, came to the front.
    case activity
    /// The `--verify-id` element came on screen.
    case element
    /// An Android toast from the app in scope was raised after the input.
    case toast
    case none
}

public struct VerifyReport: Equatable, Sendable {
    public static let schemaVersion = 2

    public let version: Int
    public let command: String
    public let target: String
    public let dispatched: DispatchState
    public let verified: Bool
    public let attempts: Int
    public let change: ChangeKind
    public let changes: [VerifyChange]
    public let changesTruncated: Int
    public let ignored: [VerifyIgnored]
    public let note: VerifyNote?
    /// `type` only: whether the field holds the text sent.
    public let textCheck: TextCheck?
    public let style: TapDeliveryStyle?
    /// From the command's start to the report, in seconds.
    public let elapsed: TimeInterval
    public let phases: VerifyPhases
    public let error: ErrorPayload?

    public init(
        command: String,
        target: String,
        dispatched: DispatchState,
        verified: Bool,
        attempts: Int,
        change: ChangeKind,
        changes: [VerifyChange] = [],
        changesTruncated: Int = 0,
        ignored: [VerifyIgnored] = [],
        note: VerifyNote? = nil,
        textCheck: TextCheck? = nil,
        style: TapDeliveryStyle? = nil,
        elapsed: TimeInterval = 0,
        phases: VerifyPhases = VerifyPhases(),
        error: ErrorPayload? = nil
    ) {
        self.version = Self.schemaVersion
        self.command = command
        self.target = target
        self.dispatched = dispatched
        self.verified = verified
        self.attempts = attempts
        self.change = change
        self.changes = changes
        self.changesTruncated = changesTruncated
        self.ignored = ignored
        self.note = note
        self.textCheck = textCheck
        self.style = style
        self.elapsed = elapsed
        self.phases = phases
        self.error = error
    }

    public var ok: Bool { verified && error == nil }

    public var exitCode: OffsiderExitCode {
        if let error { return error.exitCode }
        if verified { return .success }
        return dispatched == .yes ? .unverified : .failure
    }

    /// The changed and ignored elements' names and text, and the error's.
    static let untrustedPaths = UntrustedPaths.under("changes[]", ["node", "old", "new"]) + ["ignored[].node"]
        + UntrustedPaths.under("error", UntrustedPaths.errorFields)

    /// Keys in order, on one line: version, ok, command, target, dispatched, verified, attempts, change, changes, changesTruncated, ignored, note, textCheck, style, elapsedMs, phasesMs, exitCode, error, then `untrusted` when any applies.
    public func jsonData() throws -> Data {
        let members: [(String, OrderedJSON)] = [
            ("version", .integer(version)),
            ("ok", .bool(ok)),
            ("command", .string(command)),
            ("target", .string(target)),
            ("dispatched", .string(dispatched.rawValue)),
            ("verified", .bool(verified)),
            ("attempts", .integer(attempts)),
            ("change", .string(change.rawValue)),
            ("changes", .array(changes.map(\.jsonValue))),
            ("changesTruncated", .integer(changesTruncated)),
            ("ignored", .array(ignored.map(\.jsonValue))),
            ("note", .optional(note?.rawValue, OrderedJSON.string)),
            ("textCheck", .optional(textCheck?.rawValue, OrderedJSON.string)),
            ("style", .optional(style?.rawValue, OrderedJSON.string)),
            ("elapsedMs", .integer(VerifyPhases.milliseconds(elapsed))),
            ("phasesMs", phases.jsonValue),
            ("exitCode", .integer(Int(exitCode.rawValue))),
            ("error", error.map(\.jsonValue) ?? .null),
        ]
        return Data(UntrustedPaths.marked(.object(members), Self.untrustedPaths).rendered(compact: true).utf8)
    }
}
