import Foundation

/// What `run stop --summary` prints: one line per manifest entry between a header and the counts.
public struct RunTimeline: Equatable, Sendable {
    public let dir: String
    public let state: RunState
    public let entries: [RunManifestLine]
    public let unrecorded: [String]
    /// The manifest was over `RunFolder.manifestReadLimit`, so only its first part was read.
    public let manifestTruncated: Bool
    /// How many of the latest entries and unrecorded files to list; nil lists them all (`--all`).
    public var recent: Int?
    /// Why the folder was not read, as it is not this user's alone, with the fix; nil when it was.
    public let unreadNote: String?

    /// `run stop --summary` lists this many of the latest entries unless `--all`, so a night's run does not flood an agent's context.
    public static let recentDefault = 20

    public init(
        dir: String, state: RunState, entries: [RunManifestLine], unrecorded: [String], manifestTruncated: Bool = false, recent: Int? = nil, unreadNote: String? = nil
    ) {
        self.dir = dir
        self.state = state
        self.entries = unreadNote == nil ? entries : []
        self.unrecorded = unreadNote == nil ? unrecorded : []
        self.manifestTruncated = unreadNote == nil && manifestTruncated
        self.recent = recent
        self.unreadNote = unreadNote
    }

    public var files: Int { entries.filter { $0.file != nil }.count }
    public var failures: Int { entries.filter { $0.exit != 0 }.count }

    /// The entries listed: the latest `recent`, or every one.
    public var shownEntries: [RunManifestLine] { recent.map { Array(entries.suffix($0)) } ?? entries }
    public var shownUnrecorded: [String] { recent.map { Array(unrecorded.suffix($0)) } ?? unrecorded }

    /// What the list leaves out, with where to read it whole; nil when nothing is left out.
    public var omitted: String? {
        let entriesLeft = entries.count - shownEntries.count
        let filesLeft = unrecorded.count - shownUnrecorded.count
        guard entriesLeft > 0 || filesLeft > 0 else { return nil }
        let left = [entriesLeft > 0 ? Self.count(entriesLeft, "earlier entry", plural: "earlier entries") : nil, filesLeft > 0 ? "\(filesLeft) more unrecorded" : nil].compactMap { $0 }
        return "\(left.joined(separator: " and ")) not shown: every entry is in \((dir as NSString).appendingPathComponent(RunFolder.manifestName))."
    }

    /// Said when the manifest was cut short, since its later entries and the unrecorded check are missing.
    public var truncationNote: String? {
        manifestTruncated ? "The manifest is over \(RunFolder.manifestReadLimit >> 20) MB, so only its first part was read and unrecorded files were not checked." : nil
    }

    /// `Run "PR 123" in /tmp/run, 14:01:07 to 14:32:50 (31 min 43 s)`, the counts, then the latest entries and what was left out.
    public func text(now: Date, timeZone: TimeZone = .current) -> String {
        let end = state.stoppedAt ?? now
        let name = state.label.map { "Run \"\($0)\"" } ?? "Run"
        var lines = ["\(name) in \(dir)\(RunDevice.phrase(state.devices)), \(RunClock.clock(state.startedAt, separator: ":", timeZone: timeZone)) to \(RunClock.clock(end, separator: ":", timeZone: timeZone)) (\(RunClock.duration(from: state.startedAt, to: end)))"]
        lines.append(countsLine)
        if let unreadNote { lines.append(unreadNote) }
        if let omitted { lines.append(omitted) }
        lines += shownEntries.map { line(for: $0, timeZone: timeZone) }
        lines += shownUnrecorded.map { "\(RunFolder.numberPart(of: $0)) unrecorded \($0)" }
        if let truncationNote { lines.append(truncationNote) }
        return lines.joined(separator: "\n")
    }

    /// `1802 entries, 1650 files, 3 failures, 0 unrecorded`.
    public var countsLine: String {
        "\(Self.count(entries.count, "entry", plural: "entries")), \(Self.count(files, "file")), \(Self.count(failures, "failure")), \(unrecorded.count) unrecorded"
    }

