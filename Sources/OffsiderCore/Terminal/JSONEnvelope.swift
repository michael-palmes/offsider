import Foundation

/// Every JSON object a `--json` command prints carries `ok`, so a small model reads one key to know how a step went.
/// The live console stamps stdout here; a report that sets `ok` itself is left as it is.
public final class JSONEnvelope: @unchecked Sendable {
    public static let shared = JSONEnvelope()

    private let lock = NSLock()
    private var active = false
    /// Members the next stamped object takes once, such as `physicalDevice`.
    private var pending: [Member] = []

    /// A member stamped into an object after its report was built, with the paths in it that `untrusted` must then name.
    public struct Member: Sendable {
        let key: String
        let json: String
        let untrusted: [String]

        public init(_ key: String, json: String, untrusted: [String]) {
            self.key = key
            self.json = json
            self.untrusted = untrusted
        }
    }

    public init() {}

    /// Stamping starts when the command asks for JSON; set once before the command runs.
    public func configure(json: Bool) {
        lock.withLock { active = json }
    }

    public var isActive: Bool { lock.withLock { active } }

    private var streaming = false
    private var stampedOnce = false

    /// One object per line, such as `logs --follow --json`: only the first line takes `ok`, the rest pass through unparsed.
    public func stream() {
        lock.withLock { streaming = true }
    }

    /// Adds `member` to the next object printed, once per process; a later value for the same key replaces an unprinted one.
    public func attachOnce(_ member: Member) {
        lock.withLock {
            pending.removeAll { $0.key == member.key }
            pending.append(member)
        }
    }

    /// Warnings and notes an agent read on stderr before the next object, so `2>/dev/null` loses none of them.
    private var notes: [String] = []
    public static let maxNotes = 10

    /// Keeps a stderr notice for the next object's `notes`; nothing while stamping is off.
    public func note(_ line: String) {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.withLock {
            guard active, !line.isEmpty, notes.count < Self.maxNotes, !notes.contains(line) else { return }
            notes.append(line)
        }
    }

    /// `text` with `ok` added to each top-level JSON object in it, and the pending members and notes to the first; unchanged when stamping is off.
    public func stamp(_ text: String) -> String {
        lock.withLock {
            guard active else { return text }
            defer { passNext = false }
            if streaming, stampedOnce, pending.isEmpty, notes.isEmpty { return text }
            if passNext, pending.isEmpty, notes.isEmpty, Self.startsWithOK(text) {
                stampedOnce = true
                return text
            }
            var extras = pending
            if !notes.isEmpty {
                var list = ""
                OrderedJSON.array(notes.map { .string($0) }).writeInline(to: &list, pretty: false)
                extras.append(Member("notes", json: list, untrusted: ["notes[]"]))
            }
            let (stamped, used) = Self.stamp(text, extras: extras, firstOnly: streaming)
            if Self.opensObject(text) { stampedOnce = true }
            if used {
                pending = []
                notes = []
            }
            return stamped
        }
    }

    /// A successful report's own text with `ok: true` as its first member, so the console passes it on without reading the rest; unchanged unless stamping is on.
    public func leadingOK(_ text: String) -> String {
        guard isActive, Self.opensObject(text) else { return text }
        let leading = Self.startsWithOK(text) ? text : Self.insert(into: text, members: [("ok", "true")])
        lock.withLock { passNext = true }
        return leading
    }

    /// Set by `leadingOK`: the next write is that one object, already stamped, so it passes unread.
    private var passNext = false

    /// Pure: each JSON object in `text` (the whole chunk, or one per line) gains `ok` when it has none, and the first gains `extras`; with `firstOnly`, later lines stay as they are.
    public static func stamp(_ text: String, extras: [Member] = [], firstOnly: Bool = false) -> (text: String, usedExtras: Bool) {
        guard opensObject(text) else { return (text, false) }
        if let object = object(in: text) {
            return (stamped(text, object: object, extras: extras), !extras.isEmpty)
        }
        var used = false
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard line.first == "{", !(firstOnly && used), let object = object(in: line) else { return String(line) }
            defer { used = true }
            return stamped(String(line), object: object, extras: used ? [] : extras)
        }
        return (lines.joined(separator: "\n"), used && !extras.isEmpty)
    }

    /// `false` when the object says it failed: a non-null `error`, a non-zero `exitCode`, `met` or `verified` false, or a `fail` status.
    public static func ok(for object: [String: Any]) -> Bool {
        if let ok = object["ok"] as? Bool { return ok }
        if let error = object["error"], !(error is NSNull) { return false }
        if let code = object["exitCode"] as? NSNumber, !Self.isBool(code), code.intValue != 0 { return false }
        for key in ["met", "verified"] {
            if let value = object[key] as? NSNumber, Self.isBool(value), !value.boolValue { return false }
        }
        if object["status"] as? String == "fail" { return false }
        return true
    }

    static func opensObject(_ text: some StringProtocol) -> Bool {
        text.utf8.first(where: { !Self.isSpace($0) }) == UInt8(ascii: "{")
    }

    /// True when the first member is `ok`, read from the first few bytes only.
    static func startsWithOK(_ text: some StringProtocol) -> Bool {
        var bytes = text.utf8.drop { isSpace($0) }
        guard bytes.first == UInt8(ascii: "{") else { return false }
        bytes = bytes.dropFirst().drop { isSpace($0) }
        return bytes.starts(with: "\"ok\"".utf8)
    }

    private static func object(in text: some StringProtocol) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    }

    private static func stamped(_ text: String, object: [String: Any], extras: [Member]) -> String {
        var members: [(String, String)] = []
        if object["ok"] == nil { members.append(("ok", ok(for: object) ? "true" : "false")) }
        let added = extras.filter { object[$0.key] == nil }
        members += added.map { ($0.key, $0.json) }
        return UntrustedPaths.adding(added.flatMap(\.untrusted), to: insert(into: text, members: members))
    }

    /// `members` written after the opening brace, in the object's own style: compact, or pretty with its indent and colon.
    private static func insert(into text: String, members: [(String, String)]) -> String {
        guard !members.isEmpty, let brace = text.firstIndex(of: "{") else { return text }
        let after = text.index(after: brace)
        let rest = text[after...]
        let empty = rest.first(where: { !$0.isWhitespace }) == "}"
        let pretty = rest.first == "\n" || rest.first == "\r"
        let firstLine = pretty ? rest.dropFirst().prefix { $0 != "\n" } : rest.prefix(0)
        let indent = pretty ? String(firstLine.prefix { $0 == " " }) : ""
        let colon = pretty ? (firstLine.contains("\" : ") ? " : " : ": ") : ":"
        let rendered = members.map { key, value -> String in
            var keyText = ""
            OrderedJSON.writeString(key, to: &keyText)
            return keyText + colon + value
        }
        if pretty {
            let body = rendered.map { "\n" + (indent.isEmpty ? "  " : indent) + $0 }.joined(separator: ",")
            return String(text[...brace]) + body + (empty ? "" : ",") + String(rest)
        }
        return String(text[...brace]) + rendered.joined(separator: ",") + (empty ? "" : ",") + String(rest)
    }

    private static func isBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
    }
}
