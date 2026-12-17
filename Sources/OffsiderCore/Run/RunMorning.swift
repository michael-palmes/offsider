import Foundation

/// `run status --morning` for one run, from its manifest alone: person steps, drops, failures by reason and idle devices, never a typed value or a file name.
public struct RunMorning: Equatable, Sendable {
    public struct PersonStep: Equatable, Sendable {
        public let ask: String
        public let count: Int
        public let firstAt: Date
        public let lastAt: Date
    }

    public struct Drop: Equatable, Sendable {
        public let device: RunDevice
        public let leftAt: Date
        public let reason: String?
        /// Nil while the device has not come back.
        public let backAt: Date?
    }

    public struct Failures: Equatable, Sendable {
        public let reason: String
        public let count: Int
    }

    public let dir: String
    public let label: String?
    public let devices: [RunDevice]
    public let startedAt: Date
    /// Nil for a live run.
    public let endedAt: Date?
    public let endedBy: String?
    public let entries: Int
    public let personSteps: [PersonStep]
    public let drops: [Drop]
    public let failures: [Failures]
    /// Devices idle at least `idleThreshold`, or not used yet; empty for a run that has ended.
    public let idle: [RunDeviceActivity]
    /// The command that lists every entry; nil for a run that has ended, whose manifest is read in place.
    public let more: String?
    public let manifestTruncated: Bool
    /// Why the manifest was not read, as the folder is not this user's alone; nil when it was.
    public let unreadNote: String?

    /// Seconds without a capture or a command before a live run's device counts as idle.
    public static let idleThreshold = 600
    /// What one screen lists of each section; the rest is counted and left to `more`.
    public static let shownSteps = 10
    public static let shownRows = 6
    /// What `--json` lists of the steps and drops, the latest kept, so a flapping cable cannot flood an agent.
    public static let jsonLimit = 50

    public init(
        dir: String, label: String?, devices: [RunDevice], startedAt: Date, endedAt: Date?, endedBy: String?, lines: [RunManifestLine], activity: [RunDeviceActivity],
        more: String?, manifestTruncated: Bool = false, unreadNote: String? = nil
    ) {
        let lines = unreadNote == nil ? lines : []
        self.unreadNote = unreadNote
        self.dir = dir
        self.label = label
        self.devices = devices
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.endedBy = endedBy
        self.more = more
        self.manifestTruncated = manifestTruncated
        entries = lines.count
        personSteps = Self.steps(lines)
        drops = Self.drops(lines)
        failures = Self.failures(lines)
        idle = endedAt == nil ? activity.filter { $0.idleSeconds.map { $0 >= Self.idleThreshold } ?? true } : []
    }

    /// Each ask once, keyed by the command it names (else its words), in the order first met.
    static func steps(_ lines: [RunManifestLine]) -> [PersonStep] {
        var order: [String] = []
        var found: [String: (ask: String, count: Int, first: Date, last: Date)] = [:]
        for line in lines {
            guard let raw = line.ask else { continue }
            let ask = TerminalText.line(raw)
            let key = stepKey(ask)
            if let seen = found[key] {
                found[key] = (seen.ask, seen.count + 1, min(seen.first, line.time), max(seen.last, line.time))
            } else {
                order.append(key)
                found[key] = (ask, 1, line.time, line.time)
            }
        }
        return order.compactMap { found[$0] }.map { PersonStep(ask: $0.ask, count: $0.count, firstAt: $0.first, lastAt: $0.last) }
    }

    /// The first `` `command` `` an ask names, so the same step asked of several commands is listed once.
    static func stepKey(_ ask: String) -> String {
        let parts = ask.split(separator: "`", omittingEmptySubsequences: false)
        return parts.count >= 3 ? String(parts[1]) : ask
    }

