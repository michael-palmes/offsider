import Darwin
import Foundation

/// Which session booted a simulator or emulator with `offsider boot`, and which boot it was, so `session stop --shutdown` stops only what that session started.
public struct BootRecord: Codable, Equatable, Sendable {
    public let platform: DevicePlatform
    /// The AVD name or the uppercased UDID, as a lease is kept.
    public let key: String
    /// The emulator's process, or the simulator's `launchd_sim`: a later boot is another process.
    public let instance: ProcessIdentity
    /// The session that ran `boot`; nil when none was found.
    public let owner: ProcessIdentity?
    public let booted: Date

    public init(platform: DevicePlatform, key: String, instance: ProcessIdentity, owner: ProcessIdentity?, booted: Date) {
        self.platform = platform
        self.key = key
        self.instance = instance
        self.owner = owner
        self.booted = booted
    }
}

/// Whether this session may shut a device down at the end of its check.
public enum BootOwnership: Equatable, Sendable {
    case thisSession
    /// No `offsider boot` from any session started this boot: it was running when found.
    case foundRunning
    /// This boot is not the one recorded: the device was shut down and started again since.
    case bootedAgain
    case otherSession(ProcessIdentity)

    public static func of(_ record: BootRecord?, running instance: ProcessIdentity?, ancestors: [ProcessIdentity]) -> BootOwnership {
        guard let record else { return .foundRunning }
        guard let instance, record.instance.isSameProcess(as: instance) else { return .bootedAgain }
        guard let owner = record.owner else { return .foundRunning }
        return ancestors.contains { $0.isSameProcess(as: owner) } ? .thisSession : .otherSession(owner)
    }

    /// True when `record` says a session among `ancestors` booted the device, whatever has happened to it since.
    public static func bootedBy(_ record: BootRecord?, ancestors: [ProcessIdentity]) -> Bool {
        guard let owner = record?.owner else { return false }
        return ancestors.contains { $0.isSameProcess(as: owner) }
    }

    /// Why `name` stays running, for the line `session stop --shutdown` prints.
    public func leftRunning(_ name: String) -> String? {
        switch self {
        case .thisSession: return nil
        case .foundRunning: return "Left \(name) running: this session did not boot it."
        case .bootedAgain: return "Left \(name) running: it was started again after its recorded boot."
        case .otherSession(let owner): return "Left \(name) running: another session booted it (\(owner.name), pid \(owner.pid))."
        }
    }
}

/// Boot records under the private directory's `boots/`, one 0600 JSON file per device.
public struct BootRecordStore: Sendable {
    static let maxBytes = 4096
    static let suffix = ".boot"

    let root: String

    public init(root: String = OffsiderPrivateDirectory.root) {
        self.root = root
    }

    static func fileName(platform: DevicePlatform, key: String) -> String {
        let safe = String(key.map { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) ? $0 : "_" })
        return "\(platform.rawValue)-\(safe)\(suffix)"
    }

    private var directory: String {
        (root as NSString).appendingPathComponent(OffsiderPrivateDirectory.bootsDirectoryName)
    }

    public func record(platform: DevicePlatform, key: String) -> BootRecord? {
        guard let data = try? OffsiderPrivateDirectory.readOwnedFile(named: Self.fileName(platform: platform, key: key), in: directory, maxBytes: Self.maxBytes),
              let record = try? Self.decoder().decode(BootRecord.self, from: data),
              record.platform == platform, record.key == key
        else { return nil }
        return record
    }

    public func save(_ record: BootRecord) throws {
        let folder = try OffsiderPrivateDirectory.ensureSubdirectory(OffsiderPrivateDirectory.bootsDirectoryName, root: root)
        try OffsiderPrivateDirectory.writeAtomically(try Self.encoder().encode(record), named: Self.fileName(platform: record.platform, key: record.key), in: folder)
    }

    public func remove(platform: DevicePlatform, key: String) {
        unsafe unlink((directory as NSString).appendingPathComponent(Self.fileName(platform: platform, key: key)))
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
