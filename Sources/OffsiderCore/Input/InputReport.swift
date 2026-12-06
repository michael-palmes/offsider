import Foundation

/// One `--json` line for an input command run without `--verify`: whether the input was sent, never whether it took effect.
public struct InputReport: Equatable, Sendable {
    public static let schemaVersion = 1

    public let command: String
    /// The caller's own words for what the input went to, such as `id=save` or `(120, 640)`; never typed text.
    public let target: String
    public let dispatched: DispatchState
    /// Where a tap landed, or on a failure aimed, in points.
    public var point: UIPoint?
    /// The percentage a slider reached.
    public var percent: Double?
    /// The slider's value as its accessibility element reads it.
    public var value: String?
    /// How long a swipe or drag rested at its end before lifting, with `--screenshot-at`.
    public var holdMs: Int?
    /// What `--screenshot-at` captured, in order.
    public var screenshots: [HeldScreenshot]
    /// True for `tap --dry-run`, which found and judged the target and sent nothing.
    public var dryRun: Bool
    /// The guard rule a dry run's tap would meet; a dry run always prints `guard`, null when the target is free.
    public var guardHit: GuardVerdict?
    /// The ways `keyboard hide` tried, in order, and the one that closed the keyboard.
    public var tried: [String]
    public var worked: String?
    /// From the command's start to the report, in seconds.
    public let elapsed: TimeInterval
    public let error: ErrorPayload?

    public init(
        command: String, target: String, dispatched: DispatchState,
        point: UIPoint? = nil, percent: Double? = nil, value: String? = nil,
        holdMs: Int? = nil, screenshots: [HeldScreenshot] = [], dryRun: Bool = false, guardHit: GuardVerdict? = nil,
        tried: [String] = [], worked: String? = nil,
        elapsed: TimeInterval = 0, error: ErrorPayload? = nil
    ) {
        self.dryRun = dryRun
        self.guardHit = guardHit
        self.tried = tried
        self.worked = worked
        self.command = command
        self.target = target
        self.dispatched = dispatched
        self.point = point
        self.percent = percent
        self.value = value
        self.holdMs = holdMs
        self.screenshots = screenshots
        self.elapsed = elapsed
        self.error = error
    }

    public var ok: Bool { error == nil }
    public var exitCode: OffsiderExitCode { error?.exitCode ?? .success }

    /// The slider's value and the error's text.
    static let untrustedPaths = ["value"] + UntrustedPaths.under("error", UntrustedPaths.errorFields)

    public func jsonLine() -> String {
        var members: [(String, OrderedJSON)] = [
            ("version", .integer(Self.schemaVersion)),
            ("ok", .bool(ok)),
            ("command", .string(command)),
            ("target", .string(target)),
            ("dispatched", .string(dispatched.rawValue)),
        ]
        if let point {
            members.append(("point", .object([("x", .number(Self.rounded(point.x))), ("y", .number(Self.rounded(point.y)))])))
        }
        if let percent { members.append(("percent", .number(Self.rounded(percent)))) }
        if let value { members.append(("value", .string(value))) }
        if !tried.isEmpty { members.append(("tried", .array(tried.map { .string($0) }))) }
        if let worked { members.append(("worked", .string(worked))) }
        if let holdMs { members.append(("holdMs", .integer(holdMs))) }
        if dryRun {
            members.append(("dryRun", .bool(true)))
            members.append(("guard", guardHit.map(\.jsonValue) ?? .null))
        }
        if !screenshots.isEmpty { members.append(("screenshots", .array(screenshots.map(\.jsonValue)))) }
        members += [
            ("elapsedMs", .integer(VerifyPhases.milliseconds(elapsed))),
            ("exitCode", .integer(Int(exitCode.rawValue))),
            ("error", error.map(\.jsonValue) ?? .null),
        ]
        return UntrustedPaths.marked(.object(members), Self.untrustedPaths).rendered(compact: true)
    }

    /// To 0.01, the precision of describe-ui frames.
    private static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}

/// The guard rule an input would meet: `never` refuses it, `ask` waits for a person at the Mac.
public struct GuardVerdict: Equatable, Sendable {
    public let rule: String
    public let action: GuardAction
    public let app: String

    public init(rule: String, action: GuardAction, app: String) {
        self.rule = rule
        self.action = action
        self.app = app
    }

    var jsonValue: OrderedJSON {
        .object([("rule", .string(rule)), ("action", .string(action.rawValue)), ("app", .string(app))])
    }
}

/// A screenshot taken while a gesture's finger rested at its end, timed in milliseconds from when it came to rest.
public struct HeldScreenshot: Equatable, Sendable {
    /// The `--screenshot-at` it answers.
    public let atMs: Int
    public let startMs: Int
    public let endMs: Int
    public let report: ScreenshotReport

    public init(atMs: Int, startMs: Int, endMs: Int, report: ScreenshotReport) {
        self.atMs = atMs
        self.startMs = startMs
        self.endMs = endMs
        self.report = report
    }

    var jsonValue: OrderedJSON {
        .object([("atMs", .integer(atMs)), ("startMs", .integer(startMs)), ("endMs", .integer(endMs))] + report.jsonMembers)
    }
}
