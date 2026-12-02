import Foundation

/// What `wait --json` and `assert --json` print: one compact object.
public struct WaitReport: Equatable, Sendable {
    public let outcome: WaitOutcome

    public init(_ outcome: WaitOutcome) {
        self.outcome = outcome
    }

    /// `{"met":true,"elapsedMs":1200,"reason":"on screen","match":{...},"matched":null,"nearest":[],"leaveOut":null,"sparse":false,"maskUnprovable":false}`; `nearest` lists near misses after a not-found timeout, `sparse` marks a `--settled` pass on a nearly empty tree, and `maskUnprovable` a `--gone` a mask left unproved.
    public func jsonLine() -> String {
        UntrustedPaths.marked(.object([
            ("met", .bool(outcome.met)),
            ("elapsedMs", .integer(Int((outcome.elapsed * 1000).rounded()))),
            ("reason", .string(outcome.reason)),
            ("match", .optional(outcome.match) { .object($0.jsonFields) }),
            ("matched", .optional(outcome.matched) { .object([("by", .string($0.by)), ("text", .string($0.text))]) }),
            ("nearest", Self.nearest(outcome)),
            ("leaveOut", .optional(outcome.movingPart) { .string($0.flag) }),
            ("sparse", .bool(outcome.sparse)),
            ("maskUnprovable", .bool(outcome.maskUnprovable)),
        ]), Self.untrustedPaths).rendered(compact: true)
    }

    /// The matched element's text, the near misses' and the moving element's id in `leaveOut`.
    static let untrustedPaths = UntrustedPaths.under("match", UntrustedPaths.nodeFields) + UntrustedPaths.under("nearest[]", UntrustedPaths.candidateFields) + ["leaveOut"]

    static func nearest(_ outcome: WaitOutcome) -> OrderedJSON {
        .array((outcome.nearMiss?.candidates ?? []).map(\.jsonValue))
    }
}