    /// `0001 14:03:22 screenshot emulator-5554 ok 0001-screenshot-14.03.22.png (masked 2)`, or `---- … exit 1 mask_unproven` for a failure without a file.
    func line(for entry: RunManifestLine, timeZone: TimeZone) -> String {
        var parts = [entry.n.map(RunFolder.numberText) ?? "----", RunClock.clock(entry.time, separator: ":", timeZone: timeZone)]
        parts.append(entry.step.map { "\(entry.command) step \($0)" } ?? entry.command)
        if let device = entry.device { parts.append(device) }
        if entry.exit == 0 {
            parts.append(Self.okText(for: entry))
        } else {
            parts.append("exit \(entry.exit)")
            if let reason = entry.reason { parts.append(reason) }
        }
        if let file = entry.file { parts.append(file) }
        let notes = notes(for: entry)
        if !notes.isEmpty { parts.append("(\(notes.joined(separator: ", ")))") }
        return parts.joined(separator: " ")
    }

    /// `masked 2`, `changed`, `3 entries` and the like: what a capture did beyond its file.
    func notes(for entry: RunManifestLine) -> [String] {
        var notes: [String] = []
        if let masked = entry.masked, masked > 0 { notes.append("masked \(masked)") }
        if let skipped = entry.skippedBeneath, skipped > 0 { notes.append("skipped beneath \(skipped)") }
        if let unproven = entry.maskUnproven { notes.append("unproven \(unproven)") }
        if let changed = entry.changed { notes.append(changed ? "changed" : "unchanged") }
        if let expect = entry.expect, expect != "changed" { notes.append("expected \(expect)") }
        if let entries = entry.entries { notes.append(Self.count(entries, "entry", plural: "entries")) }
        if let redacted = entry.redacted, redacted > 0 { notes.append("redacted \(redacted)") }
        if let diff = entry.diff { notes.append("diff \(diff)") }
        if let prompt = entry.prompt {
            let title = TerminalText.quoted(SelectorText.truncated(TerminalText.line(prompt, cap: 200), limit: 80))
            notes.append(entry.button.map { "\(TerminalText.quoted(TerminalText.line($0, cap: 80))) on \(title)" } ?? "left \(title)")
        }
        if let fields = entry.fields, !fields.isEmpty { notes.append(fields.map { "\($0.field) \($0.state == "filled" ? "filled" : "not filled")" }.joined(separator: ", ")) }
        if entry.command == "biometric", let action = entry.args?.lazy.compactMap(BiometricAction.parse).first { notes.append(action.rawValue) }
        if let enrolled = entry.enrolled { notes.append(enrolled ? "enrolled" : "not enrolled") }
        if entry.event == RunManifestLine.resumedEvent { notes.append("taken over by a new session") }
        if entry.event == RunManifestLine.deviceLeftEvent, let reason = entry.reason { notes.append(RunMorning.reasonText(reason)) }
        return notes
    }

    /// `ok`, or `device left` and `device back` for a line that records a device going and coming back rather than a command's result.
    public static func okText(for entry: RunManifestLine) -> String {
        switch entry.event {
        case RunManifestLine.deviceLeftEvent: return "device left"
        case RunManifestLine.deviceBackEvent: return "device back"
        default: return "ok"
        }
    }

    /// An entry's batch line and arguments may name a control from the screen, an alert's prompt and button and a person step's ask are the device's words, and any program can name an unrecorded file.
    static let untrustedPaths = UntrustedPaths.under("entries[]", ["line", "args[]", "prompt", "button", "ask"]) + ["unrecorded[]"]

