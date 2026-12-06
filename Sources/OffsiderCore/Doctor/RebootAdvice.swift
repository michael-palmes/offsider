import Foundation

/// A simulator boot, named by its `launchd_sim` and when that started.
public struct SimulatorBootStamp: Equatable, Sendable {
    public let pid: Int32
    public let startSeconds: Int
    public let startMicroseconds: Int

    public init(pid: Int32, startSeconds: Int, startMicroseconds: Int) {
        self.pid = pid
        self.startSeconds = startSeconds
        self.startMicroseconds = startMicroseconds
    }
}

/// The boot a reboot hint was first given on, and when; one per simulator under the private directory's `reboots/`.
public struct RebootHintRecord: Equatable, Sendable {
    /// Long enough to reboot and try again; past it a failure on another boot is a new one, not the same one the reboot missed.
    public static let lifetime: TimeInterval = 3600

    public let boot: SimulatorBootStamp
    public let hintedAt: Date

    public init(boot: SimulatorBootStamp, hintedAt: Date) {
        self.boot = boot
        self.hintedAt = hintedAt
    }

    public var fileContents: String {
        "boot=\(boot.pid) \(boot.startSeconds) \(boot.startMicroseconds)\nhinted=\(Int(hintedAt.timeIntervalSince1970))\n"
    }

    public static func parse(_ text: String) -> RebootHintRecord? {
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { values[String(parts[0])] = String(parts[1]) }
        }
        guard let boot = values["boot"]?.split(separator: " ").compactMap({ Int($0) }), boot.count == 3,
              let pid = Int32(exactly: boot[0]), pid > 0,
              let hinted = values["hinted"].flatMap({ Int($0) })
        else { return nil }
        return RebootHintRecord(
            boot: SimulatorBootStamp(pid: pid, startSeconds: boot[1], startMicroseconds: boot[2]),
            hintedAt: Date(timeIntervalSince1970: TimeInterval(hinted))
        )
    }

    public static func fileName(udid: String, kind: RebootHintKind) -> String {
        "ios-" + String(udid.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "_" }) + "-\(kind.rawValue).ini"
    }
}

/// Which failure a reboot hint was for: any tree read proves the testmanagerd channel works again, but only the app's own tree proves an empty one is fixed.
public enum RebootHintKind: String, CaseIterable, Sendable {
    case emptyTree = "tree"
    case testManager = "testmanagerd"
}

/// Reboot once, then doctor: a failure on the boot the hint was given on still gets the reboot; one on a later boot means the reboot did not help.
public enum RebootAdvice: Equatable, Sendable {
    case rebootOnce
    case rebootDidNotHelp

    /// `record` is the stored hint, if any; a stale one or an unknown current boot counts as no reboot yet.
    public static func decide(record: RebootHintRecord?, current: SimulatorBootStamp?, now: Date) -> RebootAdvice {
        guard let record, let current, now.timeIntervalSince(record.hintedAt) < RebootHintRecord.lifetime else { return .rebootOnce }
        return record.boot == current ? .rebootOnce : .rebootDidNotHelp
    }

    /// Whether to store a new record: only for a first hint, so the first boot and time stand until the record expires.
    public static func shouldRecord(record: RebootHintRecord?, current: SimulatorBootStamp?, now: Date) -> Bool {
        guard current != nil else { return false }
        guard let record else { return true }
        return now.timeIntervalSince(record.hintedAt) >= RebootHintRecord.lifetime
    }

    public static func rebootCommands(_ udid: String) -> String {
        "`offsider shutdown \(udid)`, then `offsider boot \(udid)`"
    }

    public static func doctorCommand(_ udid: String) -> String {
        "offsider doctor --device \(udid)"
    }

    /// The step to take, as a hint sentence.
    public func step(udid: String) -> String {
        switch self {
        case .rebootOnce:
            return "Reboot the simulator once: \(Self.rebootCommands(udid)). If it fails again after that, run `\(Self.doctorCommand(udid))`."
        case .rebootDidNotHelp:
            return "It failed again after a reboot, so another reboot will not fix it: run `\(Self.doctorCommand(udid))`."
        }
    }

    /// What a person is asked under `OFFSIDER_UNATTENDED` once a reboot did not help.
    public static func personAsk(udid: String) -> String {
        "Can you check the simulator \(udid)? A reboot did not fix it; `\(doctorCommand(udid))` says what is wrong."
    }
}
