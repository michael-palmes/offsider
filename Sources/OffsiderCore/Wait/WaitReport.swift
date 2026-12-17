import Foundation

/// What `wait --json` and `assert --json` print: one compact object.
public struct WaitReport: Equatable, Sendable {
    public let outcome: WaitOutcome
    /// The line a failure prints, for the `error` object's message; nil uses the outcome's reason.
    public let failure: String?
    /// Where `--screenshot-on-fail` saved its masked capture.
    public let screenshot: String?

    public init(_ outcome: WaitOutcome, failure: String? = nil, screenshot: String? = nil) {
        self.outcome = outcome
        self.failure = failure
        self.screenshot = screenshot
    }

    public var ok: Bool { outcome.met && !outcome.maskUnprovable }

    /// `condition_not_met` (exit 5) when the wait timed out, `mask_unprovable` when a mask left a `--gone` unproved; nil when it passed.
    public var error: ErrorPayload? {
        guard !ok else { return nil }
        let reason: FailureReason = outcome.maskUnprovable ? .maskUnprovable : .conditionNotMet
        var payload = ErrorPayload(reason: reason, message: failure ?? outcome.reason, hint: outcome.nearMiss?.summary)
        payload.screenshot = screenshot
        return payload
    }

    /// `{"ok":true,"met":true,"elapsedMs":1200,"reason":"on screen","error":null,"match":{...},"matched":null,"nearest":[],"leaveOut":null,"sparse":false,"maskUnprovable":false}`; `nearest` lists near misses after a not-found timeout, `sparse` marks a `--settled` pass on a nearly empty tree, and `maskUnprovable` a `--gone` a mask left unproved.
    public func jsonLine() -> String {
        UntrustedPaths.marked(.object([
            ("ok", .bool(ok)),
            ("met", .bool(outcome.met)),
            ("elapsedMs", .integer(Int((outcome.elapsed * 1000).rounded()))),
            ("reason", .string(outcome.reason)),
            ("error", error.map(\.jsonValue) ?? .null),
            ("match", .optional(outcome.match) { .object($0.jsonFields) }),
            ("matched", .optional(outcome.matched) { .object([("by", .string($0.by)), ("text", .string($0.text))]) }),
            ("nearest", Self.nearest(outcome)),
            ("leaveOut", .optional(outcome.movingPart) { .string($0.flag) }),
            ("sparse", .bool(outcome.sparse)),
            ("maskUnprovable", .bool(outcome.maskUnprovable)),
        ]), Self.untrustedPaths).rendered(compact: true)
    }

    /// The matched element's text, the near misses', the moving element's id in `leaveOut` and the error's text.
    static let untrustedPaths = outcomePaths + UntrustedPaths.under("error", UntrustedPaths.waitErrorFields)
    /// The outcome's own text, which a batch step shares beside its own error.
    static let outcomePaths = UntrustedPaths.under("match", UntrustedPaths.nodeFields) + UntrustedPaths.under("nearest[]", UntrustedPaths.candidateFields) + ["leaveOut"]

    static func nearest(_ outcome: WaitOutcome) -> OrderedJSON {
        .array((outcome.nearMiss?.candidates ?? []).map(\.jsonValue))
    }
}