    /// Each `device_left`, paired with the next `device_back` of the same device; a repeat while it is gone is not a new drop.
    static func drops(_ lines: [RunManifestLine]) -> [Drop] {
        var drops: [Drop] = []
        var open: [RunDevice: Int] = [:]
        for line in lines {
            guard let event = line.event, let id = line.device, let platform = line.platform.flatMap(DevicePlatform.init(rawValue:)) else { continue }
            let device = RunDevice(platform: platform, id: TerminalText.line(id, cap: 200))
            switch event {
            case RunManifestLine.deviceLeftEvent where open[device] == nil:
                open[device] = drops.count
                drops.append(Drop(device: device, leftAt: line.time, reason: line.reason.map(reasonText), backAt: nil))
            case RunManifestLine.deviceBackEvent:
                guard let index = open.removeValue(forKey: device) else { continue }
                let left = drops[index]
                drops[index] = Drop(device: device, leftAt: left.leftAt, reason: left.reason, backAt: line.time)
            default:
                continue
            }
        }
        return drops
    }

    /// Failed lines by reason, the most common first.
    static func failures(_ lines: [RunManifestLine]) -> [Failures] {
        var counts: [String: Int] = [:]
        for line in lines where line.exit != 0 {
            counts[line.reason.map(reasonText) ?? "exit \(line.exit)", default: 0] += 1
        }
        return counts.map { Failures(reason: $0.key, count: $0.value) }.sorted { ($1.count, $0.reason) < ($0.count, $1.reason) }
    }

    /// A reason Offsider names as it is; any other text a manifest holds reads `other`, so no free text reaches the digest.
    public static func reasonText(_ reason: String) -> String {
        FailureReason(rawValue: reason) == nil ? "other" : reason
    }

    public var failureCount: Int { failures.reduce(0) { $0 + $1.count } }

    var name: String {
        label.map { "Run \"\(TerminalText.line($0, cap: 80))\"" } ?? "Run"
    }

    /// `since 22:01:07 (9 h 3 min)`, or `22:01:07 to 06:00:00 (8 h 0 min)` for a run that has ended.
    func span(now: Date, timeZone: TimeZone) -> String {
        let start = RunClock.clock(startedAt, separator: ":", timeZone: timeZone)
        guard let endedAt else { return "since \(start) (\(RunClock.duration(from: startedAt, to: now)))" }
        return "\(start) to \(RunClock.clock(endedAt, separator: ":", timeZone: timeZone)) (\(RunClock.duration(from: startedAt, to: endedAt)))"
    }

    var everyEntry: String {
        more.map { "Every entry: `\($0)` (it ends the run)." } ?? "Every entry is in \((dir as NSString).appendingPathComponent(RunFolder.manifestName))."
    }

    func stepText(_ step: PersonStep, number: Int, timeZone: TimeZone, quoted: Bool = false) -> String {
        let first = RunClock.clock(step.firstAt, separator: ":", timeZone: timeZone)
        let when = step.count == 1 ? first : "\(step.count) times since \(first)"
        return "\(number). \(quoted ? TerminalText.quoted(step.ask, cap: nil) : step.ask) (\(when))"
    }

    func dropText(_ drop: Drop, timeZone: TimeZone) -> String {
        let left = "left \(RunClock.clock(drop.leftAt, separator: ":", timeZone: timeZone))" + (drop.reason.map { " (\($0))" } ?? "")
        let back = drop.backAt.map { "back \(RunClock.clock($0, separator: ":", timeZone: timeZone))" } ?? "not back"
        return "\(drop.device.id) \(left), \(back)"
    }