    /// `{"version":1,"dir","label","startedAt","stoppedAt","entries":[…],"entriesTotal","files","failures","unrecorded":[…],"unrecordedTotal","manifestTruncated","sharedFolder","untrusted":[…]}`; `entries` and `unrecorded` hold the latest `recent`.
    public func jsonLine(timeZone: TimeZone = .current) -> String {
        UntrustedPaths.marked(.object([
            ("version", .integer(1)),
            ("dir", .string(dir)),
            ("label", .optional(state.label, OrderedJSON.string)),
            ("devices", RunDevice.json(state.devices)),
            ("startedAt", .string(RunClock.iso(state.startedAt, timeZone: timeZone))),
            ("stoppedAt", .optional(state.stoppedAt) { .string(RunClock.iso($0, timeZone: timeZone)) }),
            ("entries", .array(shownEntries.map { $0.json(timeZone: timeZone) })),
            ("entriesTotal", .integer(entries.count)),
            ("files", .integer(files)),
            ("failures", .integer(failures)),
            ("unrecorded", .array(shownUnrecorded.map(OrderedJSON.string))),
            ("unrecordedTotal", .integer(unrecorded.count)),
            ("manifestTruncated", .bool(manifestTruncated)),
            ("sharedFolder", .bool(unreadNote != nil)),
        ]), Self.untrustedPaths).rendered(compact: true)
    }

    public static func count(_ value: Int, _ singular: String, plural: String? = nil) -> String {
        "\(value) \(value == 1 ? singular : plural ?? singular + "s")"
    }
}

/// What `run status --json` prints for one run.
public struct RunStatusEntry: Equatable, Sendable {
    public let dir: String
    public let label: String?
    public let startedAt: Date
    public let owner: ProcessIdentity?
    public let files: Int
    /// `owner-exited` for a run ended because its session went away, `expired` for one past its expiry.
    public let endedBy: String?
    public let expires: Date?
    /// Manifest lines that wait on a person, each with its `ask`.
    public let personSteps: Int
    /// Empty for a run that records every device no other run names.
    public let devices: [RunDevice]
    /// Each device of a live run (for a run of every device, each its manifest names), with when anything last read or drove it.
    public let activity: [RunDeviceActivity]

    public init(
        dir: String, label: String?, startedAt: Date, owner: ProcessIdentity?, files: Int, endedBy: String? = nil, expires: Date? = nil, personSteps: Int = 0,
        devices: [RunDevice] = [], activity: [RunDeviceActivity] = []
    ) {
        self.dir = dir
        self.label = label
        self.startedAt = startedAt
        self.owner = owner
        self.files = files
        self.endedBy = endedBy
        self.expires = expires
        self.personSteps = personSteps
        self.devices = devices
        self.activity = activity
    }

    func json(timeZone: TimeZone) -> OrderedJSON {
        .object([
            ("dir", .string(dir)),
            ("label", .optional(label, OrderedJSON.string)),
            ("devices", RunDevice.json(devices)),
            ("startedAt", .string(RunClock.iso(startedAt, timeZone: timeZone))),
            ("owner", .optional(owner) { .object([("pid", .integer(Int($0.pid))), ("name", .string($0.name))]) }),
            ("files", .integer(files)),
            ("endedBy", .optional(endedBy, OrderedJSON.string)),
            ("expires", .optional(expires) { .string(RunClock.iso($0, timeZone: timeZone)) }),
            ("personSteps", .integer(personSteps)),
            ("activity", .array(activity.map { $0.json(timeZone: timeZone) })),
        ])
    }

    /// `{"version":1,"runs":[…],"ended":[…]}`: live runs, then runs just ended because their session had gone.
    public static func jsonLine(runs: [RunStatusEntry], ended: [RunStatusEntry], timeZone: TimeZone = .current) -> String {
        OrderedJSON.object([
            ("version", .integer(1)),
            ("runs", .array(runs.map { $0.json(timeZone: timeZone) })),
            ("ended", .array(ended.map { $0.json(timeZone: timeZone) })),
        ]).rendered(compact: true)
    }

