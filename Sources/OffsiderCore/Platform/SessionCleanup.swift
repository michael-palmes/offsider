import Foundation

/// What `session stop --shutdown --release-lease` did beyond the sessions, and what is still booted, so a check ends in one call.
public struct SessionCleanup: Equatable, Sendable {
    public enum Shutdown: Equatable, Sendable {
        case done(name: String)
        case alreadyOff(name: String)
        case left(name: String, why: String)
        /// This session booted it, yet it was left running: another tool started it again since, so whose boot it is now cannot be told.
        case leftOwnBoot(name: String, why: String, command: String)
    }

    public enum Lease: Equatable, Sendable {
        case released(label: String)
        case notLeased
        case left(label: String, why: String)
        /// The device could not be resolved, so its lease could not be found.
        case unread(why: String)
    }

    public var device: String
    public var shutdown: Shutdown?
    public var lease: Lease?

    public init(device: String, shutdown: Shutdown? = nil, lease: Lease? = nil) {
        self.device = device
        self.shutdown = shutdown
        self.lease = lease
    }

    /// The shutdown this session asked for and could not make: a device it booted is still running.
    public var leftOwnBoot: (why: String, command: String)? {
        guard case .leftOwnBoot(_, let why, let command) = shutdown else { return nil }
        return (why, command)
    }

    /// One line each for what was done or left, then what is still booted.
    public func lines(booted: [DeviceSummary]?) -> [String] {
        var lines: [String] = []
        switch shutdown {
        case .done(let name): lines.append("Shut down \(Self.shown(name)).")
        case .alreadyOff(let name): lines.append("\(Self.shown(name)) is already off.")
        case .left(_, let why), .leftOwnBoot(_, let why, _): lines.append(why)
        case nil: break
        }
        switch lease {
        case .released(let label): lines.append("Released the lease '\(label)' on \(device).")
        case .notLeased: lines.append("\(device) was not leased.")
        case .left(let label, let why): lines.append("Kept the lease '\(label)' on \(device): \(why).")
        case .unread(let why): lines.append(why + ".")
        case nil: break
        }
        if shutdown != nil, let booted {
            lines.append(booted.isEmpty ? "Nothing is booted." : "Still booted: " + booted.map { "\(Self.shown($0.name)) (\($0.id))" }.joined(separator: ", ") + ".")
        }
        return lines
    }

    /// A device's own name, escaped and quoted for an agent as `devices` shows it.
    public static func shown(_ name: String) -> String {
        TerminalText.field(name, cap: DeviceListRenderer.maxNameCharacters)
    }

    /// `shutdown`, `lease` and `booted` for `session stop --json`; `booted` lists rows as `devices --booted --json` does, their names untrusted.
    public func jsonFields(booted: [DeviceSummary]?) -> (fields: [String: Any], untrusted: [String]) {
        var fields: [String: Any] = [:]
        var untrusted: [String] = []
        switch shutdown {
        case .done(let name): fields["shutdown"] = ["device": device, "name": name, "state": "done"]
        case .alreadyOff(let name): fields["shutdown"] = ["device": device, "name": name, "state": "alreadyOff"]
        case .left(let name, let why): fields["shutdown"] = ["device": device, "name": name, "state": "left", "why": why]
        case .leftOwnBoot(let name, let why, let command):
            fields["shutdown"] = ["device": device, "name": name, "state": "left", "why": why, "bootedBySession": true, "hint": command]
        case nil: break
        }
        switch lease {
        case .released(let label): fields["lease"] = ["state": "released", "label": label]
        case .notLeased: fields["lease"] = ["state": "notLeased"]
        case .left(let label, let why): fields["lease"] = ["state": "kept", "label": label, "why": why]
        case .unread(let why): fields["lease"] = ["state": "unread", "why": why]
        case nil: break
        }
        if shutdown != nil, let booted {
            let listing = DeviceListRenderer.json(booted)
            let object = (try? JSONSerialization.jsonObject(with: Data(listing.utf8))) as? [String: Any]
            fields["booted"] = object?["devices"] ?? []
            untrusted = ((object?[UntrustedPaths.key] as? [String]) ?? []).map { $0.replacingOccurrences(of: "devices[]", with: "booted[]") }
        }
        if fields["shutdown"] != nil { untrusted += ["shutdown.name"] }
        return (fields, untrusted)
    }

    /// Only a lease that is this session's is released; another session's stays, whatever label it carries.
    public static func leaseDecision(_ lease: DeviceLease?, sessionLabel: String?, ancestors: [ProcessIdentity], processes: ProcessTable) -> Lease? {
        guard let lease else { return .notLeased }
        switch DeviceLeaseRules.ownership(of: lease, sessionLabel: sessionLabel, ancestors: ancestors, processes: processes) {
        case .thisSession: return nil
        case .otherLabel: return .left(label: lease.label, why: "it is under another label than --lease names")
        case .unrecorded: return .left(label: lease.label, why: "it records no session, so it may be another's")
        case .ended(let owner): return .left(label: lease.label, why: "the session that set it has ended (\(owner.name), pid \(owner.pid)); `lease release` frees it if it was yours")
        case .other(let owner): return .left(label: lease.label, why: "another session holds it (\(owner.name), pid \(owner.pid))")
        }
    }
}
