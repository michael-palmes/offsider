import Foundation

/// One `manifest.ndjson` line: a `screenshot` or `logs` invocation, or a batch screenshot step, failures included.
public struct RunManifestLine: Codable, Equatable, Sendable {
    /// The file's number; nil when the command wrote no file.
    public var n: Int?
    public var file: String?
    public var command: String
    public var step: Int?
    /// The batch step line, already redacted.
    public var line: String?
    public var device: String?
    public var platform: String?
    public var time: Date
    public var ms: Int
    public var exit: Int
    public var reason: String?
    /// The command's arguments after its name, each passed through `LogRedactor`.
    public var args: [String]?
    /// The `--output` copy, when one was written too.
    public var output: String?
    public var diff: String?
    public var masked: Int?
    /// Matches `--mask-skip-beneath` left unpainted beneath a page; nil without the flag.
    public var skippedBeneath: Int?
    /// Why masks could not prove this capture, as `screenshot --json` names it.
    public var maskUnproven: String?
    public var changed: Bool?
    /// The outcome a compare expected, `changed` or `unchanged`.
    public var expect: String?
    public var entries: Int?
    public var redacted: Int?
    /// The system prompt `alert` answered, by its title.
    public var prompt: String?
    /// The button it chose.
    public var button: String?
    /// The fields `login --fill` aimed at and what became of each; never the text.
    public var fields: [RunFieldOutcome]?
    /// The step a person must take before this can go on, as the failure's `ask` put it; set only on such a failure.
    public var ask: String?
    /// What `biometric` read or set; nil when it could not tell, or for any other command.
    public var enrolled: Bool?
    /// `resumed` on the line a new session's `run start` writes when it takes over a run whose session exited, `device_left` and `device_back` when a run's device went and came back; nil on every capture.
    public var event: String?
    /// `display` on a screenshot taken after Offsider recovered a frozen simulator display; nil on every other line.
    public var recovered: String?

    public static let resumedEvent = "resumed"
    public static let deviceLeftEvent = "device_left"
    public static let deviceBackEvent = "device_back"

    public init(
        n: Int? = nil, file: String? = nil, command: String, step: Int? = nil, line: String? = nil, device: String? = nil, platform: String? = nil,
        time: Date, ms: Int, exit: Int, reason: String? = nil, args: [String]? = nil, output: String? = nil, diff: String? = nil,
        masked: Int? = nil, skippedBeneath: Int? = nil, maskUnproven: String? = nil, changed: Bool? = nil, expect: String? = nil, entries: Int? = nil, redacted: Int? = nil,
        prompt: String? = nil, button: String? = nil, fields: [RunFieldOutcome]? = nil, ask: String? = nil, enrolled: Bool? = nil, event: String? = nil,
        recovered: String? = nil
    ) {
        self.event = event
        self.recovered = recovered
        self.n = n
        self.file = file
        self.command = command
        self.step = step
        self.line = line
        self.device = device
        self.platform = platform
        self.time = time
        self.ms = ms
        self.exit = exit
        self.reason = reason
        self.args = args
        self.output = output
        self.diff = diff
        self.masked = masked
        self.skippedBeneath = skippedBeneath
        self.maskUnproven = maskUnproven
        self.changed = changed
        self.expect = expect
        self.entries = entries
        self.redacted = redacted
        self.prompt = prompt
        self.button = button
        self.fields = fields
        self.ask = ask
        self.enrolled = enrolled
    }

    public func jsonLine(timeZone: TimeZone = .current) -> String {
        json(timeZone: timeZone).rendered(compact: true)
    }

    /// The line as the run's folder holds it: `home` written `~` in every string, so a field added later is covered too.
    func savedLine(home: HomeFolder) -> String {
        var line = self
        line.ask = ask.map(home.shortenedCommand)
        return line.json().mappingStrings(home.shortened).rendered(compact: true)
    }

    func json(timeZone: TimeZone = .current) -> OrderedJSON {
        .object([
            ("n", .optional(n, OrderedJSON.integer)),
            ("file", .optional(file, OrderedJSON.string)),
            ("command", .string(command)),
            ("step", .optional(step, OrderedJSON.integer)),
            ("line", .optional(line, OrderedJSON.string)),
            ("device", .optional(device, OrderedJSON.string)),
            ("platform", .optional(platform, OrderedJSON.string)),
            ("time", .string(RunClock.iso(time, timeZone: timeZone))),
            ("ms", .integer(ms)),
            ("exit", .integer(exit)),
            ("reason", .optional(reason, OrderedJSON.string)),
            ("args", .optional(args) { .array($0.map(OrderedJSON.string)) }),
            ("output", .optional(output, OrderedJSON.string)),
            ("diff", .optional(diff, OrderedJSON.string)),
            ("masked", .optional(masked, OrderedJSON.integer)),
            ("skippedBeneath", .optional(skippedBeneath, OrderedJSON.integer)),
            ("maskUnproven", .optional(maskUnproven, OrderedJSON.string)),
            ("changed", .optional(changed, OrderedJSON.bool)),
            ("expect", .optional(expect, OrderedJSON.string)),
            ("entries", .optional(entries, OrderedJSON.integer)),
            ("redacted", .optional(redacted, OrderedJSON.integer)),
        ] + (prompt == nil && button == nil ? [] : [("prompt", .optional(prompt, OrderedJSON.string)), ("button", .optional(button, OrderedJSON.string))])
            + (fields.map { [("fields", .array($0.map { .object([("field", .string($0.field)), ("state", .string($0.state))]) }))] } ?? [])
            + (ask.map { [("ask", .string($0))] } ?? [])
            + (enrolled.map { [("enrolled", .bool($0))] } ?? [])
            + (event.map { [("event", .string($0))] } ?? [])
            + (recovered.map { [("recovered", .string($0))] } ?? []))
    }

    public init(jsonLine: String) throws {
        self = try RunCoding.decoder.decode(RunManifestLine.self, from: Data(jsonLine.utf8))
    }
}

/// One field a command typed into, or meant to: `id=password` and `filled` or `not_filled`.
public struct RunFieldOutcome: Codable, Equatable, Sendable {
    public var field: String
    public var state: String

    public init(field: String, state: String) {
        self.field = field
        self.state = state
    }
}