    /// One short screen: the run, its person steps in full, drops, failures by reason, idle devices, then where every entry is.
    public func text(now: Date, timeZone: TimeZone = .current) -> String {
        var lines = ["\(name) in \(dir)\(RunDevice.phrase(devices)), \(span(now: now, timeZone: timeZone))"
            + (endedBy.map { ", ended: \(RunStatusEntry.reason($0))" } ?? "") + ": \(RunTimeline.count(entries, "entry", plural: "entries")), \(RunTimeline.count(failureCount, "failure"))"]
        if let unreadNote {
            lines.append(unreadNote)
        } else if personSteps.isEmpty, drops.isEmpty, failures.isEmpty {
            lines.append("Nothing waits for a person, no device left and nothing failed.")
        }
        if !personSteps.isEmpty {
            lines.append("Steps for a person: \(personSteps.count)")
            lines += personSteps.prefix(Self.shownSteps).enumerated().map { "  " + stepText($1, number: $0 + 1, timeZone: timeZone, quoted: true) }
            if personSteps.count > Self.shownSteps { lines.append("  \(personSteps.count - Self.shownSteps) more") }
        }
        if !drops.isEmpty {
            lines.append("Devices that left: \(drops.count)")
            lines += drops.suffix(Self.shownRows).map { "  " + dropText($0, timeZone: timeZone) }
            if drops.count > Self.shownRows { lines.append("  \(drops.count - Self.shownRows) earlier") }
        }
        if !failures.isEmpty {
            lines.append("Failures by reason: \(failureCount)")
            lines += failures.prefix(Self.shownRows).map { "  \($0.reason) \($0.count)" }
            if failures.count > Self.shownRows { lines.append("  \(failures.count - Self.shownRows) more reasons") }
        }
        if !idle.isEmpty {
            lines.append("Idle devices: \(idle.count)")
            lines += idle.prefix(Self.shownRows).map { "  " + $0.text }
            if idle.count > Self.shownRows { lines.append("  \(idle.count - Self.shownRows) more") }
        }
        if manifestTruncated { lines.append("The manifest is over \(RunFolder.manifestReadLimit >> 20) MB, so only its first part was read.") }
        lines.append(everyEntry)
        return lines.joined(separator: "\n")
    }

    func json(timeZone: TimeZone) -> OrderedJSON {
        let iso = { (date: Date) in OrderedJSON.string(RunClock.iso(date, timeZone: timeZone)) }
        return .object([
            ("dir", .string(dir)),
            ("label", .optional(label, OrderedJSON.string)),
            ("devices", RunDevice.json(devices)),
            ("startedAt", iso(startedAt)),
            ("endedAt", .optional(endedAt, iso)),
            ("endedBy", .optional(endedBy, OrderedJSON.string)),
            ("entries", .integer(entries)),
            ("personSteps", .array(personSteps.prefix(Self.jsonLimit).map { step in
                .object([("ask", .string(step.ask)), ("count", .integer(step.count)), ("firstAt", iso(step.firstAt)), ("lastAt", iso(step.lastAt))])
            })),
            ("personStepsTotal", .integer(personSteps.count)),
            ("drops", .array(drops.suffix(Self.jsonLimit).map { drop in
                .object([
                    ("id", .string(drop.device.id)), ("platform", .string(drop.device.platform.rawValue)), ("leftAt", iso(drop.leftAt)),
                    ("reason", .optional(drop.reason, OrderedJSON.string)), ("backAt", .optional(drop.backAt, iso)),
                ])
            })),
            ("dropsTotal", .integer(drops.count)),
            ("failures", .array(failures.map { .object([("reason", .string($0.reason)), ("count", .integer($0.count))]) })),
            ("failuresTotal", .integer(failureCount)),
            ("idle", .array(idle.map { $0.json(timeZone: timeZone) })),
            ("more", .optional(more, OrderedJSON.string)),
            ("manifestTruncated", .bool(manifestTruncated)),
            ("sharedFolder", .bool(unreadNote != nil)),
        ])
    }

    /// An ask may hold a control's label from the screen, masked but not dropped.
    static let untrustedPaths = ["runs[].personSteps[].ask", "ended[].personSteps[].ask"]

    /// `{"version":1,"ok":true,"runs":[…],"ended":[…],"untrusted":[…]}`: live runs, then runs that ended because their session went or they expired.
    public static func jsonLine(runs: [RunMorning], ended: [RunMorning], timeZone: TimeZone = .current) -> String {
        UntrustedPaths.marked(.object([
            ("version", .integer(1)),
            ("ok", .bool(true)),
            ("runs", .array(runs.map { $0.json(timeZone: timeZone) })),
            ("ended", .array(ended.map { $0.json(timeZone: timeZone) })),
        ]), untrustedPaths).rendered(compact: true)
    }

