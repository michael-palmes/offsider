import CryptoKit
import Foundation

/// Masks `run start` adds to every capture in the run.
public struct RunMasks: Codable, Equatable, Sendable {
    public var secure: Bool
    public var emails: Bool
    public var ids: [String]
    /// Absolute paths of mask files (`offsider.mask.json` format) every capture of the run applies, whatever its working folder; nil for none.
    public var files: [String]?
    /// In `run.json` alone: the `HomeFolder.key` of the home folder its `~/...` files were shortened for; nil in memory, where every path is whole.
    var home: String?

    public init(secure: Bool = false, emails: Bool = false, ids: [String] = [], files: [String] = []) {
        self.secure = secure
        self.emails = emails
        self.ids = ids
        self.files = files.isEmpty ? nil : files
    }

    public var fileList: [String] { files ?? [] }

    public var isEmpty: Bool { !secure && !emails && ids.isEmpty && fileList.isEmpty }

    /// What a run masks unless `run start` says otherwise: password fields and email addresses.
    public static let defaults = RunMasks(secure: true, emails: true)

    /// These masks and `other`'s, each id once; a run's masks only ever grow until it stops.
    public func union(_ other: RunMasks) -> RunMasks {
        let merged = other.ids.reduce(into: ids) { result, id in
            if !result.contains(id) { result.append(id) }
        }
        let files = other.fileList.reduce(into: fileList) { result, file in
            if !result.contains(file) { result.append(file) }
        }
        return RunMasks(secure: secure || other.secure, emails: emails || other.emails, ids: merged, files: files)
    }

    /// `password fields, email addresses, ids a, b and the mask file /x/run.mask.json`, or `none`.
    public var summary: String {
        var parts: [String] = []
        if secure { parts.append("password fields") }
        if emails { parts.append("email addresses") }
        if !ids.isEmpty { parts.append("\(ids.count == 1 ? "id" : "ids") \(ids.joined(separator: ", "))") }
        if !fileList.isEmpty { parts.append("\(fileList.count == 1 ? "the mask file" : "the mask files") \(fileList.joined(separator: ", "))") }
        guard let last = parts.last else { return "none" }
        return parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
    }

    public var plan: MaskPlan {
        MaskPlan(secure: secure, ids: ids, emails: emails)
    }

    /// These masks as `run.json` holds them: `home` as `~` in each file's path, with the key that says whose `~` it is.
    func saved(home: HomeFolder) -> RunMasks {
        var masks = self
        masks.files = files?.map(home.savedPath)
        masks.home = masks.fileList.contains { $0.hasPrefix("~") } ? home.key : nil
        return masks
    }

    /// `run.json`'s masks with every path whole; nil when a path is not whole and `home` is not the folder it was written in, so no other file ever stands in for it.
    func resolved(in home: HomeFolder) -> RunMasks? {
        var masks = self
        masks.home = nil
        guard fileList.contains(where: { !$0.hasPrefix("/") }) else { return masks }
        guard let written = self.home, written == home.key else { return nil }
        let whole = fileList.compactMap { $0.hasPrefix("/") ? $0 : home.wholePath($0) }
        guard whole.count == fileList.count else { return nil }
        masks.files = whole
        return masks
    }
}

/// The device a run records, as commands route to it: a simulator's UDID, an emulator's serial or a phone's.
public struct RunDevice: Codable, Equatable, Hashable, Sendable {
    public var platform: DevicePlatform
    public var id: String

    public init(platform: DevicePlatform, id: String) {
        self.platform = platform
        self.id = id
    }

    public init(_ device: DeviceID) {
        self.init(platform: device.platform, id: device.rawValue)
    }

    /// `emulator-5554`, or `emulator-5554 and 00000000-…` for a run's list.
    public static func names(_ devices: [RunDevice]) -> String {
        let ids = devices.map(\.id)
        guard let last = ids.last else { return "every device" }
        return ids.count == 1 ? last : ids.dropLast().joined(separator: ", ") + " and " + last
    }
}

/// `runs/<ownerPid>-<ownerStartMicros>.json` under the private directory, with `-<folderKey>` for a run bound to devices: which folder a session's run writes to.
public struct RunRecord: Codable, Equatable, Sendable {
    public static let maximumBytes = 64 * 1024

