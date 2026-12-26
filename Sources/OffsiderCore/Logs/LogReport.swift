import Foundation

/// What `logs --json` prints: one compact object, or with `--follow` one compact entry per line.
public struct LogReport: Equatable, Sendable {
    public let platform: DevicePlatform
    public let device: String
    public let entries: [LogEntry]
    /// Matching entries `--max-lines` left out; an entry's own `truncated` says the device's log cut its message.
    public let truncated: Int
    /// Values masked by redaction; 0 with `--no-redact`.
    public let redacted: Int
    /// Entries `--exclude` dropped.
    public let excluded: Int
    /// The evidence run's copy of this output, when a run is recording: its path, or in the copy itself its name alone.
    public var runFile: String?

    public init(platform: DevicePlatform, device: String, entries: [LogEntry], truncated: Int, redacted: Int = 0, excluded: Int = 0, runFile: String? = nil) {
        self.platform = platform
        self.device = device
        self.entries = entries
        self.truncated = truncated
        self.redacted = redacted
        self.excluded = excluded
        self.runFile = runFile
    }

    /// `{"version":1,"platform":"ios","device":"…","entries":[…],"truncated":0,"redacted":0,"excluded":0}`, then `"runFile":"…"` inside a run.
    public func jsonLine() -> String {
        var members: [(String, OrderedJSON)] = [
            ("version", .integer(1)),
            ("platform", .string(platform.rawValue)),
            ("device", .string(device)),
            ("entries", .array(entries.map(Self.json))),
            ("truncated", .integer(truncated)),
            ("redacted", .integer(redacted)),
            ("excluded", .integer(excluded)),
        ]
        if let runFile { members.append(("runFile", .string(runFile))) }
        return UntrustedPaths.marked(.object(members), UntrustedPaths.under("entries[]", Self.untrustedFields)).rendered(compact: true)
    }

    /// An entry's keys that the device or app wrote.
    static let untrustedFields = ["process", "tag", "message", "raw"]

    /// `{"timestamp":"2026-10-02T12:47:18.399Z","level":"Info","process":"…","pid":1,"tag":"…","message":"…","raw":"…","truncated":false}`; missing fields are null.
    public static func jsonLine(_ entry: LogEntry) -> String {
        UntrustedPaths.marked(json(entry), untrustedFields).rendered(compact: true)
    }

    private static func json(_ entry: LogEntry) -> OrderedJSON {
        OrderedJSON.object([
            ("timestamp", .optional(entry.timestamp) { .string(timestamp($0)) }),
            ("level", .optional(entry.level, OrderedJSON.string)),
            ("process", .optional(entry.process, OrderedJSON.string)),
            ("pid", .optional(entry.pid, OrderedJSON.integer)),
            ("tag", .optional(entry.tag, OrderedJSON.string)),
            ("message", .string(entry.message)),
            ("raw", .optional(entry.raw, OrderedJSON.string)),
            ("truncated", .bool(entry.truncated)),
        ])
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