    /// A person's view of one run: a header, the steps in full as prose, then drops, failures and idle devices in one grouped table.
    func personBlocks(now: Date, timeZone: TimeZone, home: String) -> [Block] {
        let title = label.map { "Run \(TerminalText.field($0, profile: .person))" } ?? "Run"
        var summary = [span(now: now, timeZone: timeZone)]
        if let endedBy { summary.append("ended: " + RunStatusEntry.reason(endedBy)) }
        var blocks: [Block] = [.header(Header(.run, title, summary)), .prose(TerminalText.homePath(dir, home: home) + (devices.isEmpty ? "" : ", for " + RunDevice.names(devices)))]
        if let unreadNote {
            blocks.append(.prose(unreadNote))
        } else if personSteps.isEmpty, drops.isEmpty, failures.isEmpty {
            blocks.append(.prose("Nothing waits for a person, no device left and nothing failed."))
        }
        if !personSteps.isEmpty {
            blocks.append(.prose("Steps for a person:"))
            blocks += personSteps.prefix(Self.shownSteps).enumerated().map { .prose(stepText($1, number: $0 + 1, timeZone: timeZone)) }
            if personSteps.count > Self.shownSteps { blocks.append(.prose("\(personSteps.count - Self.shownSteps) more")) }
        }
        let columns = [
            Table.Column(agent: nil, person: 0, fit: .cut(min: 10, at: .middle)),
            Table.Column(agent: nil, person: 1, fit: .cut(min: 12), tone: .dim),
        ]
        let left = "Devices that left", failed = "Failures by reason", quiet = "Idle devices"
        var rows = drops.suffix(Self.shownRows).map { drop in
            let leftAt = "left \(RunClock.clock(drop.leftAt, separator: ":", timeZone: timeZone))" + (drop.reason.map { " (\($0))" } ?? "")
            let back = drop.backAt.map { "back \(RunClock.clock($0, separator: ":", timeZone: timeZone))" } ?? "not back"
            return Table.Row([Table.Cell(drop.device.id, untrusted: true), Table.Cell("\(leftAt), \(back)")], status: drop.backAt == nil ? .fail : .warn, group: left)
        }
        rows += failures.prefix(Self.shownRows).map { Table.Row([Table.Cell($0.reason), Table.Cell(RunTimeline.count($0.count, "time"))], status: .fail, group: failed) }
        rows += idle.prefix(Self.shownRows).map { activity in
            let since = activity.idleSeconds.map { "idle " + RunClock.duration(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: TimeInterval($0))) } ?? "not used yet"
            return Table.Row([Table.Cell(activity.device.id, untrusted: true), Table.Cell(since)], status: .off, group: quiet)
        }
        if !rows.isEmpty { blocks.append(.table(Table(columns: columns, rows: rows, groupOrder: [left, failed, quiet]))) }
        if manifestTruncated { blocks.append(.prose("The manifest is over \(RunFolder.manifestReadLimit >> 20) MB, so only its first part was read.")) }
        blocks.append(.prose(more.map { "Every entry: `\($0)`, which ends the run." } ?? "Every entry is in \(TerminalText.homePath((dir as NSString).appendingPathComponent(RunFolder.manifestName), home: home))."))
        return blocks
    }

    /// `run status --morning`: a person's screen per run; an agent's lines, one block per run.
    public static func page(runs: [RunMorning], ended: [RunMorning], none: String, now: Date, timeZone: TimeZone = .current, home: String = NSHomeDirectory()) -> Page {
        let all = ended + runs
        guard !all.isEmpty else { return Page([.person([.prose(none)]), .agent(none + "\n")]) }
        let agent = all.map { $0.text(now: now, timeZone: timeZone) }.joined(separator: "\n\n") + "\n"
        return Page([.person(all.flatMap { $0.personBlocks(now: now, timeZone: timeZone, home: home) }), .agent(agent)])
    }
}