    public var version = 1
    public var dir: String
    public var label: String?
    public var startedAt: Date
    public var masks: RunMasks
    public var owner: ProcessIdentity
    /// When the run ends on its own; nil in a record an older Offsider wrote.
    public var expires: Date?
    /// The devices the run records; nil records every device of the session that no other run of it names.
    public var devices: [RunDevice]?

    public init(dir: String, label: String?, startedAt: Date, masks: RunMasks, owner: ProcessIdentity, expires: Date? = nil, devices: [RunDevice] = []) {
        self.dir = dir
        self.label = label
        self.startedAt = startedAt
        self.masks = masks
        self.owner = owner
        self.expires = expires
        self.devices = devices.isEmpty ? nil : devices
    }

    public var deviceList: [RunDevice] { devices ?? [] }

    public func isExpired(at now: Date) -> Bool {
        expires.map { $0 <= now } ?? false
    }

    public static func fileName(for owner: ProcessIdentity) -> String {
        stem(for: owner) + ".json"
    }

    /// `<pid>-<startMicros>`, the session's part of every record and ended marker it owns.
    public static func stem(for owner: ProcessIdentity) -> String {
        "\(owner.pid)-\(owner.startTime)"
    }

    /// The session's stem, then `-<folderKey>` for a run bound to devices, so adding a device keeps its name and no name shows a serial or a path.
    public var stem: String {
        deviceList.isEmpty ? Self.stem(for: owner) : "\(Self.stem(for: owner))-\(Self.folderKey(dir))"
    }

    public var fileName: String { stem + ".json" }

    /// 16 hex digits of SHA-256 of the folder.
    static func folderKey(_ dir: String) -> String {
        AuditRecord.hex(SHA256.hash(data: Data(dir.utf8)).prefix(8))
    }

    public func encoded() throws -> Data {
        try RunCoding.encoder.encode(self)
    }

    public init(data: Data) throws {
        self = try RunCoding.decoder.decode(RunRecord.self, from: data)
    }
}

/// `run.json` in the run's folder.
public struct RunState: Codable, Equatable, Sendable {
    public static let maximumBytes = 64 * 1024

    public var version = 1
    public var label: String?
    public var startedAt: Date
    public var stoppedAt: Date?
    /// The number the next file takes.
    public var next: Int
    /// `run-stop`, or `owner-exited` when the session that started it went away first.
    public var endedBy: String?
    public var masks: RunMasks
    public var expires: Date?
    /// The devices the folder's run records, as its record names them; nil for every device.
    public var devices: [RunDevice]?

    public init(
        label: String?, startedAt: Date, stoppedAt: Date? = nil, next: Int = 1, endedBy: String? = nil, masks: RunMasks = RunMasks(), expires: Date? = nil,
        devices: [RunDevice] = []
    ) {
        self.label = label
        self.startedAt = startedAt
        self.stoppedAt = stoppedAt
        self.next = next
        self.endedBy = endedBy
        self.masks = masks
        self.expires = expires
        self.devices = devices.isEmpty ? nil : devices
    }
}

enum RunCoding {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(RunClock.iso(date))
        }
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = RunClock.parse(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not an ISO 8601 time: \(text)"))
            }
            return date
        }
        return decoder
    }()
}

/// Local times for run files and summaries.
/// How long a run records before it ends on its own; its folder is never deleted.
public enum RunExpiry {
    public static let defaultDays = 7
    public static let maximumDays = 30

    /// `<n>d`, 1 to 30 days, in seconds; nil for anything else.
    public static func seconds(_ text: String) -> TimeInterval? {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard value.hasSuffix("d"), let days = Int(value.dropLast()), (1...maximumDays).contains(days) else { return nil }
        return TimeInterval(days) * 86_400
    }
}

public enum RunClock {
    /// `2026-10-05T14:03:22.125+10:30`.
    public static func iso(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    public static func parse(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    /// `14.03.22` for file names, `14:03:22` for summaries.
    public static func clock(_ date: Date, separator: String, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return [parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0].map { unsafe String(format: "%02d", $0) }.joined(separator: separator)
    }

    /// `43 s`, `31 min 43 s` or `2 h 5 min`.
    public static func duration(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start).rounded()))
        if seconds < 60 { return "\(seconds) s" }
        if seconds < 3600 { return "\(seconds / 60) min \(seconds % 60) s" }
        return "\(seconds / 3600) h \(seconds % 3600 / 60) min"
    }
}
