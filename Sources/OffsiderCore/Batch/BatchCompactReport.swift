import Foundation

/// `batch --compact`: one line for a batch that passed, or the one step that stopped it, and nothing about the steps that passed.
public struct BatchCompactReport: Sendable {
    public let steps: Int
    /// Checked selector taps whose screen did not change; nil when no tap was checked.
    public let unchanged: [Int]?
    /// The last file a screenshot step saved.
    public let saved: Saved?

    /// A capture the output names, and whether it is in the private `captures/` folder, which deletes files over a day old.
    public struct Saved: Equatable, Sendable {
        public let path: String
        public let keptOneDay: Bool

        public init(path: String, keptOneDay: Bool) {
            self.path = path
            self.keptOneDay = keptOneDay
        }

        /// The last capture `records` saved; with `unnamed`, the last no `--output` named.
        public static func last(in records: [BatchStepRecord], unnamed: Bool = false) -> Saved? {
            records.reversed().lazy.compactMap { record -> Saved? in
                guard case .screenshot(let report) = record.detail, let path = report.path, report.unnamed || !unnamed else { return nil }
                return Saved(path: path, keptOneDay: report.keptOneDay)
            }.first
        }

        /// `shot.png`, or `<path> (kept 1 day)`.
        var text: String {
            TerminalText.line(path, cap: TerminalText.maxErrorCharacters, keepsTab: false) + (keptOneDay ? " (kept 1 day)" : "")
        }

        static let keptMember: (String, OrderedJSON) = ("kept", .string("1 day"))
    }

    public init(steps: Int, records: [BatchStepRecord]) {
        self.steps = steps
        let checked = records.filter { $0.changed != nil }
        unchanged = checked.isEmpty ? nil : checked.filter { $0.changed == false }.map(\.step)
        saved = Saved.last(in: records)
    }

    /// `ok 6 steps, changed, saved shot.png`.
    public var line: String {
        var parts = ["ok \(steps) step\(steps == 1 ? "" : "s")"]
        if let unchanged {
            parts.append(unchanged.isEmpty ? "changed" : "nothing changed after step\(unchanged.count == 1 ? "" : "s") \(unchanged.map(String.init).joined(separator: ", "))")
        }
        if let saved { parts.append("saved " + saved.text) }
        return parts.joined(separator: ", ")
    }

    /// `{"ok":true,"steps":6,"changed":true,"path":"shot.png"}`; `unchanged` names the taps that changed nothing, and `kept` says how long a file in `captures/` lasts.
    public var jsonLine: String {
        var members: [(String, OrderedJSON)] = [("ok", .bool(true)), ("steps", .integer(steps))]
        if let unchanged {
            members.append(("changed", .bool(unchanged.isEmpty)))
            if !unchanged.isEmpty { members.append(("unchanged", .array(unchanged.map(OrderedJSON.integer)))) }
        }
        if let saved { members.append(("path", .string(saved.path))) }
        if saved?.keptOneDay == true { members.append(Saved.keptMember) }
        return OrderedJSON.object(members).rendered(compact: true)
    }

    /// The step that stopped the batch: its number, why, what to try, the failure screenshot, the last capture no `--output` named, and whether any input went.
    public struct Failure: Sendable {
        public let step: Int
        public let steps: Int
        public let error: ErrorPayload
        public let dispatched: DispatchState
        public let saved: Saved?
        /// Whether `error.screenshot` is in the private `captures/` folder.
        public let screenshotKeptOneDay: Bool

        public init(step: Int, steps: Int, error: ErrorPayload, dispatched: DispatchState, saved: Saved? = nil, screenshotKeptOneDay: Bool = false) {
            self.step = step
            self.steps = steps
            self.error = error
            self.dispatched = dispatched
            self.saved = saved
            self.screenshotKeptOneDay = screenshotKeptOneDay
        }

        /// What an agent reads on stderr after `Error: `; the hint and ask follow as `Try:` and `Ask:` lines.
        public var message: String {
            var lines = ["step \(step) of \(steps) failed (\(error.reason.rawValue)): \(error.message)"]
            lines.append("Dispatched: \(dispatched.rawValue)" + (dispatched == .no ? "" : " (input may have reached the device; check before resending)"))
            if let saved { lines.append("Saved: " + saved.text) }
            if let screenshot = error.screenshot { lines.append("Screenshot: " + Saved(path: screenshot, keptOneDay: screenshotKeptOneDay).text) }
            return lines.joined(separator: "\n")
        }

        /// `{"ok":false,"steps":6,"step":3,"exitCode":2,"dispatched":"yes","error":{"reason":...,"message":...,"hint":...}}`.
        public var jsonLine: String {
            var error: [(String, OrderedJSON)] = [("reason", .string(self.error.reason.rawValue)), ("message", .string(self.error.message))]
            if let hint = self.error.hint { error.append(("hint", .string(hint))) }
            if let ask = self.error.ask { error.append(("ask", .string(ask))) }
            if let screenshot = self.error.screenshot { error.append(("screenshot", .string(screenshot))) }
            var members: [(String, OrderedJSON)] = [
                ("ok", .bool(false)),
                ("steps", .integer(steps)),
                ("step", .integer(step)),
                ("exitCode", .integer(Int(self.error.exitCode.rawValue))),
                ("dispatched", .string(dispatched.rawValue)),
            ]
            if let saved { members.append(("path", .string(saved.path))) }
            if saved?.keptOneDay == true || (self.error.screenshot != nil && screenshotKeptOneDay) { members.append(Saved.keptMember) }
            members.append(("error", .object(error)))
            return UntrustedPaths.marked(.object(members), UntrustedPaths.under("error", UntrustedPaths.errorFields)).rendered(compact: true)
        }
    }
}