    /// `Run "PR 123" in /tmp/run since 14:01:07: 4 files (node 812)`.
    public func text(timeZone: TimeZone = .current) -> String {
        let name = label.map { "Run \"\($0)\"" } ?? "Run"
        let queued = personSteps == 0 ? "" : ", \(RunTimeline.count(personSteps, "step")) waiting for a person"
        if let endedBy {
            return "\(name) in \(dir)\(RunDevice.phrase(devices)) ended: \(Self.reason(endedBy))\(queued)."
        }
        let owner = self.owner.map { " (\($0.name) \($0.pid))" } ?? ""
        let until = expires.map { ", expires \(RunClock.iso($0, timeZone: timeZone))" } ?? ""
        let idle = activity.isEmpty ? "" : "; " + activity.map(\.text).joined(separator: ", ")
        return "\(name) in \(dir)\(RunDevice.phrase(devices)) since \(RunClock.clock(startedAt, separator: ":", timeZone: timeZone)): \(RunTimeline.count(files, "file"))\(queued)\(owner)\(until)\(idle)"
    }

    static func reason(_ endedBy: String) -> String {
        switch endedBy {
        case "owner-exited": return "the session that started it has exited"
        case "expired": return "it expired; its folder is kept"
        default: return endedBy
        }
    }
}

/// When a run's device last had a capture or a command that read or drove it, and how long it has been idle since.
public struct RunDeviceActivity: Equatable, Sendable {
    public let device: RunDevice
    /// Nil when nothing has touched it since its run started, as far as Offsider can tell.
    public let lastActiveAt: Date?
    public let idleSeconds: Int?

    public init(device: RunDevice, lastActiveAt: Date?, now: Date) {
        self.device = device
        self.lastActiveAt = lastActiveAt
        idleSeconds = lastActiveAt.map { max(0, Int(now.timeIntervalSince($0).rounded(.down))) }
    }

    /// `emulator-5554 idle 3 min 2 s`, or `emulator-5554 not used yet`.
    var text: String {
        guard let lastActiveAt, let idleSeconds else { return "\(device.id) not used yet" }
        return "\(device.id) idle \(RunClock.duration(from: lastActiveAt, to: lastActiveAt.addingTimeInterval(TimeInterval(idleSeconds))))"
    }

    func json(timeZone: TimeZone) -> OrderedJSON {
        .object([
            ("id", .string(device.id)),
            ("platform", .string(device.platform.rawValue)),
            ("lastActiveAt", .optional(lastActiveAt) { .string(RunClock.iso($0, timeZone: timeZone)) }),
            ("idleSeconds", .optional(idleSeconds, OrderedJSON.integer)),
        ])
    }
}

extension RunState {
    /// What `run start --json` prints: `{"version":1,"dir","label","startedAt","next","continued","masks":{…}}`.
    public func startJSONLine(dir: String, continued: Bool, tookOver: Bool = false, timeZone: TimeZone = .current) -> String {
        OrderedJSON.object([
            ("version", .integer(1)),
            ("dir", .string(dir)),
            ("label", .optional(label, OrderedJSON.string)),
            ("devices", RunDevice.json(devices)),
            ("startedAt", .string(RunClock.iso(startedAt, timeZone: timeZone))),
            ("next", .integer(next)),
            ("continued", .bool(continued)),
            ("expires", .optional(expires) { .string(RunClock.iso($0, timeZone: timeZone)) }),
            ("masks", .object([
                ("secure", .bool(masks.secure)),
                ("emails", .bool(masks.emails)),
                ("ids", .array(masks.ids.map(OrderedJSON.string))),
            ] + (masks.fileList.isEmpty ? [] : [("files", .array(masks.fileList.map(OrderedJSON.string)))]))),
        ] + (tookOver ? [("tookOver", .bool(true))] : [])).rendered(compact: true)
    }

    /// `{"version":1,"active":false}`, for `run stop --json` when no run is active.
    public static let noneJSONLine = #"{"version":1,"active":false}"#
}

extension RunDevice {
    /// ` for emulator-5554 and …`, or nothing for a run that records every device.
    public static func phrase(_ devices: [RunDevice]?) -> String {
        guard let devices, !devices.isEmpty else { return "" }
        return " for \(names(devices))"
    }

    /// `[{"id":…,"platform":…}]`, empty for a run that records every device.
    static func json(_ devices: [RunDevice]?) -> OrderedJSON {
        .array((devices ?? []).map { .object([("id", .string($0.id)), ("platform", .string($0.platform.rawValue))]) })
    }
}
