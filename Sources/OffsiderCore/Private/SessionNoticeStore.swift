import CryptoKit
import Darwin
import Foundation

/// Which notices an agent session has already read, so a line such as the physical device banner prints once per session.
/// One 0600 file per session under the private directory's `notices/`, holding a digest per line; a session that has ended is swept on the next write.
public struct SessionNoticeStore: Sendable {
    public static let directoryName = "notices"
    static let maxBytes = 64 * 1024
    static let suffix = ".seen"

    let root: String
    let processes: ProcessTable

    public init(root: String = OffsiderPrivateDirectory.root, processes: ProcessTable = .live) {
        self.root = root
        self.processes = processes
    }

    /// True the first time `line` is offered for `owner`'s session, recording it; true again once the line changes. Any failure to read or write says true, so the line is never lost.
    public func firstTime(_ line: String, owner: ProcessIdentity) -> Bool {
        let digest = Self.digest(line)
        let name = Self.fileName(owner)
        guard let folder = try? OffsiderPrivateDirectory.ensureSubdirectory(Self.directoryName, root: root) else { return true }
        let seen = (try? OffsiderPrivateDirectory.readOwnedFile(named: name, in: folder, maxBytes: Self.maxBytes))
            .flatMap { $0 }
            .map { String(decoding: $0, as: UTF8.self).split(separator: "\n").map(String.init) } ?? []
        guard !seen.contains(digest) else { return false }
        let kept = (seen + [digest]).suffix(256)
        try? OffsiderPrivateDirectory.writeAtomically(Data((kept.joined(separator: "\n") + "\n").utf8), named: name, in: folder)
        sweep(folder, keeping: name)
        return true
    }

    static func fileName(_ owner: ProcessIdentity) -> String {
        "\(owner.pid)-\(owner.startTime)\(suffix)"
    }

    static func digest(_ line: String) -> String {
        SHA256.hash(data: Data(line.utf8)).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    /// Removes the files of sessions that have ended.
    private func sweep(_ folder: String, keeping name: String) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return }
        for file in names where file != name && file.hasSuffix(Self.suffix) {
            let parts = file.dropLast(Self.suffix.count).split(separator: "-")
            guard parts.count == 2, let pid = Int32(parts[0]), let start = UInt64(parts[1]) else { continue }
            if !processes.isAlive(ProcessIdentity(pid: pid, startTime: start, name: "")) {
                OffsiderPrivateDirectory.removeFile(named: file, in: folder)
            }
        }
    }
}

/// Who reads a once-per-session notice: an agent reads it once per session, a person at a terminal on every command.
public enum SessionNoticeAudience {
    /// `OFFSIDER_OUTPUT=person` always repeats; an agent's marker, `OFFSIDER_OUTPUT=agent` or a stderr that is not a terminal reads it once.
    public static func once(environment: [String: String], stderrIsTerminal: Bool) -> Bool {
        if let named = OutputProfile.named(in: environment) { return named == .agent }
        return AgentMarkers.present(in: environment) || !stderrIsTerminal
    }
}

extension DeviceAllowance {
    /// The physical device banner as `--json` carries it on every command, as `physicalDevice`; its name is the device's own.
    public func bannerMember(managed: Bool, wholeDevice: Bool) -> JSONEnvelope.Member {
        JSONEnvelope.Member("physicalDevice", json: bannerJSON(managed: managed, wholeDevice: wholeDevice), untrusted: name.isEmpty ? [] : ["physicalDevice.name"])
    }

    func bannerJSON(managed: Bool, wholeDevice: Bool) -> String {
        OrderedJSON.object([
            ("platform", .string(platform.rawValue)),
            ("name", .string(name)),
            ("id", .string(key)),
            ("until", .optional(expires) { .string(ProcessStamp.timestamp($0)) }),
            ("apps", .array(apps.map { .string($0) })),
            ("testDevice", .bool(wholeDevice)),
            ("managed", .bool(managed)),
        ]).rendered(compact: true)
    }
}
