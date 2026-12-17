import Foundation

/// `batch --compact`: one line for a batch that passed, or the one step that stopped it, and nothing about the steps that passed.
public struct BatchCompactReport: Sendable {
    public let steps: Int
    /// Checked selector taps whose screen did not change; nil when no tap was checked.
    public let unchanged: [Int]?
    /// The last file a screenshot step saved.
    public let path: String?

    public init(steps: Int, records: [BatchStepRecord]) {
        self.steps = steps
        let checked = records.filter { $0.changed != nil }
        unchanged = checked.isEmpty ? nil : checked.filter { $0.changed == false }.map(\.step)
        path = records.reversed().lazy.compactMap { record -> String? in
            guard case .screenshot(let report) = record.detail else { return nil }
            return report.path
        }.first
    }

    /// `ok 6 steps, changed, saved shot.png`.
    public var line: String {
        var parts = ["ok \(steps) step\(steps == 1 ? "" : "s")"]
        if let unchanged {
            parts.append(unchanged.isEmpty ? "changed" : "nothing changed after step\(unchanged.count == 1 ? "" : "s") \(unchanged.map(String.init).joined(separator: ", "))")
        }
        if let path { parts.append("saved " + TerminalText.line(path, cap: TerminalText.maxErrorCharacters, keepsTab: false)) }
        return parts.joined(separator: ", ")
    }

    /// `{"ok":true,"steps":6,"changed":true,"path":"shot.png"}`; `unchanged` names the taps that changed nothing.
    public var jsonLine: String {
        var members: [(String, OrderedJSON)] = [("ok", .bool(true)), ("steps", .integer(steps))]
        if let unchanged {
            members.append(("changed", .bool(unchanged.isEmpty)))
            if !unchanged.isEmpty { members.append(("unchanged", .array(unchanged.map(OrderedJSON.integer)))) }
        }
        if let path { members.append(("path", .string(path))) }
        return OrderedJSON.object(members).rendered(compact: true)
    }

    /// The step that stopped the batch: its number, why, what to try, the failure screenshot, and whether any input went.
    public struct Failure: Sendable {
        public let step: Int
        public let steps: Int
        public let error: ErrorPayload
        public let dispatched: DispatchState

        public init(step: Int, steps: Int, error: ErrorPayload, dispatched: DispatchState) {
            self.step = step
            self.steps = steps
            self.error = error
            self.dispatched = dispatched
        }

        /// What an agent reads on stderr after `Error: `; the hint and ask follow as `Try:` and `Ask:` lines.
        public var message: String {
            var lines = ["step \(step) of \(steps) failed (\(error.reason.rawValue)): \(error.message)"]
            lines.append("Dispatched: \(dispatched.rawValue)" + (dispatched == .no ? "" : " (input may have reached the device; check before resending)"))
            if let screenshot = error.screenshot { lines.append("Screenshot: " + screenshot) }
            return lines.joined(separator: "\n")
        }

        /// `{"ok":false,"steps":6,"step":3,"exitCode":2,"dispatched":"yes","error":{"reason":...,"message":...,"hint":...}}`.
        public var jsonLine: String {
            var error: [(String, OrderedJSON)] = [("reason", .string(self.error.reason.rawValue)), ("message", .string(self.error.message))]
            if let hint = self.error.hint { error.append(("hint", .string(hint))) }
            if let ask = self.error.ask { error.append(("ask", .string(ask))) }
            if let screenshot = self.error.screenshot { error.append(("screenshot", .string(screenshot))) }
            let document = OrderedJSON.object([
                ("ok", .bool(false)),
                ("steps", .integer(steps)),
                ("step", .integer(step)),
                ("exitCode", .integer(Int(self.error.exitCode.rawValue))),
                ("dispatched", .string(dispatched.rawValue)),
                ("error", .object(error)),
            ])
            return UntrustedPaths.marked(document, UntrustedPaths.under("error", UntrustedPaths.errorFields)).rendered(compact: true)
        }
    }
}
